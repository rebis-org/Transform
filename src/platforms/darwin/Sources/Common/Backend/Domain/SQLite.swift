import SQLite3

private let transient: sqlite3_destructor_type = unsafe unsafeBitCast(-1, to: sqlite3_destructor_type.self)

@safe
final class SQLiteDatabase {
    fileprivate let handle: OpaquePointer

    init?(path: String) {
        var raw: OpaquePointer?
        let status = unsafe sqlite3_open_v2(
            path,
            &raw,
            SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX,
            nil,
        )
        guard status == SQLITE_OK, unsafe raw != nil else {
            unsafe sqlite3_close(raw)
            return nil
        }

        unsafe handle = raw.unsafelyUnwrapped
    }

    deinit {
        unsafe sqlite3_close(handle)
    }

    func prepare(_ sql: String) -> SQLiteStatement? {
        SQLiteStatement(self, sql)
    }

    @discardableResult
    func exec(_ sql: String) -> Bool {
        unsafe sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK
    }

    func lastInsertRowID() -> Int64 {
        unsafe sqlite3_last_insert_rowid(handle)
    }

    func watchCancellation(every rows: Int32) {
        unsafe sqlite3_progress_handler(handle, rows, cancellationHandler, nil)
    }

    func stopWatchingCancellation() {
        unsafe sqlite3_progress_handler(handle, 0, nil, nil)
    }
}

@safe
final class SQLiteStatement {
    private let handle: OpaquePointer

    init?(_ database: SQLiteDatabase, _ sql: String) {
        var raw: OpaquePointer?
        let status = unsafe sqlite3_prepare_v2(database.handle, sql, -1, &raw, nil)
        guard status == SQLITE_OK, unsafe raw != nil else { return nil }

        unsafe handle = raw.unsafelyUnwrapped
    }

    deinit {
        unsafe sqlite3_finalize(handle)
    }

    @discardableResult
    func step() -> Int32 {
        unsafe sqlite3_step(handle)
    }

    func reset() {
        unsafe sqlite3_reset(handle)
    }

    func bind(_ value: Bind, at index: Int32) {
        switch value {
        case let .text(text):
            bind(text: text, at: index)

        case let .integer(number):
            bind(int64: Int64(clamping: number), at: index)
        }
    }

    func bind(text: String, at index: Int32) {
        unsafe sqlite3_bind_text(handle, index, text, -1, transient)
    }

    func bind(int64: Int64, at index: Int32) {
        unsafe sqlite3_bind_int64(handle, index, int64)
    }

    func bindNull(at index: Int32) {
        unsafe sqlite3_bind_null(handle, index)
    }

    func int(_ column: Int32) -> Int32 {
        unsafe sqlite3_column_int(handle, column)
    }

    func int64(_ column: Int32) -> Int64 {
        unsafe sqlite3_column_int64(handle, column)
    }

    func text(_ column: Int32) -> String? {
        guard let text = unsafe sqlite3_column_text(handle, column) else { return nil }

        return unsafe String(cString: text)
    }

    func isNull(_ column: Int32) -> Bool {
        unsafe sqlite3_column_type(handle, column) == SQLITE_NULL
    }
}

private let cancellationHandler: @convention(c) (UnsafeMutableRawPointer?) -> Int32 = { _ in
    Task.isCancelled ? 1 : 0
}

enum Bind: Equatable {
    case text(String)
    case integer(UInt64)
}
