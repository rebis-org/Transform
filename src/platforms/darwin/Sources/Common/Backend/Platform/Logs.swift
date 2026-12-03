public import Substrate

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
