import Darwin
import Foundation
import Macros
import ModsSDK
@_spi(Fuzzing) import WasmKit

@MemberwiseInit(access: "internal")
struct GuestSpan {
    let pointer: Int
    let count: Int

    init(arguments: [Value], pair: Int) {
        pointer = Int(arguments[pair * 2].i32)
        count = Int(arguments[pair * 2 + 1].i32)
    }

    var arguments: [Value] {
        [.i32(UInt32(pointer)), .i32(UInt32(count))]
    }
}

enum GuestMemory {
    static func memory(in caller: borrowing Caller) -> Memory? {
        caller.instance?.exports[memory: "memory"]
    }

    static func bytes(_ memory: Memory, _ pointer: Int, _ length: Int) -> [UInt8] {
        withSlice(memory) { slice in
            slice.read(offset: pointer, length: length) ?? []
        } ?? []
    }

    static func bytes(_ memory: Memory, _ span: GuestSpan) -> [UInt8] {
        bytes(memory, span.pointer, span.count)
    }

    static func text(_ memory: Memory, _ pointer: Int, _ length: Int) -> String {
        String(bytes: bytes(memory, pointer, length), encoding: .utf8) ?? ""
    }

    static func text(_ memory: Memory, _ span: GuestSpan) -> String {
        text(memory, span.pointer, span.count)
    }

    static func withSlice<T>(_ memory: Memory, _ body: (MemorySlice) -> T) -> T? {
        do {
            return try memory.withUnsafeMutableBufferPointer(offset: 0, count: memory.byteCount) { buffer -> T? in
                guard let base = buffer.baseAddress else { return nil }

                return body(unsafe MemorySlice(base: UnsafeMutableRawPointer(base), count: buffer.count))
            }
        } catch {
            return nil
        }
    }

    static func write(_ value: some FixedWidthInteger, to memory: Memory, at pointer: Value) -> Bool {
        var littleEndian = value.littleEndian
        return withUnsafeBytes(of: &littleEndian) { raw in
            write(Array(raw), to: memory, at: Int(pointer.i32))
        }
    }

    static func write(_ bytes: [UInt8], to memory: Memory, at pointer: Int) -> Bool {
        withSlice(memory) { slice in
            slice.write(offset: pointer, bytes: bytes)
        } ?? false
    }

    static func write(_ parts: [[UInt8]], to memory: Memory, at base: Int) -> [GuestSpan]? {
        var result: [GuestSpan]?
        _ = withSlice(memory) { slice in
            var spans: [GuestSpan] = []
            spans.reserveCapacity(parts.count)
            var offset = base
            for part in parts {
                guard slice.write(offset: offset, bytes: part) else { return }

                spans.append(GuestSpan(pointer: offset, count: part.count))
                offset += part.count
            }
            result = spans
        }
        return result
    }
}

enum Footprint {
    static func current() -> UInt64? {
        var info = task_vm_info()
        var count = mach_msg_type_number_t(
            UInt32(MemoryLayout<task_vm_info>.size) / UInt32(MemoryLayout<integer_t>.size),
        )
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            task_info(
                mach_task_self_,
                task_flavor_t(TASK_VM_INFO),
                task_info_t(OpaquePointer(pointer)),
                &count,
            )
        }
        guard result == KERN_SUCCESS else { return nil }

        return info.phys_footprint
    }
}
