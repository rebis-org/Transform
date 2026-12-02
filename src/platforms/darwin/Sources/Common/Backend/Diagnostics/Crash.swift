public import Foundation
public import Substrate
import CSubstrate
import Darwin
import Dx
import Extension
import KSCrashFilters
import KSCrashRecording
import Macros
import SwiftProtobuf
import Synchronization

@MemberwiseInit
public struct TerminationAttribution: Sendable {
    public let date: Date
    public let reason: String
    public let bundleID: String?
    public let processName: String?
}

private enum CrashRecord {
    static func kind(forException name: String) -> ReportKind {
        if name == "Hang" { .hang } else { .crash }
    }

    static func summary(name: String, reason: String?) -> String {
        guard let reason, !reason.isEmpty else { return name }

        return "\(name): \(reason)"
    }
}

enum SignalNumber {
    static func number(in label: String) -> Int32? {
        let name = label.uppercased()
        guard name.hasPrefix("SIG") else { return nil }

        let suffix = name.dropFirst(3)
        if let number = Int32(suffix) { return number }

        return names[String(suffix)]
    }

    static func label(_ number: Int32) -> String {
        "SIG\(number)"
    }

    private static let names: [String: Int32] = [
        "HUP": 1, "INT": 2, "QUIT": 3, "ILL": 4, "TRAP": 5, "ABRT": 6,
        "BUS": 10, "FPE": 8, "KILL": 9, "SEGV": 11, "PIPE": 13, "ALRM": 14,
        "TERM": 15, "XCPU": 24, "XFSZ": 25,
    ]
}

@MemberwiseInit(access: "internal")
struct CrashIdentity: Sendable {
    let process: String?
    let bundleID: String?
    let signal: Int32?
    let date: Date?

    init(process: ProcessIdentity, evidence: FailureEvidence?, date: Date) {
        self.init(
            process: process.name,
            bundleID: process.bundleID,
            signal: evidence?.signalNumber,
            date: date,
        )
    }

    func matches(_ other: Self, within window: TimeInterval) -> Bool {
        guard let date,
              let otherDate = other.date,
              abs(date.timeIntervalSince(otherDate)) <= window
        else { return false }

        if let process, let otherProcess = other.process, process != otherProcess {
            return false
        }
        if let bundleID, let otherBundleID = other.bundleID, bundleID != otherBundleID {
            return false
        }
        if let signal, let otherSignal = other.signal, signal != otherSignal {
            return false
        }
        return true
    }
}

extension FailureEvidence {
    var signalNumber: Int32? {
        SignalNumber.number(in: exception.name)
    }

    var kind: ReportKind {
        CrashRecord.kind(forException: exception.name)
    }

    var summary: String {
        CrashRecord.summary(name: exception.name, reason: exception.reason)
    }

    var quality: Int {
        let frames = threads.reduce(0) { $0 + $1.frames.count }
        return threads.count * 64 + frames
            + (images.isEmpty ? 0 : 16)
            + (hasDiagnosis ? 32 : 0)
            + (hasAttribution ? 8 : 0)
            + (exception.reason.isEmpty ? 0 : 4)
    }
}

extension FailureEvidence.Thread {
    static func stack(_ text: String) -> Self {
        Self(
            triggered: true,
            name: nil,
            frames: text.split(separator: "\n").map {
                FailureEvidence.Frame(symbol: String($0), file: nil, line: nil, offset: nil)
            },
        )
    }
}

extension [FailureEvidence.Thread] {
    var stackText: String {
        var lines: [String] = []
        for (index, thread) in enumerated() {
            let marker = thread.triggered ? " (crashed)" : ""
            let name = thread.hasName ? " \(thread.name)" : ""
            lines.append("Thread \(index)\(marker)\(name):")
            lines.append(contentsOf: thread.frames.map { "  \($0.symbol)" })
        }
        return lines.joined(separator: "\n")
    }
}

extension [FailureEvidence.Image] {
    var text: String {
        map { image in
            var parts: [String] = []
            if image.hasUuid { parts.append(image.uuid) }
            if image.hasBaseAddress { parts.append("0x" + String(image.baseAddress, radix: 16)) }
            parts.append(image.path)
            return parts.joined(separator: " ")
        }
        .joined(separator: "\n")
    }
}

