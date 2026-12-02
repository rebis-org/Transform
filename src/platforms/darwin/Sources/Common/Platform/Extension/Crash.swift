#if canImport(CrashReportExtension)
    public import CrashReportExtension
#endif
public import Foundation
import Darwin
import Macros
import Substrate

@MemberwiseInit
public struct ExtensionCrashEnvelope: Codable, Sendable {
    public struct ExtensionBinaryImage: Codable, Sendable {
        public let uuid: UUID?
        public let path: String
        public let baseAddress: UInt64?
        public let size: UInt64?
    }

    public struct Frame: Codable, Sendable {
        public let symbol: String
        public let file: String?
        public let line: Int?
        public let offset: UInt64?
    }

    public struct Thread: Codable, Sendable {
        public let triggered: Bool
        public let name: String?
        public let frames: [Frame]
    }

    public let exception: Int32
    public let codes: [UInt64]
    public let binaryImages: [ExtensionBinaryImage]
    public let appVersion: String?
    public let appBuild: String?
    public let threads: [Thread]?
    public let timestamp: Date?
}

public enum CrashInbox {
    private static let directory = "crash-reports/incoming"

    public static func write(_ envelope: ExtensionCrashEnvelope) {
        guard let incoming = inboxURL() else { return }

        try? FileManager.default.createDirectory(at: incoming, withIntermediateDirectories: true)
        let url = incoming.appending(path: "\(UUID().uuidString).json", directoryHint: .notDirectory)
        try? JSONEncoder().encode(envelope).write(to: url)
    }

    public static func scan() -> [(url: URL, envelope: ExtensionCrashEnvelope?)] {
        guard let incoming = inboxURL(),
              let files = try? FileManager.default.contentsOfDirectory(
                  at: incoming, includingPropertiesForKeys: nil,
              )
        else { return [] }

        return files.filter { $0.pathExtension == "json" }.map { url in
            let envelope = try? JSONDecoder().decode(
                ExtensionCrashEnvelope.self, from: Data(contentsOf: url),
            )
            return (url, envelope)
        }
    }

    public static func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    private static func inboxURL() -> URL? {
        let container = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: AppGroup.identifier,
        )
        return container?.appending(path: directory, directoryHint: .isDirectory)
    }
}

#if canImport(CrashReportExtension)

    @available(anyAppleOS 27.0, *)
    public enum CrashReporting {
        public static func submit(process: CrashedProcess) {
            submit(ExtensionCrashEnvelope(
                exception: process.reason.exception,
                codes: process.reason.codes,
                binaryImages: process.binaryImages.map {
                    ExtensionCrashEnvelope.ExtensionBinaryImage(
                        uuid: $0.uuid,
                        path: $0.path,
                        baseAddress: $0.baseAddress,
                        size: $0.size,
                    )
                },
                appVersion: bundleString(for: "CFBundleShortVersionString"),
                appBuild: bundleString(for: "CFBundleVersion"),
                threads: threads(of: process),
                timestamp: Date(),
            ))
        }

        public static func submit(_ envelope: ExtensionCrashEnvelope) {
            CrashInbox.write(envelope)
        }

        private static func bundleString(for key: String) -> String? {
            Bundle.main.object(forInfoDictionaryKey: key) as? String
        }

        private static func threads(of process: CrashedProcess) -> [ExtensionCrashEnvelope.Thread] {
            let maximumThreads = 32
            let maximumFrames = 8

            var list: thread_act_array_t?
            var count: mach_msg_type_number_t = 0
            let status = unsafe task_threads(process.corpsePort, &list, &count)
            guard status == KERN_SUCCESS, let list = unsafe list else { return [] }

            defer {
                unsafe vm_deallocate(
                    mach_task_self_,
                    vm_address_t(UInt(bitPattern: list)),
                    vm_size_t(Int(count) * MemoryLayout<thread_t>.stride),
                )
            }

            var registersByThread: [[UInt64]] = []
            var addresses: [UInt64] = []
            for index in 0 ..< min(Int(count), maximumThreads) {
                let thread = unsafe list[index]
                defer { _ = unsafe mach_port_deallocate(mach_task_self_, thread) }

                let registers = registers(of: thread)
                registersByThread.append(registers)
                addresses.append(contentsOf: registers)
            }

            let resolved = process.symbolicateAddresses(addresses)
            var result: [ExtensionCrashEnvelope.Thread] = []
            var cursor = 0
            for registers in registersByThread {
                var frames: [ExtensionCrashEnvelope.Frame] = []
                for _ in registers where frames.count < maximumFrames {
                    guard cursor < resolved.count else { break }

                    for frame in resolved[cursor].prefix(maximumFrames - frames.count) {
                        frames.append(ExtensionCrashEnvelope.Frame(
                            symbol: frame.symbol,
                            file: frame.sourceFile,
                            line: frame.sourceLine,
                            offset: frame.symbolOffset,
                        ))
                    }
                    cursor += 1
                }

                guard !frames.isEmpty else { continue }

                result.append(ExtensionCrashEnvelope.Thread(
                    triggered: false,
                    name: nil,
                    frames: frames,
                ))
            }
            return result
        }

        private static func registers(of thread: thread_t) -> [UInt64] {
            #if arch(arm64)
                var state = arm_thread_state64_t()
                var count = mach_msg_type_number_t(
                    MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<natural_t>.size,
                )
                let result = withUnsafeMutablePointer(to: &state) { pointer in
                    unsafe pointer.withMemoryRebound(to: natural_t.self, capacity: Int(count)) { rebound in
                        unsafe thread_get_state(thread, ARM_THREAD_STATE64, rebound, &count)
                    }
                }
                guard result == KERN_SUCCESS else { return [] }

                return [state.__pc, state.__lr]
            #elseif arch(x86_64)
                var state = x86_thread_state64_t()
                var count = mach_msg_type_number_t(
                    MemoryLayout<x86_thread_state64_t>.size / MemoryLayout<natural_t>.size,
                )
                let result = withUnsafeMutablePointer(to: &state) { pointer in
                    unsafe pointer.withMemoryRebound(to: natural_t.self, capacity: Int(count)) { rebound in
                        unsafe thread_get_state(thread, x86_THREAD_STATE64, rebound, &count)
                    }
                }
                guard result == KERN_SUCCESS else { return [] }

                return [state.__rip]
            #else
                _ = thread
                return []
            #endif
        }
    }
#endif
