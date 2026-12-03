internal import kernel
import Foundation

struct KernelBox<Record: Sendable>: Sendable {
    private let storage: [Record]

    init(_ record: Record) {
        storage = [record]
    }

    @unsafe func withUnsafePointer<Result>(_ body: (UnsafePointer<Record>) -> Result) -> Result {
        storage.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else {
                preconditionFailure("A one-element box always has storage.")
            }

            return unsafe body(base)
        }
    }
}

extension String {
    @unsafe func withKernelSlice<Result>(_ body: (kernel_slice) -> Result) -> Result {
        withCString { pointer in
            unsafe body(kernelSlice(pointer))
        }
    }
}

@unsafe func kernelText(_ call: (UnsafeMutablePointer<kernel_out>) -> kernel_status) -> String? {
    var probe = unsafe kernel_out(ptr: nil, capacity: 0, used: 0)
    let sized = withUnsafeMutablePointer(to: &probe) { pointer in
        unsafe call(pointer)
    }
    let required = unsafe probe.used
    guard sized == KERNEL_STATUS_INSUFFICIENT_CAPACITY, required > 0 else { return nil }

    var bytes = [UInt8](repeating: 0, count: required)
    return bytes.withUnsafeMutableBufferPointer { buffer -> String? in
        var out = unsafe kernel_out(ptr: buffer.baseAddress, capacity: buffer.count, used: 0)
        let written = withUnsafeMutablePointer(to: &out) { pointer in
            unsafe call(pointer)
        }
        let count = unsafe out.used
        guard written == KERNEL_STATUS_OK, count <= buffer.count else { return nil }

        return unsafe String(bytes: buffer[..<count], encoding: .utf8)
    }
}

enum RuleLimits {
    static let patternLength = Int(KERNEL_EXCLUSION_MAX_PATTERN)
    static let ruleCount = Int(KERNEL_EXCLUSION_SET_MAX_RULES)
}