extension PendingFailure {
    init(
        failure: FailureEvidence,
        process: ProcessIdentity,
        source: String,
        capturedAt: Date,
        tail: DiagnosticTail,
    ) {
        self.init()
        schemaVersion = ReportCatalog.schemaVersion
        self.source = source
        self.process = process
        self.capturedAt = .init(date: capturedAt)
        self.failure = failure
        self.failure.tail = tail
    }
}

extension FailureEvidence {
    public init(
        exceptionType: String = "nsexception",
        exceptionName: String,
        exceptionReason: String?,
        stackTrace: String,
        tail: DiagnosticTail = DiagnosticTail(),
        threads: [Thread]? = nil,
        attribution: String? = nil,
        images: [Image]? = nil,
        diagnosis: String? = nil,
    ) {
        self.init()
        var exception = Self.Exception()
        exception.type = exceptionType
        exception.name = exceptionName
        if let exceptionReason { exception.reason = exceptionReason }
        self.exception = exception
        self.threads = threads ?? [.stack(stackTrace)]
        self.tail = tail
        if let attribution { self.attribution = attribution }
        self.images = images ?? []
        if let diagnosis { self.diagnosis = diagnosis }
    }
}

extension FailureEvidence.Thread {
    public init(triggered: Bool, name: String?, frames: [FailureEvidence.Frame]) {
        self.init()
        self.triggered = triggered
        if let name { self.name = name }
        self.frames = frames
    }
}

extension FailureEvidence.Frame {
    public init(symbol: String, file: String?, line: Int32?, offset: UInt64?) {
        self.init()
        self.symbol = symbol
        if let file { self.file = file }
        if let line { self.line = line }
        if let offset { self.offset = offset }
    }
}

extension FailureEvidence.Image {
    public init(uuid: String?, path: String, baseAddress: UInt64?, size: UInt64?) {
        self.init()
        if let uuid { self.uuid = uuid }
        self.path = path
        if let baseAddress { self.baseAddress = baseAddress }
        if let size { self.size = size }
    }
}

struct NativeDocument {
    private let root: [String: Any]
    private let report: [String: Any]
    private let system: [String: Any]
    private let crash: [String: Any]
    private let error: [String: Any]

    init(_ root: [String: Any]) {
        self.root = root
        report = root["report"] as? [String: Any] ?? [:]
        system = root["system"] as? [String: Any] ?? [:]
        crash = root["crash"] as? [String: Any] ?? [:]
        error = crash["error"] as? [String: Any] ?? [:]
    }

    var type: String {
        error["type"] as? String ?? ""
    }

    var isTermination: Bool {
        type == "termination" || type == "memory_termination"
    }

    var date: Date {
        guard let value = report["timestamp"] as? NSNumber else { return Date() }

        return Date(timeIntervalSince1970: value.doubleValue / 1_000_000)
    }

    var process: ProcessIdentity {
        ProcessIdentity(
            bundleID: system["CFBundleIdentifier"] as? String
                ?? Bundle.main.bundleIdentifier ?? "",
            name: system["process_name"] as? String ?? ProcessInfo.processInfo.processName,
            version: system["CFBundleShortVersionString"] as? String ?? "",
            buildVersion: system["CFBundleVersion"] as? String ?? "",
            osVersion: system["system_version"] as? String
                ?? ProcessInfo.processInfo.operatingSystemVersionString,
        )
    }

    func evidence(tail: DiagnosticTail) -> FailureEvidence {
        FailureEvidence(
            exceptionType: type,
            exceptionName: exceptionName,
            exceptionReason: exceptionReason,
            stackTrace: "",
            tail: tail,
            threads: threadList,
            attribution: attributionReason,
            images: imageList,
            diagnosis: CrashReportFilterDoctor.diagnoseCrash(root),
        )
    }

    var attribution: TerminationAttribution? {
        guard let reason = error["termination_reason"] as? String else { return nil }

        return TerminationAttribution(
            date: date,
            reason: reason,
            bundleID: system["CFBundleIdentifier"] as? String,
            processName: system["process_name"] as? String,
        )
    }

    private var exceptionName: String {
        if error["hang"] != nil { return "Hang" }
        if let signal = error["signal"] as? [String: Any], let name = signal["name"] as? String {
            return name
        }
        if let mach = error["mach"] as? [String: Any], let name = mach["exception_name"] as? String {
            return name
        }
        if let exception = error["nsexception"] as? [String: Any],
           let name = exception["name"] as? String {
            return name
        }
        if let exception = error["cpp_exception"] as? [String: Any],
           let name = exception["name"] as? String {
            return name
        }
        return error["type"] as? String ?? "Unknown"
    }

