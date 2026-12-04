public import Foundation
public import Substrate
import Macros
import SwiftProtobuf

@MemberwiseInit
public struct TerminationAttribution: Sendable {
    public let date: Date
    public let reason: String
    public let bundleID: String?
    public let processName: String?
}

struct FailureReport: Sendable {
    var type = "nsexception"
    var name: String
    var reason: String?
    var stackTrace = ""
    var threads: [FailureEvidence.Thread]?
    var images: [FailureEvidence.Image] = []
    var attribution: String?
    var diagnosis: String?

    static func stack(_ name: String, reason: String?, trace: String) -> Self {
        Self(name: name, reason: reason, stackTrace: trace)
    }

    var kind: ReportKind {
        if name == "Hang" { .hang } else { .crash }
    }

    var summary: String {
        guard let reason, !reason.isEmpty else { return name }

        return "\(name): \(reason)"
    }

    func evidence(tail: DiagnosticTail = DiagnosticTail()) -> FailureEvidence {
        var evidence = FailureEvidence()
        var exception = FailureEvidence.Exception()
        exception.type = type
        exception.name = name
        if let reason { exception.reason = reason }
        evidence.exception = exception
        evidence.threads = threads ?? [.stack(stackTrace)]
        evidence.tail = tail
        if let attribution { evidence.attribution = attribution }
        evidence.images = images
        if let diagnosis { evidence.diagnosis = diagnosis }
        return evidence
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

struct CrashIdentity: Sendable {
    let process: String?
    let bundleID: String?
    let signal: Int32?
    let date: Date?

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
        if exception.name == "Hang" { .hang } else { .crash }
    }

    var summary: String {
        if exception.reason.isEmpty { exception.name } else { "\(exception.name): \(exception.reason)" }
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
        failure: FailureReport,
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
        self.failure = failure.evidence(tail: tail)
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
        self = FailureReport(
            type: exceptionType,
            name: exceptionName,
            reason: exceptionReason,
            stackTrace: stackTrace,
            threads: threads,
            images: images ?? [],
            attribution: attribution,
            diagnosis: diagnosis,
        ).evidence(tail: tail)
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
