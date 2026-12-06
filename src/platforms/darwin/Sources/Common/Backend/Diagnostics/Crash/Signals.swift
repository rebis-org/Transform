public import Foundation
import CSubstrate
import Darwin
import Substrate
import Synchronization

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

        try? FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        let url = container.appending(path: recordFileName, directoryHint: .notDirectory)
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
           size > maximumStoreBytes {
            try? FileManager.default.removeItem(at: url)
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