    private var exceptionReason: String? {
        if let hang = error["hang"] as? [String: Any],
           let start = hang["hang_start_nanos"] as? NSNumber,
           let end = hang["hang_end_nanos"] as? NSNumber {
            let seconds = (end.doubleValue - start.doubleValue) / 1_000_000_000
            let tenths = (seconds * 10).rounded() / 10
            return "Main thread blocked for \(tenths) s"
        }
        if let exception = error["nsexception"] as? [String: Any] {
            return exception["reason"] as? String ?? exception["name"] as? String
        }
        if let exception = error["cpp_exception"] as? [String: Any] {
            return exception["reason"] as? String
        }
        if let mach = error["mach"] as? [String: Any] {
            let exception = mach["exception"] as? NSNumber
            let code = mach["code"] as? NSNumber
            let subcode = mach["subcode"] as? NSNumber
            let parts = [exception, code, subcode].compactMap { $0?.stringValue }
            return parts.isEmpty ? nil : "codes \(parts.joined(separator: ","))"
        }
        if let signal = error["signal"] as? [String: Any],
           let code = signal["code"] as? NSNumber,
           code.intValue != 0 {
            return "code \(code.intValue)"
        }
        return nil
    }

    private var attributionReason: String? {
        guard let exit = error["exit_reason"] as? [String: Any],
              let code = exit["code"] as? NSNumber
        else { return nil }

        return code.uint32Value == 0x8BAD_F00D ? "watchdog" : nil
    }

    private var threadList: [FailureEvidence.Thread] {
        let raw = crash["threads"] as? [[String: Any]] ?? []

        return raw.prefix(32).map { thread in
            let frames = (thread["backtrace"] as? [String: Any])?["contents"] as? [[String: Any]] ?? []
            return FailureEvidence.Thread(
                triggered: thread["crashed"] as? Bool ?? false,
                name: thread["dispatch_queue"] as? String,
                frames: frames.prefix(64).map { frame in
                    FailureEvidence.Frame(
                        symbol: frame["symbol_name"] as? String
                            ?? frame["object_name"] as? String
                            ?? address(frame["instruction_addr"]),
                        file: nil,
                        line: nil,
                        offset: nil,
                    )
                },
            )
        }
    }

    private var imageList: [FailureEvidence.Image] {
        let raw = root["binary_images"] as? [[String: Any]] ?? []

        return raw.prefix(256).compactMap { image in
            guard let path = image["name"] as? String else { return nil }

            return FailureEvidence.Image(
                uuid: image["uuid"] as? String,
                path: path,
                baseAddress: (image["image_addr"] as? NSNumber)?.uint64Value,
                size: (image["image_size"] as? NSNumber)?.uint64Value,
            )
        }
    }

    private func address(_ value: Any?) -> String {
        guard let number = value as? NSNumber else { return "???" }

        return "0x" + String(number.uint64Value, radix: 16)
    }
}

enum NativeCrashCapture {
    struct ImportResult {
        var crashes: [PendingFailure] = []
        var droppedDuplicates = 0
        var attributions: [TerminationAttribution] = []
    }

    private static let installRootName = "kscrash"
    private static let duplicateWindow: TimeInterval = 30

    private static let isInstalled = InstallGate()
    private static let hangToken = Locked<HangToken?>(nil)

    private final class HangToken: @unchecked Sendable {
        // periphery:ignore
        let value: Any?

        init(_ value: Any?) {
            self.value = value
        }
    }

    @discardableResult
    static func install(role: ProcessRole) -> Bool {
        guard isInstalled.claim() else { return false }

        let path = installRoot.folder(ProcessIdentity.current.directoryComponent)
        do {
            try DiagnosticsContainer.ensure(path)

            let configuration = KSCrashConfiguration()
            configuration.installPath = path.path(percentEncoded: false)
            configuration.monitors = monitors(for: role)
            configuration.enableHangReporting = false
            configuration.enableCPUExceptionReporting = true
            configuration.enableCompactBinaryImages = true
            configuration.enableMemoryIntrospection = false
            configuration.enableQueueNameSearch = false

            try KSCrash.shared.install(with: configuration)
        } catch {
            _ = isInstalled.release()
            Logs.emit(
                "diagnostics.nativeCapture.unavailable",
                category: .diagnostics,
                level: .error,
                message: "In-process crash capture is unavailable; reports rely on the system channel",
                error: error,
            )
            return false
        }

        Logs.emit(
            "diagnostics.nativeCapture.installed",
            category: .diagnostics,
            level: .debug,
            fields: [
                "role": .text(role.label),
                "ownsCrashChannel": .flag(ownsCrashChannel(role)),
            ],
        )
        observeHangs()
        return true
    }

