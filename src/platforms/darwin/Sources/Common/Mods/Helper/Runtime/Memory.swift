import Foundation
import ModsSDK
@_spi(Fuzzing) import WasmKit

enum GuestMemory {
    static func bytes(_ memory: Memory, _ pointer: Int, _ length: Int) -> [UInt8] {
        withSlice(memory) { slice in
            slice.read(offset: pointer, length: length) ?? []
        } ?? []
    }

    static func text(_ memory: Memory, _ pointer: Int, _ length: Int) -> String {
        String(bytes: bytes(memory, pointer, length), encoding: .utf8) ?? ""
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
        let bytes = withUnsafeBytes(of: &littleEndian) { Array($0) }
        return withSlice(memory) { slice in
            slice.write(offset: Int(pointer.i32), bytes: bytes)
        } ?? false
    }
}
