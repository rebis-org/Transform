import Darwin
import ModsSDK
@_spi(Fuzzing) import WasmKit

enum WasiPreview1 {
    enum Errno: UInt32 {
        case badf = 8
        case fault = 21
        case notsup = 58
        case notcapable = 76
    }

    enum Behavior {
        case success
        case sizes
        case clockResolution
        case clockTime
        case errno(Errno)
        case random
        case exit
    }

    struct Signature {
        let parameters: [ValueType]
        let results: [ValueType]

        init(_ text: String) {
            var parameters: [ValueType] = []
            var results: [ValueType] = []
            var inResults = false
            for byte in text.utf8 {
                switch byte {
                case 0x3E:
                    inResults = true

                case 0x69:
                    if inResults { results.append(.i32) } else { parameters.append(.i32) }

                case 0x6C:
                    if inResults { results.append(.i64) } else { parameters.append(.i64) }

                default:
                    preconditionFailure("A WASI signature states only i, l, and >.")
                }
            }
            self.parameters = parameters
            self.results = results
        }
    }

    struct Stub {
        let name: String
        let behavior: Behavior
        let signature: Signature

        init(_ name: String, _ behavior: Behavior, _ signature: String) {
            self.name = name
            self.behavior = behavior
            self.signature = Signature(signature)
        }
    }

    static let stubs: [Stub] = [
        .init("args_get", .success, "ii>i"),
        .init("args_sizes_get", .sizes, "ii>i"),
        .init("clock_res_get", .clockResolution, "ii>i"),
        .init("clock_time_get", .clockTime, "ili>i"),
        .init("environ_get", .success, "ii>i"),
        .init("environ_sizes_get", .sizes, "ii>i"),
        .init("fd_advise", .errno(.badf), "illi>i"),
        .init("fd_allocate", .errno(.badf), "ill>i"),
        .init("fd_close", .errno(.badf), "i>i"),
        .init("fd_datasync", .errno(.badf), "i>i"),
        .init("fd_fdstat_get", .errno(.badf), "ii>i"),
        .init("fd_fdstat_set_flags", .errno(.badf), "ii>i"),
        .init("fd_fdstat_set_rights", .errno(.badf), "ill>i"),
        .init("fd_filestat_get", .errno(.badf), "ii>i"),
        .init("fd_filestat_set_size", .errno(.badf), "il>i"),
        .init("fd_filestat_set_times", .errno(.badf), "illi>i"),
        .init("fd_pread", .errno(.badf), "iiili>i"),
        .init("fd_prestat_get", .errno(.badf), "ii>i"),
        .init("fd_prestat_dir_name", .errno(.badf), "iii>i"),
        .init("fd_pwrite", .errno(.badf), "iiili>i"),
        .init("fd_read", .errno(.badf), "iiii>i"),
        .init("fd_readdir", .errno(.badf), "iiili>i"),
        .init("fd_renumber", .errno(.badf), "ii>i"),
        .init("fd_seek", .errno(.badf), "ilii>i"),
        .init("fd_sync", .errno(.badf), "i>i"),
        .init("fd_tell", .errno(.badf), "ii>i"),
        .init("fd_write", .errno(.badf), "iiii>i"),
        .init("path_create_directory", .errno(.notcapable), "iii>i"),
        .init("path_filestat_get", .errno(.notcapable), "iiiii>i"),
        .init("path_filestat_set_times", .errno(.notcapable), "iiiilli>i"),
        .init("path_link", .errno(.notcapable), "iiiiiii>i"),
        .init("path_open", .errno(.notcapable), "iiiiillii>i"),
        .init("path_readlink", .errno(.notcapable), "iiiiii>i"),
        .init("path_remove_directory", .errno(.notcapable), "iii>i"),
        .init("path_rename", .errno(.notcapable), "iiiiii>i"),
        .init("path_symlink", .errno(.notcapable), "iiiii>i"),
        .init("path_unlink_file", .errno(.notcapable), "iii>i"),
        .init("poll_oneoff", .errno(.notsup), "iiii>i"),
        .init("proc_exit", .exit, "i>"),
        .init("random_get", .random, "ii>i"),
        .init("sched_yield", .success, ">i"),
        .init("sock_accept", .errno(.notsup), "iii>i"),
        .init("sock_recv", .errno(.notsup), "iiiiii>i"),
        .init("sock_send", .errno(.notsup), "iiiii>i"),
        .init("sock_shutdown", .errno(.notsup), "ii>i"),
    ]

    static func perform(
        _ behavior: Behavior,
        caller: borrowing Caller,
        arguments: [Value],
    ) throws -> [Value] {
        switch behavior {
        case .success:
            [.i32(0)]

        case .sizes:
            sizes(caller: caller, arguments: arguments)

        case .clockResolution:
            resolution(caller: caller, arguments: arguments)

        case .clockTime:
            time(caller: caller, arguments: arguments)

        case let .errno(value):
            failure(value)

        case .random:
            random(caller: caller, arguments: arguments)

        case .exit:
            throw WasmFault.terminated
        }
    }

    static func failure(_ value: Errno) -> [Value] {
        [.i32(value.rawValue)]
    }

    private static func resolution(caller: borrowing Caller, arguments: [Value]) -> [Value] {
        guard let memory = caller.instance?.exports[memory: "memory"],
              GuestMemory.write(UInt64(1), to: memory, at: arguments[1]) else {
            return failure(.fault)
        }

        return [.i32(0)]
    }

    private static func random(caller: borrowing Caller, arguments: [Value]) -> [Value] {
        guard let memory = caller.instance?.exports[memory: "memory"] else {
            return failure(.fault)
        }

        let offset = Int(arguments[0].i32)
        let count = Int(arguments[1].i32)
        return GuestMemory.withSlice(memory) { slice in
            guard slice.contains(offset: offset, length: count) else {
                return failure(.fault)
            }

            var generated = SystemRandomNumberGenerator()
            var cursor = offset
            var remaining = count
            while remaining > 0 {
                var chunk = generated.next()
                let take = min(remaining, MemoryLayout<UInt64>.size)
                let written = withUnsafeBytes(of: &chunk) { raw in
                    slice.write(offset: cursor, bytes: Array(raw.prefix(take)))
                }
                guard written else { return failure(.fault) }

                cursor += take
                remaining -= take
            }
            return [.i32(0)]
        } ?? failure(.fault)
    }

    private static func sizes(caller: borrowing Caller, arguments: [Value]) -> [Value] {
        guard let memory = caller.instance?.exports[memory: "memory"],
              GuestMemory.write(UInt32(0), to: memory, at: arguments[0]),
              GuestMemory.write(UInt32(0), to: memory, at: arguments[1]) else {
            return failure(.fault)
        }

        return [.i32(0)]
    }

    private static func time(caller: borrowing Caller, arguments: [Value]) -> [Value] {
        let now: UInt64 = switch arguments[0].i32 {
        case 0:
            clock_gettime_nsec_np(CLOCK_REALTIME)

        case 1:
            clock_gettime_nsec_np(CLOCK_UPTIME_RAW)

        case 2:
            clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)

        case 3:
            clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)

        default:
            clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        }
        guard let memory = caller.instance?.exports[memory: "memory"],
              GuestMemory.write(now, to: memory, at: arguments[2]) else {
            return failure(.fault)
        }

        return [.i32(0)]
    }
}