    static func observeHangs() {
        guard isInstalled.isClaimed, hangToken.withLock({ $0 == nil }) else { return }

        let token = KSCrash.shared.addHangObserver { change, start, end in
            guard change == .ended, end > start else { return }

            let milliseconds = Int64((end - start) / 1_000_000)
            Logs.emit(
                "diagnostics.hang.resolved",
                category: .diagnostics,
                level: .warning,
                message: "The main thread stalled and recovered",
                fields: ["milliseconds": .integer(milliseconds)],
            )
        }
        let box = HangToken(token)
        hangToken.withLock { $0 = box }
    }

    static func ownsCrashChannel(_ role: ProcessRole) -> Bool {
        if #available(macOS 27.0, iOS 27.0, *) {
            return role == .appExtension
        }
        return true
    }

    static func monitors(for role: ProcessRole) -> MonitorType {
        var monitors: MonitorType = [.watchdog, .termination]
        if ownsCrashChannel(role) {
            monitors.formUnion([.machException, .signal, .nsException, .cppException])
        }
        return monitors
    }

    static func setReportContext(tailJSON: String) {
        guard isInstalled.isClaimed else { return }

        KSCrash.shared.setUserInfo(tailJSON, forKey: "tail")
    }

    static func importReports(
        tail: DiagnosticTail,
        knownCrashes: [CrashIdentity],
    ) -> ImportResult {
        var result = ImportResult()

        for directory in FileTree.directories(in: installRoot) {
            let reports = directory.folder("Reports")
            for file in FileTree.files(in: reports, withExtension: "json") {
                defer { FileTree.remove(file) }

                guard let data = try? Data(contentsOf: file),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                else { continue }

                let document = NativeDocument(json)
                if document.isTermination {
                    if let attribution = document.attribution {
                        result.attributions.append(attribution)
                    }
                    continue
                }

                guard let report = convert(document, tail: tail) else { continue }

                let identity = CrashIdentity(
                    process: report.process,
                    evidence: report.failure,
                    date: report.capturedAt.date,
                )
                if knownCrashes.contains(where: { $0.matches(identity, within: duplicateWindow) }) {
                    result.droppedDuplicates += 1
                    continue
                }

                result.crashes.append(report)
            }
        }

        if !result.crashes.isEmpty || result.droppedDuplicates > 0 {
            Logs.emit(
                "diagnostics.nativeCapture.imported",
                category: .diagnostics,
                fields: [
                    "imported": .integer(Int64(result.crashes.count)),
                    "duplicates": .integer(Int64(result.droppedDuplicates)),
                    "terminations": .integer(Int64(result.attributions.count)),
                ],
            )
        }
        return result
    }

    static func convert(_ json: [String: Any], tail: DiagnosticTail) -> PendingFailure? {
        convert(NativeDocument(json), tail: tail)
    }

    private static func convert(_ document: NativeDocument, tail: DiagnosticTail) -> PendingFailure? {
        guard !document.isTermination else { return nil }

        return PendingFailure(
            failure: document.evidence(tail: tail),
            process: document.process,
            source: "native-reporter",
            capturedAt: document.date,
            tail: tail,
        )
    }

    private static var installRoot: URL {
        DiagnosticsContainer.directory(installRootName)
    }
}

enum SignalRecorder {
    static let recordFileName = "signals.log"
    static let tailFileName = "tail.binpb"

    private static let maximumStoreBytes = 64 << 10

    private static func handledSignal(at index: Int) -> Int32 {
        switch index {
        case 0:
            SIGILL

        case 1:
            SIGABRT

        case 2:
            SIGSEGV

        case 3:
            SIGBUS

        case 4:
            SIGFPE

        default:
            SIGTRAP
        }
    }

