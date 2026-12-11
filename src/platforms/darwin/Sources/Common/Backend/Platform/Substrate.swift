internal import kernel
@_exported import Macros
@_exported import Substrate

public enum Logs {
    public static func emit(
        _ name: String,
        category: LogCategory,
        level: Level = .notice,
        message: @autoclosure () -> String = "",
        fields: Fields = [:],
        error: any Error? = nil,
        fileID: String = #fileID,
        filePath: String = #filePath,
        function: String = #function,
        line: UInt32 = #line,
    ) {
        guard level >= LogPreferences.Key.minimumLevelKey.value(in: .sharedSuite) else { return }

        Log.shared.emit(
            name,
            category: category,
            level: level,
            message: message(),
            fields: fields,
            error: error,
            location: Location(fileID: fileID, filePath: filePath, function: function, line: line),
        )
    }

    public static func withSpan<T>(
        _ name: String,
        category: LogCategory,
        fileID: String = #fileID,
        filePath: String = #filePath,
        function: String = #function,
        line: UInt32 = #line,
        _ body: (LogSpan) throws -> T,
    ) rethrows -> T {
        try Log.shared.withSpan(
            name,
            category: category,
            location: Location(fileID: fileID, filePath: filePath, function: function, line: line),
            body,
        )
    }

    public static func withSpan<T: Sendable>(
        _ name: String,
        category: LogCategory,
        fileID: String = #fileID,
        filePath: String = #filePath,
        function: String = #function,
        line: UInt32 = #line,
        _ body: @Sendable (LogSpan) async throws -> T,
    ) async rethrows -> T {
        try await Log.shared.withSpan(
            name,
            category: category,
            location: Location(fileID: fileID, filePath: filePath, function: function, line: line),
            body,
        )
    }

    public static func boot() {
        Log.shared.boot()
    }
}

@unsafe func kernelRequiredCapacity(
    _ call: (UnsafeMutablePointer<kernel_out>) -> kernel_status,
) -> (status: kernel_status, required: Int?) {
    var probe = unsafe kernel_out(ptr: nil, capacity: 0, used: 0)
    let status = withUnsafeMutablePointer(to: &probe) { pointer in
        unsafe call(pointer)
    }
    let used = unsafe probe.used
    guard status == KERNEL_STATUS_INSUFFICIENT_CAPACITY, used > 0 else { return (status, nil) }

    return (status, used)
}

@unsafe func kernelText(
    _ call: (UnsafeMutablePointer<kernel_out>) -> kernel_status,
) -> String? {
    guard let required = unsafe kernelRequiredCapacity(call).required else { return nil }

    var bytes = [UInt8](repeating: 0, count: required)
    return bytes.withUnsafeMutableBufferPointer { buffer -> String? in
        var out = unsafe kernel_out(ptr: buffer.baseAddress, capacity: buffer.count, used: 0)
        let status = withUnsafeMutablePointer(to: &out) { pointer in
            unsafe call(pointer)
        }
        let count = unsafe out.used
        guard status == KERNEL_STATUS_OK, count <= buffer.count else { return nil }

        return unsafe kernelText(buffer.baseAddress, length: count)
    }
}

extension String {
    @unsafe func withKernelSlice<Result>(_ body: (kernel_slice) -> Result) -> Result {
        withCString { pointer in
            unsafe body(kernelSlice(pointer))
        }
    }
}
