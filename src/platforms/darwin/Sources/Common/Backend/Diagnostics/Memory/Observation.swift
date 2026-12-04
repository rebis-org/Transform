import Darwin
import Foundation
import Substrate

struct MemorySample: Sendable {
    let footprintBytes: UInt64
    let headroomBytes: UInt64
    let state: MemoryPressureState
    let takenAt: Date
}

enum MemoryPressureState: Int32, Sendable {
    case normal = 1
    case armed = 2
    case triggered = 3
}

struct MemoryBudget: Sendable {
    var armedFraction = 0.75
    var triggerFraction = 0.9

    func state(footprintBytes: UInt64, headroomBytes: UInt64) -> MemoryPressureState {
        guard headroomBytes > 0 else { return .normal }

        let reachable = Double(footprintBytes) + Double(headroomBytes)
        guard reachable > 0 else { return .normal }

        let consumed = Double(footprintBytes) / reachable
        if consumed >= triggerFraction { return .triggered }
        if consumed >= armedFraction { return .armed }
        return .normal
    }
}

enum MemorySampler {
    private struct TaskMemory {
        let footprintBytes: UInt64
        let limitBytes: UInt64
    }

    static func sample(budget: MemoryBudget) -> MemorySample? {
        guard let memory = read() else { return nil }

        let headroom = memory.limitBytes > 0 ? memory.limitBytes : availableHeadroom()
        return MemorySample(
            footprintBytes: memory.footprintBytes,
            headroomBytes: headroom,
            state: budget.state(
                footprintBytes: memory.footprintBytes,
                headroomBytes: headroom,
            ),
            takenAt: Date(),
        )
    }

    private static func read() -> TaskMemory? {
        var info = task_vm_info()
        var count = mach_msg_type_number_t(
            UInt32(MemoryLayout<task_vm_info>.size) / UInt32(MemoryLayout<integer_t>.size),
        )
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            unsafe task_info(
                mach_task_self_,
                task_flavor_t(TASK_VM_INFO),
                task_info_t(OpaquePointer(pointer)),
                &count,
            )
        }
        guard result == KERN_SUCCESS else { return nil }

        return TaskMemory(
            footprintBytes: info.phys_footprint,
            limitBytes: info.limit_bytes_remaining,
        )
    }

    private static func availableHeadroom() -> UInt64 {
        #if os(iOS)
            if let function = availableMemoryFunction {
                return UInt64(function())
            }
        #endif
        return 0
    }

    #if os(iOS)
        private static let availableMemoryFunction: (@convention(c) () -> Int)? = {
            guard let symbol = unsafe dlsym(
                UnsafeMutableRawPointer(bitPattern: -2),
                "os_proc_available_memory",
            ) else { return nil }

            return unsafe unsafeBitCast(symbol, to: (@convention(c) () -> Int).self)
        }()
    #endif
}

final class MemoryPressureWatcher: Sendable {
    enum Level: Sendable {
        case warning
        case critical
    }

    private let source: Locked<DispatchSource?>

    init(handler: @escaping @Sendable (Level) -> Void) {
        let box = Locked<DispatchSource?>(nil)
        source = box

        let pressure = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
            queue: .global(qos: .utility),
        )
        guard let stored = pressure as? DispatchSource else {
            pressure.cancel()
            Logs.emit(
                "diagnostics.memoryPressure.unavailable",
                category: .diagnostics,
                level: .error,
                message: "Memory pressure source is unavailable; pressure events stay unobserved",
            )
            return
        }

        stored.setEventHandler { [pressure] in
            handler(pressure.data.contains(.critical) ? .critical : .warning)
        }
        stored.resume()
        box.withLock { $0 = stored }
    }

    func cancel() {
        source.withLock { source in
            source?.cancel()
            source = nil
        }
    }
}