    private static func forEachHandledSignal(_ body: (Int32) -> Void) {
        if #available(anyAppleOS 26.0, *) {
            let signals: InlineArray<6, Int32> = InlineArray { handledSignal(at: $0) }
            for index in signals.indices {
                body(signals[index])
            }
        } else {
            for index in 0 ..< 6 {
                body(handledSignal(at: index))
            }
        }
    }

    private static let digits = Array("0123456789ABCDEF".utf8)

    nonisolated(unsafe) private static var state: State?
    nonisolated(unsafe) private static var alternateStack: UnsafeMutableRawPointer?

    private static let alternateStackBytes = 256 << 10

    private struct ThreadCountStorage: Sendable {
        let adjust: @Sendable (Int32) -> Int32
        let load: @Sendable () -> Int32
    }

    @available(macOS 15.0, iOS 18.0, *)
    private final class ModernThreadCountStorage: Sendable {
        let cell = Atomic<Int32>(1)
    }

    private static let threadCount = makeThreadCountStorage()

    private static func makeThreadCountStorage() -> ThreadCountStorage {
        if #available(macOS 15.0, iOS 18.0, *) {
            let storage = ModernThreadCountStorage()
            return ThreadCountStorage(
                adjust: { storage.cell.wrappingAdd($0, ordering: .relaxed).oldValue },
                load: { storage.cell.load(ordering: .relaxed) },
            )
        }
        return ThreadCountStorage(
            adjust: substrate_thread_count_adjust,
            load: substrate_thread_count_read,
        )
    }

    static func threadStarted() {
        _ = threadCount.adjust(1)
    }

    static func threadStopped() {
        _ = threadCount.adjust(-1)
    }

    @unsafe
    private struct State {
        let descriptor: Int32
        let vectors: UnsafeMutablePointer<iovec>
        let signalHex: UnsafeMutablePointer<UInt8>
        let threadHex: UnsafeMutablePointer<UInt8>
    }

    static func install(container: URL) {
        guard unsafe state == nil else { return }

        _ = threadCount

        try? DiagnosticsContainer.ensure(container)
        let url = container.file(recordFileName)
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
           size > maximumStoreBytes {
            FileTree.remove(url)
        }
        let descriptor = unsafe open(url.fileSystemPath, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        guard descriptor >= 0 else { return }

        let prefix = Array(#"{"signal":0x"#.utf8)
        let middle = Array(#","threads":0x"#.utf8)
        let suffix = Array(",\"tail\":\"\(tailFileName)\"}\n".utf8)
        let signalBytes = 32 * 2
        let threadBytes = 256 * 2
        let total = prefix.count + middle.count + suffix.count + signalBytes + threadBytes
        let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: total, alignment: 8)
        guard let base = bytes.baseAddress else {
            unsafe bytes.deallocate()
            _ = close(descriptor)
            return
        }

        var offset = 0
        for fragment in [prefix, middle, suffix] {
            unsafe bytes[offset ..< offset + fragment.count].copyBytes(from: fragment)
            offset += fragment.count
        }
        let signalHex = unsafe base.advanced(by: offset).assumingMemoryBound(to: UInt8.self)
        let threadHex = unsafe signalHex.advanced(by: signalBytes)
        for value in 0 ..< 32 {
            unsafe signalHex[value * 2] = digits[(value >> 4) & 0xF]
            unsafe signalHex[value * 2 + 1] = digits[value & 0xF]
        }
        for value in 0 ..< 256 {
            unsafe threadHex[value * 2] = digits[(value >> 4) & 0xF]
            unsafe threadHex[value * 2 + 1] = digits[value & 0xF]
        }

        let vectors = UnsafeMutablePointer<iovec>.allocate(capacity: 5)
        unsafe vectors.initialize(repeating: iovec(), count: 5)
        unsafe vectors[0].iov_base = base
        unsafe vectors[0].iov_len = prefix.count
        unsafe vectors[1].iov_base = UnsafeMutableRawPointer(signalHex)
        unsafe vectors[1].iov_len = 2
        unsafe vectors[2].iov_base = unsafe base.advanced(by: prefix.count)
        unsafe vectors[2].iov_len = middle.count
        unsafe vectors[3].iov_base = UnsafeMutableRawPointer(threadHex)
        unsafe vectors[3].iov_len = 2
        unsafe vectors[4].iov_base = unsafe base.advanced(by: prefix.count + middle.count)
        unsafe vectors[4].iov_len = suffix.count

        unsafe state = unsafe State(
            descriptor: descriptor,
            vectors: vectors,
            signalHex: signalHex,
            threadHex: threadHex,
        )

        installAlternateStack()

        var action = sigaction()
        unsafe action.__sigaction_u.__sa_handler = handler
        action.sa_mask = sigset_t()
        action.sa_flags = SA_RESETHAND | SA_ONSTACK
        forEachHandledSignal { number in
            _ = withUnsafePointer(to: &action) { pointer in
                unsafe sigaction(number, pointer, nil)
            }
        }
    }

    private static func installAlternateStack() {
        guard unsafe alternateStack == nil else { return }

        let stack = UnsafeMutableRawPointer.allocate(
            byteCount: alternateStackBytes,
            alignment: 16,
        )
        unsafe alternateStack = stack
        var registration = unsafe stack_t(
            ss_sp: stack,
            ss_size: alternateStackBytes,
            ss_flags: 0,
        )
        _ = unsafe sigaltstack(&registration, nil)
    }

    static func uninstall() {
        var action = sigaction()
        unsafe action.__sigaction_u.__sa_handler = SIG_DFL
        action.sa_mask = sigset_t()
        action.sa_flags = 0
        forEachHandledSignal { number in
            _ = withUnsafePointer(to: &action) { pointer in
                unsafe sigaction(number, pointer, nil)
            }
        }
        guard let current = unsafe state else { return }

        unsafe state = nil
        _ = unsafe close(current.descriptor)

        var disabled = unsafe stack_t()
        unsafe disabled.ss_flags = SS_DISABLE
        _ = unsafe sigaltstack(&disabled, nil)
        if let stack = unsafe alternateStack {
            unsafe alternateStack = nil
            unsafe stack.deallocate()
        }
        if let storage = unsafe current.vectors[0].iov_base {
            unsafe storage.deallocate()
        }
        unsafe current.vectors.deinitialize(count: 5)
        unsafe current.vectors.deallocate()
    }

    static var isInstalled: Bool {
        unsafe state != nil
    }

    static func truncateStore() {
        guard let current = unsafe state else { return }

        _ = unsafe ftruncate(current.descriptor, 0)
    }

    static func record(signal number: Int32, threads: Int) {
        guard let current = unsafe state else { return }

        let signalIndex = min(max(Int(number), 0), 31)
        let threadIndex = min(max(threads, 0), 255)
        unsafe current.vectors[1].iov_base = UnsafeMutableRawPointer(
            unsafe current.signalHex.advanced(by: signalIndex * 2),
        )
        unsafe current.vectors[3].iov_base = UnsafeMutableRawPointer(
            unsafe current.threadHex.advanced(by: threadIndex * 2),
        )
        _ = unsafe writev(current.descriptor, current.vectors, 5)
    }

    nonisolated(unsafe) private static let handler: @convention(c) (Int32) -> Void = { number in
        let saved = errno
        defer { errno = saved }
        let live = threadCount.load()
        record(signal: number, threads: Int(live))
        _ = signal(number, SIG_DFL)
        _ = raise(number)
    }
}

private enum CrashDuplicates {
    static let duplicateWindow: TimeInterval = 300

    private struct Kept {
        let entry: ReportEntry
        let identity: CrashIdentity
        let quality: Int
    }

    static func collapse() {
        var kept: [Kept] = []

        for entry in ReportCatalog.reports(of: [.crash]).sorted(by: { $0.date < $1.date }) {
            let evidence = entry.failureEvidence
            let identity = CrashIdentity(
                process: entry.document.process,
                evidence: evidence,
                date: entry.date,
            )
            let quality = evidence?.quality ?? 0

            if let index = kept.firstIndex(where: {
                $0.identity.matches(identity, within: duplicateWindow)
            }) {
                if quality > kept[index].quality {
                    ReportCatalog.delete(kept[index].entry)
                    kept[index] = Kept(entry: entry, identity: identity, quality: quality)
                } else {
                    ReportCatalog.delete(entry)
                }
            } else {
                kept.append(Kept(entry: entry, identity: identity, quality: quality))
            }
        }
    }
}

extension ReportEntry {
    var failureEvidence: FailureEvidence? {
        guard let body = body(), case let .failure(failure)? = body.body else { return nil }

        return failure
    }
}

private func handleUncaughtException(_ exception: NSException) {
    CrashCollector.shared.recordUncaughtException(
        name: exception.name.rawValue,
        reason: exception.reason,
        stackTrace: exception.callStackSymbols.joined(separator: "\n"),
    )
}

public final class CrashCollector: Sendable {
    public static let shared = CrashCollector()

    private static let heartbeatInterval: TimeInterval = 5
    private static let heartbeatTolerance: TimeInterval = 10
    private static let heartbeatFileName = "heartbeat"

    private let gate = InstallGate()
    private let heartbeatSource = Locked<Task<Void, Never>?>(nil)
    private let recordGate = Locked(())
    let reportWriteGate = Locked(false)

    private var container: URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .folder("CrashReports")
            ?? Temporary.directory().folder("CrashReports")
    }

    private init() {}

    public func install(isEnabled: Bool, role: ProcessRole = .application) {
        DiagnosticsCollection.shared.setEnabled(isEnabled)

        guard isEnabled else {
            MemoryDraftStore.discardDrafts()
            uninstall()
            return
        }
        guard gate.claim() else { return }

        installExceptionHandler()
        if !NativeCrashCapture.install(role: role) {
            SignalRecorder.install(container: container)
        }

        let inbox = CrashInbox.scan()
        let imported = NativeCrashCapture.importReports(
            tail: readPersistedTail(),
            knownCrashes: inbox.compactMap { _, envelope in
                envelope.map {
                    CrashIdentity(process: nil, bundleID: nil, signal: $0.exception, date: $0.timestamp)
                }
            },
        )
        for report in imported.crashes {
            persist(report)
        }
        MemoryRecorder.promoteDrafts(
            currentBuild: ProcessIdentity.current.buildVersion,
            attributions: imported.attributions,
        )
        MemoryRecorder.shared.install(
            MemoryRecorder.Configuration(role: role, isEnabled: true),
        )

        archivePendingReport()
        ingestExtensionReports(inbox)
        CrashDuplicates.collapse()
        checkHeartbeat()
        writeHeartbeat()
        startHeartbeat()
    }

    public func uninstall() {
        heartbeatSource.withLock { source in
            source?.cancel()
            source = nil
        }
        SignalRecorder.uninstall()
        MemoryRecorder.shared.uninstall()
        reportWriteGate.withLock { $0 = false }
        _ = gate.release()
    }

    public func recordLaunch() {
        ingestSignalRecords()
    }

    var isInstalledForTesting: Bool {
        gate.isClaimed
    }

    var isReportGateOpenForTesting: Bool {
        reportWriteGate.withLock { $0 }
    }

    var isHeartbeatSourceActiveForTesting: Bool {
        heartbeatSource.withLock { $0 != nil }
    }

    private func installExceptionHandler() {
        NSSetUncaughtExceptionHandler(handleUncaughtException)
        reportWriteGate.withLock { $0 = true }
    }

    func recordUncaughtException(name: String, reason: String?, stackTrace: String) {
        guard reportWriteGate.withLock({ $0 }) else { return }

        record(
            FailureEvidence(
                exceptionName: name,
                exceptionReason: reason.map(Redactor.scrub),
                stackTrace: Redactor.scrub(stackTrace),
            ),
            source: "handler",
            date: Date(),
        )
    }

    func ingestSignalRecords() {
        let url = signalRecordURL
        guard let data = try? Data(contentsOf: url), !data.isEmpty,
              let text = String(data: data, encoding: .utf8)
        else { return }

        for line in text.split(separator: "\n").suffix(DiagnosticTail.maximumRecords) {
            Logs.emit(
                "diagnostics.signal.recorded",
                category: .diagnostics,
                level: .error,
                fields: ["record": .text(String(line))],
            )
        }
        if SignalRecorder.isInstalled {
            SignalRecorder.truncateStore()
        } else {
            FileTree.remove(url)
        }
    }

    private func ingestExtensionReports(_ inbox: [(url: URL, envelope: ExtensionCrashEnvelope?)]) {
        guard reportWriteGate.withLock({ $0 }) else { return }

        var ingested = 0
        for (url, envelope) in inbox {
            guard let envelope else {
                CrashInbox.remove(url)
                continue
            }

            let images = envelope.binaryImages.map { image in
                FailureEvidence.Image(
                    uuid: image.uuid?.uuidString,
                    path: image.path,
                    baseAddress: image.baseAddress,
                    size: image.size,
                )
            }
            let threads = envelope.threads?.map { thread in
                FailureEvidence.Thread(
                    triggered: thread.triggered,
                    name: thread.name,
                    frames: thread.frames.map {
                        FailureEvidence.Frame(
                            symbol: $0.symbol,
                            file: $0.file,
                            line: $0.line.map(Int32.init),
                            offset: $0.offset,
                        )
                    },
                )
            }
            let failure = FailureEvidence(
                exceptionType: "signal",
                exceptionName: SignalNumber.label(envelope.exception),
                exceptionReason: "codes \(envelope.codes.map(String.init).joined(separator: ","))",
                stackTrace: threads.map(\.stackText) ?? images.text,
                threads: threads,
                images: images,
            )
            let current = ProcessIdentity.current
            let process = ProcessIdentity(
                bundleID: current.bundleID,
                name: current.name,
                version: envelope.appVersion ?? current.version,
                buildVersion: envelope.appBuild ?? current.buildVersion,
                osVersion: current.osVersion,
            )
            record(
                failure,
                source: "extension-envelope",
                process: process,
                date: envelope.timestamp ?? Date(),
            )
            archivePendingReport()
            CrashInbox.remove(url)
            ingested += 1
        }

        if ingested > 0 {
            Logs.emit(
                "diagnostics.crash.ingested",
                category: .diagnostics,
                fields: ["count": .integer(Int64(ingested))],
            )
        }
    }

    private func record(
        _ failure: FailureEvidence,
        source: String,
        process: ProcessIdentity = .current,
        date: Date = Date(),
    ) {
        recordGate.withLock { _ in
            do {
                try DiagnosticsContainer.ensure(container)
                let pending = PendingFailure(
                    failure: failure,
                    process: process,
                    source: source,
                    capturedAt: date,
                    tail: Log.shared.diagnosticTail(),
                )
                try pending.writeAtomically(to: pendingReportURL)
                Logs.emit(
                    "diagnostics.crash.recorded",
                    category: .diagnostics,
                    level: .error,
                    fields: ["exception": .text(failure.exception.name)],
                )
            } catch {
                Logs.emit(
                    "diagnostics.crash.recordFailed",
                    category: .diagnostics,
                    level: .error,
                    message: "A crash report could not be written",
                    error: error,
                )
            }
        }
    }

    private func readPersistedTail() -> DiagnosticTail {
        FileTree.read(DiagnosticTail.self, at: tailURL) ?? DiagnosticTail()
    }

    private func checkHeartbeat() {
        let elapsed = heartbeatInstant().map { $0.duration(to: ContinuousClock().now).secondsValue }
        guard let elapsed, elapsed >= 0, elapsed < Self.heartbeatTolerance else { return }

        Logs.emit(
            "diagnostics.crash.suspected",
            category: .diagnostics,
            level: .error,
            message: "Suspected crash: previous session heartbeat was fresh",
        )
    }

    private func startHeartbeat() {
        let task = OwnedTask.run {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.heartbeatInterval))
                guard !Task.isCancelled else { break }

                self.writeHeartbeat()
            }
        }
        heartbeatSource.withLock { current in
            current?.cancel()
            current = task
        }
    }

    private func writeHeartbeat() {
        do {
            try DiagnosticsContainer.ensure(container)
            let instant = try JSONEncoder().encode(ContinuousClock().now)
            try instant.write(to: heartbeatURL, options: .atomic)
            let tail = Log.shared.diagnosticTail()
            try tail.writeAtomically(to: tailURL)
            if let text = try? tail.jsonString() {
                NativeCrashCapture.setReportContext(tailJSON: text)
            }
        } catch {}
    }

    private func heartbeatInstant() -> ContinuousClock.Instant? {
        guard let data = try? Data(contentsOf: heartbeatURL) else { return nil }

        return try? JSONDecoder().decode(ContinuousClock.Instant.self, from: data)
    }

    var tailURL: URL {
        container.file(SignalRecorder.tailFileName)
    }

    var signalRecordURL: URL {
        container.file(SignalRecorder.recordFileName)
    }

    var heartbeatURL: URL {
        container.file(Self.heartbeatFileName)
    }

    var pendingReportURL: URL {
        container.file("pending.binpb")
    }

    func archivePendingReport() {
        guard let pending = FileTree.read(PendingFailure.self, at: pendingReportURL),
              persist(pending)
        else { return }

        FileTree.remove(pendingReportURL)
    }

    @discardableResult
    private func persist(_ pending: PendingFailure) -> Bool {
        var body = ReportBody()
        body.failure = pending.failure
        do {
            _ = try ReportCatalog.create(
                kind: pending.failure.kind,
                source: pending.source,
                summary: pending.failure.summary,
                process: pending.process,
                capturedAt: pending.capturedAt.date,
                body: body,
            )
            return true
        } catch {
            return false
        }
    }
}
