public import Foundation
import Macros
import SQLite3

public enum EntryIndex {
    public enum Backend: String, Codable, CaseIterable, Sendable {
        case database = "database"
        case mapped = "mapped"
    }

    @MemberwiseInit
    public struct Record: Equatable, Sendable {
        public var path: String
        public var name: String
        public var isDirectory: Bool
        public var size: UInt64?
        public var modified: UInt64?
    }

    @MemberwiseInit
    public struct Hit: Equatable, Sendable, Identifiable {
        public var id: String { "\(archive.fileSystemPath)\u{0}\(entryPath)" }
        public let archive: URL
        public let entryPath: String
        public let isDirectory: Bool
    }

    public enum SearchOutcome: Equatable, Sendable {
        case hits([Hit])
        case invalidQuery
    }

    struct SearchRequest: Sendable {
        var query: String
        var limit: Int
        var archives: [String]?

        func admit(indexed: Set<String>) async -> Admission {
            guard limit > 0,
                  !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { return .hits([]) }

            if let archives, archives.isEmpty { return .hits([]) }
            guard let plan = EntryQuery.plan(query) else { return .invalidQuery }

            let live = await EntryIndex.liveArchivePaths(indexed)
            let scope = archives.map(Set.init)
            let allowed = scope.map { $0.intersection(live) } ?? live
            guard !allowed.isEmpty else { return .hits([]) }

            let filter = scope == nil && allowed == indexed ? nil : allowed.sorted()
            return .run(plan: plan, allowed: allowed, filter: filter)
        }
    }

    enum Admission: Sendable {
        case hits([Hit])
        case invalidQuery
        case run(plan: EntryQuery.Plan, allowed: Set<String>, filter: [String]?)
    }

    static func liveArchivePaths(_ paths: Set<String>) async -> Set<String> {
        await OwnedTask.value(priority: .utility) {
            let fileManager = FileManager.default
            return Set(paths.filter { fileManager.fileExists(atPath: $0) })
        }
    }

    protocol Store: Sendable {
        @discardableResult
        func replaceArchive(_ archive: URL, records: [Record]) async -> Bool

        @discardableResult
        func replaceAll(_ groups: [(archive: URL, records: [Record])]) async -> Bool

        func archiveCount() async -> Int

        func dump() async -> [(archive: URL, records: [Record])]

        func search(_ query: String, limit: Int, archives: [String]?) async -> SearchOutcome
    }
}

extension EntryIndex {
    enum Snapshot {
        static let magic: UInt32 = 0x5844_4954
        static let version: UInt16 = 3

        enum Header {
            static let size = 64
            static let magic = 0
            static let version = 4
            static let headerSize = 6
            static let entries = 8
            static let archives = 12
            static let namesOffset = 16
            static let namesBytes = 20
            static let archiveOffset = 24
            static let entryOffset = 28
            static let total = 32
        }

        enum Archive {
            static let stride = 24
            static let name = 0
            static let nameLength = 4
            static let first = 8
            static let count = 12
        }

        enum Entry {
            static let stride = 36
            static let name = 0
            static let nameLength = 4
            static let path = 8
            static let pathLength = 12
            static let flags = 16
            static let types = 18
            static let size = 20
            static let modified = 28

            static let directoryFlag: UInt16 = 1
            static let sizeFlag: UInt16 = 2
            static let modifiedFlag: UInt16 = 4
            static let knownFlags: UInt16 = directoryFlag | sizeFlag | modifiedFlag
        }

        static func encode(
            _ groups: [(archive: URL, records: [EntryIndex.Record])],
            classifier: EntryType.Classifier,
        ) -> Data? {
            let poolDemand = groups.reduce(0) { total, group in
                total + group.archive.fileSystemPath.utf8.count
                    + group.records.reduce(0) { $0 + $1.name.utf8.count + $1.path.utf8.count }
            }
            guard poolDemand <= Int(UInt32.max) else { return nil }

            var pool: [UInt8] = []
            var interned: [String: UInt32] = [:]
            var classified: [String: UInt16] = [:]
            var archives: [ArchiveRow] = []
            var entries: [EntryRow] = []

            func intern(_ text: String) -> (offset: UInt32, length: UInt32) {
                if let offset = interned[text] {
                    return (offset, UInt32(text.utf8.count))
                }
                let offset = UInt32(pool.count)
                pool.append(contentsOf: text.utf8)
                interned[text] = offset
                return (offset, UInt32(text.utf8.count))
            }

            for group in groups.sorted(by: { $0.archive.fileSystemPath.utf8.lexicographicallyPrecedes($1.archive.fileSystemPath.utf8) }) {
                let archive = intern(group.archive.fileSystemPath)
                let first = UInt32(entries.count)
                for record in group.records.sorted(by: { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }) {
                    let name = intern(record.name)
                    let path = UInt32(pool.count)
                    pool.append(contentsOf: record.path.utf8)
                    var flags: UInt16 = record.isDirectory ? Entry.directoryFlag : 0
                    if record.size != nil { flags |= Entry.sizeFlag }
                    if record.modified != nil { flags |= Entry.modifiedFlag }
                    let types = record.isDirectory
                        ? 0
                        : (classified[record.name] ?? classifier.categories(of: record.name).rawValue)
                    if !record.isDirectory { classified[record.name] = types }
                    entries.append(EntryRow(
                        name: name.offset,
                        nameLength: name.length,
                        path: path,
                        pathLength: UInt32(record.path.utf8.count),
                        flags: flags,
                        types: types,
                        size: record.size ?? 0,
                        modified: record.modified ?? 0,
                    ))
                }
                archives.append(ArchiveRow(
                    name: archive.offset,
                    length: archive.length,
                    first: first,
                    count: UInt32(group.records.count),
                ))
            }

            let namesOffset = Header.size
            let archiveOffset = align(namesOffset + pool.count)
            let entryOffset = align(archiveOffset + archives.count * Archive.stride)
            let total = entryOffset + entries.count * Entry.stride
            guard archives.count <= Int(UInt32.max),
                  entries.count <= Int(UInt32.max),
                  archiveOffset <= Int(UInt32.max),
                  entryOffset <= Int(UInt32.max)
            else { return nil }

            var bytes: [UInt8] = []
            bytes.reserveCapacity(total)
            append(magic, to: &bytes)
            append(version, to: &bytes)
            append(UInt16(Header.size), to: &bytes)
            append(UInt32(entries.count), to: &bytes)
            append(UInt32(archives.count), to: &bytes)
            append(UInt32(namesOffset), to: &bytes)
            append(UInt32(pool.count), to: &bytes)
            append(UInt32(archiveOffset), to: &bytes)
            append(UInt32(entryOffset), to: &bytes)
            append(UInt64(total), to: &bytes)
            bytes.append(contentsOf: [UInt8](repeating: 0, count: Header.size - bytes.count))

            bytes.append(contentsOf: pool)
            bytes.append(contentsOf: [UInt8](repeating: 0, count: archiveOffset - namesOffset - pool.count))
            for archive in archives {
                append(archive.name, to: &bytes)
                append(archive.length, to: &bytes)
                append(archive.first, to: &bytes)
                append(archive.count, to: &bytes)
                append(UInt64(0), to: &bytes)
            }
            for entry in entries {
                append(entry.name, to: &bytes)
                append(entry.nameLength, to: &bytes)
                append(entry.path, to: &bytes)
                append(entry.pathLength, to: &bytes)
                append(entry.flags, to: &bytes)
                append(entry.types, to: &bytes)
                append(entry.size, to: &bytes)
                append(entry.modified, to: &bytes)
            }
            return Data(bytes)
        }

        private static func align(_ value: Int) -> Int {
            (value + 7) & ~7
        }

        private static func append<T: FixedWidthInteger>(_ value: T, to bytes: inout [UInt8]) {
            let word = value.littleEndian
            var shift = 0
            while shift < T.bitWidth {
                bytes.append(UInt8(truncatingIfNeeded: word >> T(shift)))
                shift += 8
            }
        }

        static func image(_ bytes: Data) -> EntryIndexImage? {
            guard bytes.count >= Header.size else { return nil }

            return unsafe bytes.withUnsafeBytes { buffer in
                guard unsafe read32(buffer, Header.magic) == magic,
                      unsafe read16(buffer, Header.version) == version,
                      Int(unsafe read16(buffer, Header.headerSize)) >= Header.size,
                      unsafe read64(buffer, Header.total) == UInt64(bytes.count)
                else { return nil }

                let entries = Int(unsafe read32(buffer, Header.entries))
                let archives = Int(unsafe read32(buffer, Header.archives))
                let namesOffset = Int(unsafe read32(buffer, Header.namesOffset))
                let namesBytes = Int(unsafe read32(buffer, Header.namesBytes))
                let archiveOffset = Int(unsafe read32(buffer, Header.archiveOffset))
                let entryOffset = Int(unsafe read32(buffer, Header.entryOffset))

                guard namesOffset >= Header.size,
                      namesOffset + namesBytes <= archiveOffset,
                      archiveOffset + archives * Archive.stride <= entryOffset,
                      entryOffset + entries * Entry.stride <= bytes.count
                else { return nil }

                let pool = 0 ..< namesBytes
                for index in 0 ..< archives {
                    let base = archiveOffset + index * Archive.stride
                    guard
                        pool.containsRange(Int(unsafe read32(buffer, base + Archive.name)), Int(unsafe read32(buffer, base + Archive.nameLength))),
                        Int(unsafe read32(buffer, base + Archive.first)) + Int(unsafe read32(buffer, base + Archive.count)) <= entries
                    else { return nil }
                }
                for index in 0 ..< entries {
                    let base = entryOffset + index * Entry.stride
                    guard
                        pool.containsRange(Int(unsafe read32(buffer, base + Entry.name)), Int(unsafe read32(buffer, base + Entry.nameLength))),
                        pool.containsRange(Int(unsafe read32(buffer, base + Entry.path)), Int(unsafe read32(buffer, base + Entry.pathLength))),
                        unsafe read16(buffer, base + Entry.flags) & ~Entry.knownFlags == 0,
                        unsafe read16(buffer, base + Entry.types) & ~EntryType.every.rawValue == 0
                    else { return nil }
                }

                return EntryIndexImage(
                    bytes: bytes,
                    archiveCount: archives,
                    namesOffset: namesOffset,
                    archiveOffset: archiveOffset,
                    entryOffset: entryOffset,
                )
            }
        }
    }
}

@MemberwiseInit(access: "fileprivate")
private struct ArchiveRow {
    var name: UInt32
    var length: UInt32
    var first: UInt32
    var count: UInt32
}

@MemberwiseInit(access: "fileprivate")
private struct EntryRow {
    var name: UInt32
    var nameLength: UInt32
    var path: UInt32
    var pathLength: UInt32
    var flags: UInt16
    var types: UInt16
    var size: UInt64
    var modified: UInt64
}

private struct EntryFields {
    let entry: Int
    let name: Int
    let nameLength: Int
    let path: Int
    let pathLength: Int
    let flags: UInt16

    init(_ buffer: UnsafeRawBufferPointer, _ entry: Int, namesOffset: Int) {
        self.entry = entry
        name = namesOffset + Int(unsafe read32(buffer, entry + EntryIndex.Snapshot.Entry.name))
        nameLength = Int(unsafe read32(buffer, entry + EntryIndex.Snapshot.Entry.nameLength))
        path = namesOffset + Int(unsafe read32(buffer, entry + EntryIndex.Snapshot.Entry.path))
        pathLength = Int(unsafe read32(buffer, entry + EntryIndex.Snapshot.Entry.pathLength))
        flags = unsafe read16(buffer, entry + EntryIndex.Snapshot.Entry.flags)
    }

    var isDirectory: Bool { flags & EntryIndex.Snapshot.Entry.directoryFlag != 0 }

    func types(_ buffer: UnsafeRawBufferPointer) -> UInt16 {
        unsafe read16(buffer, entry + EntryIndex.Snapshot.Entry.types)
    }

    func measured(_ buffer: UnsafeRawBufferPointer, flag: UInt16, at offset: Int) -> UInt64? {
        guard flags & flag != 0 else { return nil }

        return unsafe read64(buffer, entry + offset)
    }
}

@MemberwiseInit
struct SnapshotHit: Sendable {
    let archive: URL
    let path: String
    let isDirectory: Bool
}

@MemberwiseInit
struct EntryIndexImage: Sendable {
    let bytes: Data
    let archiveCount: Int
    let namesOffset: Int
    let archiveOffset: Int
    let entryOffset: Int

    struct ArchiveSlice {
        let url: URL
        let first: Int
        let count: Int
    }

    @unsafe
    private func archive(
        at index: Int,
        _ buffer: UnsafeRawBufferPointer,
    ) -> ArchiveSlice {
        let base = archiveOffset + index * EntryIndex.Snapshot.Archive.stride
        let url = URL(
            filePath: unsafe string(
                buffer,
                namesOffset + Int(unsafe read32(buffer, base + EntryIndex.Snapshot.Archive.name)),
                Int(unsafe read32(buffer, base + EntryIndex.Snapshot.Archive.nameLength)),
            ),
            directoryHint: .notDirectory,
        )
        return ArchiveSlice(
            url: url,
            first: Int(unsafe read32(buffer, base + EntryIndex.Snapshot.Archive.first)),
            count: Int(unsafe read32(buffer, base + EntryIndex.Snapshot.Archive.count)),
        )
    }

    var archivePaths: Set<String> {
        unsafe bytes.withUnsafeBytes { buffer in
            Set((0 ..< archiveCount).map { index in
                unsafe archive(at: index, buffer).url.fileSystemPath
            })
        }
    }

    func groups() -> [(archive: URL, records: [EntryIndex.Record])] {
        unsafe bytes.withUnsafeBytes { buffer in
            (0 ..< archiveCount).map { index in
                let archive = unsafe archive(at: index, buffer)
                let records: [EntryIndex.Record] = (archive.first ..< (archive.first + archive.count)).map { ordinal in
                    let fields = unsafe EntryFields(
                        buffer,
                        entryOffset + ordinal * EntryIndex.Snapshot.Entry.stride,
                        namesOffset: namesOffset,
                    )
                    return EntryIndex.Record(
                        path: unsafe string(buffer, fields.path, fields.pathLength),
                        name: unsafe string(buffer, fields.name, fields.nameLength),
                        isDirectory: fields.isDirectory,
                        size: unsafe fields.measured(
                            buffer,
                            flag: EntryIndex.Snapshot.Entry.sizeFlag,
                            at: EntryIndex.Snapshot.Entry.size,
                        ),
                        modified: unsafe fields.measured(
                            buffer,
                            flag: EntryIndex.Snapshot.Entry.modifiedFlag,
                            at: EntryIndex.Snapshot.Entry.modified,
                        ),
                    )
                }
                return (archive.url, records)
            }
        }
    }

    func hits(for plan: EntryQuery.Plan, limit: Int, allowed: Set<String>?) -> [SnapshotHit] {
        guard limit > 0 else { return [] }

        return unsafe bytes.withUnsafeBytes { buffer in
            var hits: [SnapshotHit] = []
            for index in 0 ..< archiveCount {
                let archive = unsafe archive(at: index, buffer)
                if let allowed, !allowed.contains(archive.url.fileSystemPath) { continue }

                for ordinal in archive.first ..< (archive.first + archive.count) {
                    guard hits.count < limit else { return hits }

                    if ordinal & 0x1FF == 0, Task.isCancelled { return [] }

                    let fields = unsafe EntryFields(
                        buffer,
                        entryOffset + ordinal * EntryIndex.Snapshot.Entry.stride,
                        namesOffset: namesOffset,
                    )
                    guard unsafe Self.matches(plan.node, buffer, fields) else { continue }

                    hits.append(SnapshotHit(
                        archive: archive.url,
                        path: unsafe string(buffer, fields.path, fields.pathLength),
                        isDirectory: fields.isDirectory,
                    ))
                }
            }
            return hits
        }
    }

    private static func matches(_ node: EntryQuery.Plan.Node, _ buffer: UnsafeRawBufferPointer, _ fields: EntryFields) -> Bool {
        switch node {
        case let .term(text):
            let inName = unsafe contains(buffer, at: fields.name, length: fields.nameLength, folded: text.folded)
            let inPath = unsafe contains(buffer, at: fields.path, length: fields.pathLength, folded: text.folded)
            return inName || inPath

        case let .pattern(pattern):
            let inName = unsafe glob(buffer, at: fields.name, length: fields.nameLength, pattern: pattern.folded)
            let inPath = unsafe glob(buffer, at: fields.path, length: fields.pathLength, pattern: pattern.folded)
            return inName || inPath

        case let .ext(names):
            return names.contains { suffix in
                unsafe endsWith(buffer, at: fields.path, length: fields.pathLength, folded: suffix.folded)
            }

        case let .category(types):
            if fields.isDirectory { return false }

            return unsafe fields.types(buffer) & types.rawValue != 0

        case .folder:
            return fields.isDirectory

        case .file:
            return !fields.isDirectory

        case let .size(range):
            guard let value = unsafe fields.measured(
                buffer,
                flag: EntryIndex.Snapshot.Entry.sizeFlag,
                at: EntryIndex.Snapshot.Entry.size,
            ) else { return false }

            return range.contains(value)

        case let .modified(range):
            guard let value = unsafe fields.measured(
                buffer,
                flag: EntryIndex.Snapshot.Entry.modifiedFlag,
                at: EntryIndex.Snapshot.Entry.modified,
            ) else { return false }

            return range.contains(value)

        case let .and(nodes):
            return nodes.allSatisfy { unsafe matches($0, buffer, fields) }

        case let .or(nodes):
            return nodes.contains { unsafe matches($0, buffer, fields) }

        case let .not(node):
            let matched = unsafe matches(node, buffer, fields)
            return !matched
        }
    }
}

private func read16(_ buffer: UnsafeRawBufferPointer, _ offset: Int) -> UInt16 {
    UInt16(littleEndian: unsafe buffer.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
}

private func read32(_ buffer: UnsafeRawBufferPointer, _ offset: Int) -> UInt32 {
    UInt32(littleEndian: unsafe buffer.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
}

private func read64(_ buffer: UnsafeRawBufferPointer, _ offset: Int) -> UInt64 {
    UInt64(littleEndian: unsafe buffer.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
}

private func string(_ buffer: UnsafeRawBufferPointer, _ offset: Int, _ length: Int) -> String {
    unsafe String(decoding: buffer[offset ..< (offset + length)], as: UTF8.self)
}

private func contains(_ buffer: UnsafeRawBufferPointer, at offset: Int, length: Int, folded: [UInt8]) -> Bool {
    guard length >= folded.count else { return false }

    var start = 0
    let last = length - folded.count
    while start <= last {
        var index = 0
        while index < folded.count, ASCII.fold(unsafe buffer[offset + start + index]) == folded[index] {
            index += 1
        }
        if index == folded.count { return true }
        start += 1
    }
    return false
}

private func glob(_ buffer: UnsafeRawBufferPointer, at offset: Int, length: Int, pattern: [UInt8]) -> Bool {
    var patternIndex = 0
    var subjectIndex = 0
    var star = -1
    var mark = 0

    while subjectIndex < length {
        if patternIndex < pattern.count, pattern[patternIndex] == 0x3F {
            patternIndex += 1
            subjectIndex += 1
            while subjectIndex < length, unsafe buffer[offset + subjectIndex] & 0xC0 == 0x80 {
                subjectIndex += 1
            }
        } else if patternIndex < pattern.count,
                  pattern[patternIndex] == ASCII.fold(unsafe buffer[offset + subjectIndex]) {
            patternIndex += 1
            subjectIndex += 1
        } else if patternIndex < pattern.count, pattern[patternIndex] == 0x2A {
            star = patternIndex
            patternIndex += 1
            mark = subjectIndex
        } else if star >= 0 {
            patternIndex = star + 1
            mark += 1
            subjectIndex = mark
        } else {
            return false
        }
    }
    while patternIndex < pattern.count, pattern[patternIndex] == 0x2A {
        patternIndex += 1
    }
    return patternIndex == pattern.count
}

private func endsWith(_ buffer: UnsafeRawBufferPointer, at offset: Int, length: Int, folded: [UInt8]) -> Bool {
    guard length >= folded.count else { return false }

    let start = offset + length - folded.count
    for index in 0 ..< folded.count where ASCII.fold(unsafe buffer[start + index]) != folded[index] {
        return false
    }
    return true
}

extension Range where Element == Int {
    fileprivate func containsRange(_ offset: Int, _ length: Int) -> Bool {
        offset >= lowerBound && offset <= upperBound && offset + length <= upperBound
    }
}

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

extension EntryIndex {
    public actor Database: Store {
        private static let schema =
            """
            PRAGMA journal_mode = WAL;
            PRAGMA foreign_keys = ON;
            CREATE TABLE IF NOT EXISTS names (
                id INTEGER PRIMARY KEY,
                text TEXT NOT NULL UNIQUE,
                types INTEGER NOT NULL DEFAULT 0
            );
            CREATE TABLE IF NOT EXISTS entries (
                archive TEXT NOT NULL,
                path TEXT NOT NULL,
                name_id INTEGER NOT NULL REFERENCES names (id),
                is_directory INTEGER NOT NULL,
                size INTEGER,
                modified INTEGER,
                PRIMARY KEY (archive, path)
            );
            CREATE INDEX IF NOT EXISTS entries_name ON entries (name_id);
            """

        private static let searchSchema =
            """
            CREATE VIRTUAL TABLE IF NOT EXISTS entry_search USING fts5(path, name, tokenize='trigram');
            """

        private static let schemaVersion: Int32 = 1

        private let path: String
        private var classifier: EntryType.Classifier
        private var database: SQLiteDatabase?
        private var indexed = false

        public init(url: URL, classifier: EntryType.Classifier = .system) {
            path = url.fileSystemPath
            self.classifier = classifier
            guard let database = SQLiteDatabase(path: path) else { return }

            self.database = database
            indexed = Self.prepareStore(database)
            if indexed { Self.synchronizeSearchIndex(database) }
        }

        public func reclassify(_ classifier: EntryType.Classifier) {
            self.classifier = classifier
            guard let database = openConnection() else { return }

            Self.rewriteNameTypes(database, classifier: classifier)
        }

        @discardableResult
        private static func prepareStore(_ database: SQLiteDatabase) -> Bool {
            discardForeignSchema(database)
            database.exec(schema)
            return database.exec(searchSchema)
        }

        private static func discardForeignSchema(_ database: SQLiteDatabase) {
            guard storedSchemaVersion(database) != schemaVersion else { return }

            database.exec("DROP TABLE IF EXISTS entry_search")
            database.exec("DROP TABLE IF EXISTS entries")
            database.exec("DROP TABLE IF EXISTS names")
            database.exec("PRAGMA user_version = \(schemaVersion)")
        }

        private static func storedSchemaVersion(_ database: SQLiteDatabase) -> Int32? {
            guard let statement = database.prepare("PRAGMA user_version"),
                  statement.step() == SQLITE_ROW
            else { return nil }

            return statement.int(0)
        }

        private static func synchronizeSearchIndex(_ database: SQLiteDatabase) {
            guard let statement = database.prepare("""
            SELECT EXISTS (SELECT 1 FROM entries), EXISTS (SELECT 1 FROM entry_search)
            """)
            else { return }

            var synced = false
            if statement.step() == SQLITE_ROW {
                let hasRows = statement.int(0) != 0
                let hasIndex = statement.int(1) != 0
                synced = !hasRows || hasIndex
            }
            guard !synced else { return }

            database.exec("DELETE FROM entry_search")
            database.exec("""
            INSERT INTO entry_search (rowid, path, name)
            SELECT entries.rowid, entries.path, names.text
            FROM entries JOIN names ON names.id = entries.name_id
            """)
        }

        private static func rewriteNameTypes(
            _ database: SQLiteDatabase,
            classifier: EntryType.Classifier,
        ) {
            guard let read = database.prepare("SELECT id, text FROM names") else { return }

            var names: [(id: Int64, text: String)] = []
            while read.step() == SQLITE_ROW {
                guard let text = read.text(1) else { continue }

                names.append((read.int64(0), text))
            }
            guard !names.isEmpty, let write = database.prepare("UPDATE names SET types = ? WHERE id = ?") else { return }

            database.exec("BEGIN IMMEDIATE")
            for name in names {
                write.bind(int64: Int64(classifier.categories(of: name.text).rawValue), at: 1)
                write.bind(int64: name.id, at: 2)
                write.step()
                write.reset()
            }
            database.exec("COMMIT")
        }

        private func openConnection() -> SQLiteDatabase? {
            if let database { return database }
            guard let database = SQLiteDatabase(path: path) else { return nil }

            self.database = database
            database.exec("PRAGMA journal_mode = WAL")
            database.exec("PRAGMA foreign_keys = ON")
            return database
        }

        private static func intern(
            _ name: String,
            types: UInt16,
            insert: SQLiteStatement,
            select: SQLiteStatement,
        ) -> Int64? {
            insert.bind(text: name, at: 1)
            insert.bind(int64: Int64(types), at: 2)
            insert.step()
            insert.reset()
            select.bind(text: name, at: 1)
            defer { select.reset() }
            guard select.step() == SQLITE_ROW else { return nil }

            return select.int64(0)
        }

        @discardableResult
        public func replaceArchive(_ archive: URL, records: [Record]) -> Bool {
            guard let database = openConnection() else { return false }

            database.exec("BEGIN IMMEDIATE")
            guard replaceArchive(archive, records: records, in: database) else {
                database.exec("ROLLBACK")
                return false
            }

            return database.exec("COMMIT")
        }

        @discardableResult
        private func replaceArchive(
            _ archive: URL,
            records: [Record],
            in database: SQLiteDatabase,
        ) -> Bool {
            if indexed, let zone = database.prepare(
                "DELETE FROM entry_search WHERE rowid IN (SELECT rowid FROM entries WHERE archive = ?)",
            ) {
                zone.bind(text: archive.fileSystemPath, at: 1)
                zone.step()
            }
            let indexedRow: SQLiteStatement? = indexed
                ? database.prepare("INSERT INTO entry_search (rowid, path, name) VALUES (?, ?, ?)")
                : nil
            if indexed, indexedRow == nil { return false }
            guard let deletion = database.prepare("DELETE FROM entries WHERE archive = ?"),
                  let insertion = database.prepare(
                      """
                      INSERT INTO names (text, types) VALUES (?, ?)
                      ON CONFLICT (text) DO UPDATE SET types = excluded.types
                      WHERE types IS NOT excluded.types
                      """,
                  ),
                  let lookup = database.prepare("SELECT id FROM names WHERE text = ?"),
                  let row = database.prepare(
                      """
                      INSERT OR REPLACE INTO entries (archive, path, name_id, is_directory, size, modified)
                      VALUES (?, ?, ?, ?, ?, ?)
                      """,
                  )
            else { return false }

            deletion.bind(text: archive.fileSystemPath, at: 1)
            deletion.step()

            var pool: [String: Int64] = [:]
            for record in records {
                let identifier: Int64? = if let cached = pool[record.name] {
                    cached
                } else {
                    Self.intern(
                        record.name,
                        types: classifier.categories(of: record.name).rawValue,
                        insert: insertion,
                        select: lookup,
                    )
                }
                guard let identifier else { continue }

                pool[record.name] = identifier
                row.bind(text: archive.fileSystemPath, at: 1)
                row.bind(text: record.path, at: 2)
                row.bind(int64: identifier, at: 3)
                row.bind(int64: record.isDirectory ? 1 : 0, at: 4)
                if let size = record.size {
                    row.bind(int64: Int64(clamping: size), at: 5)
                } else {
                    row.bindNull(at: 5)
                }
                if let modified = record.modified {
                    row.bind(int64: Int64(clamping: modified), at: 6)
                } else {
                    row.bindNull(at: 6)
                }
                row.step()
                if let indexedRow {
                    indexedRow.bind(int64: database.lastInsertRowID(), at: 1)
                    indexedRow.bind(text: record.path, at: 2)
                    indexedRow.bind(text: record.name, at: 3)
                    indexedRow.step()
                    indexedRow.reset()
                }
                row.reset()
            }

            database.exec("DELETE FROM names WHERE id NOT IN (SELECT name_id FROM entries)")
            return true
        }

        private static func clear(_ database: SQLiteDatabase) {
            database.exec("DELETE FROM entries")
            database.exec("DELETE FROM names")
            database.exec("DELETE FROM entry_search")
        }

        @discardableResult
        public func replaceAll(_ groups: [(archive: URL, records: [Record])]) -> Bool {
            guard let database = openConnection() else { return false }

            database.exec("BEGIN IMMEDIATE")
            Self.clear(database)
            for group in groups where !replaceArchive(group.archive, records: group.records, in: database) {
                database.exec("ROLLBACK")
                return false
            }
            return database.exec("COMMIT")
        }

        func pooledNameCount() -> Int {
            guard let database = openConnection(), let statement = database.prepare("SELECT COUNT(*) FROM names"), statement.step() == SQLITE_ROW else { return 0 }

            return Int(statement.int(0))
        }

        public func archiveCount() -> Int {
            guard let database = openConnection(), let statement = database.prepare("SELECT COUNT(DISTINCT archive) FROM entries"), statement.step() == SQLITE_ROW else { return 0 }

            return Int(statement.int(0))
        }

        public func dump() -> [(archive: URL, records: [Record])] {
            guard let database = openConnection(), let statement = database.prepare(
                """
                SELECT entries.archive, entries.path, names.text, entries.is_directory, entries.size, entries.modified
                FROM entries JOIN names ON names.id = entries.name_id
                ORDER BY entries.archive, entries.path
                """,
            ) else { return [] }

            var groups: [(archive: URL, records: [Record])] = []
            while statement.step() == SQLITE_ROW {
                guard
                    let archive = statement.text(0).map(URL.init(fileURLWithPath:)),
                    let path = statement.text(1),
                    let name = statement.text(2)
                else { continue }

                let size = statement.isNull(4) ? nil : UInt64(clamping: statement.int64(4))
                let modified = statement.isNull(5) ? nil : UInt64(clamping: statement.int64(5))
                let record = Record(
                    path: path,
                    name: name,
                    isDirectory: statement.int(3) != 0,
                    size: size,
                    modified: modified,
                )
                if groups.last?.archive == archive {
                    groups[groups.count - 1].records.append(record)
                } else {
                    groups.append((archive, [record]))
                }
            }
            return groups
        }

        public func search(_ query: String, limit: Int = 100, archives: [String]? = nil) async -> SearchOutcome {
            guard let database = openConnection() else { return .hits([]) }

            let request = EntryIndex.SearchRequest(query: query, limit: limit, archives: archives)
            switch await request.admit(indexed: Self.distinctArchives(database)) {
            case let .hits(hits):
                return .hits(hits)

            case .invalidQuery:
                return .invalidQuery

            case let .run(plan, _, filter):
                database.watchCancellation(every: 512)
                defer { database.stopWatchingCancellation() }

                let predicate = Self.predicate(for: plan, archives: filter)
                if indexed, let phrase = plan.phrase {
                    let cap = limit > Int.max / 4 ? Int.max : max(limit * 4, 64)
                    let candidates = Self.candidateCount(database, phrase: phrase, cap: cap)
                    if candidates == 0 { return .hits([]) }

                    if candidates < cap {
                        return .hits(Self.matches(database, predicate: predicate, phrase: phrase, limit: limit))
                    }
                }
                return .hits(Self.matches(database, predicate: predicate, phrase: nil, limit: limit))
            }
        }

        private static func distinctArchives(_ database: SQLiteDatabase) -> Set<String> {
            guard let statement = database.prepare("SELECT DISTINCT archive FROM entries") else { return [] }

            var paths: Set<String> = []
            while statement.step() == SQLITE_ROW {
                guard let path = statement.text(0) else { continue }

                paths.insert(path)
            }
            return paths
        }

        private static func matches(
            _ database: SQLiteDatabase,
            predicate: (sql: String, values: [Bind]),
            phrase: String?,
            limit: Int,
        ) -> [Hit] {
            let narrowing = phrase == nil
                ? ""
                : " AND entries.rowid IN (SELECT rowid FROM entry_search WHERE entry_search MATCH ?)"
            guard let statement = database.prepare(
                """
                SELECT entries.archive, entries.path, entries.is_directory FROM entries
                WHERE \(predicate.sql)\(narrowing)
                ORDER BY entries.archive, entries.path
                LIMIT ?
                """,
            ) else { return [] }

            for (offset, value) in predicate.values.enumerated() {
                statement.bind(value, at: Int32(offset + 1))
            }
            if let phrase {
                statement.bind(text: "\"\(phrase)\"", at: Int32(predicate.values.count + 1))
            }
            statement.bind(int64: Int64(clamping: limit), at: Int32(predicate.values.count + (phrase == nil ? 1 : 2)))

            var hits: [Hit] = []
            while statement.step() == SQLITE_ROW {
                guard
                    let archive = statement.text(0).map(URL.init(fileURLWithPath:)),
                    let path = statement.text(1)
                else { continue }

                hits.append(Hit(
                    archive: archive,
                    entryPath: path,
                    isDirectory: statement.int(2) != 0,
                ))
            }
            return Task.isCancelled ? [] : hits
        }

        private static func candidateCount(_ database: SQLiteDatabase, phrase: String, cap: Int) -> Int {
            guard let statement = database.prepare(
                "SELECT COUNT(*) FROM (SELECT rowid FROM entry_search WHERE entry_search MATCH ? LIMIT \(cap))",
            ) else { return cap }

            statement.bind(text: "\"\(phrase)\"", at: 1)
            guard statement.step() == SQLITE_ROW else { return cap }

            return Int(statement.int(0))
        }

        private static func like(_ term: String, anchoredAtEnd: Bool = false) -> String {
            let escaped = term
                .replacing("\\", with: "\\\\")
                .replacing("%", with: "\\%")
                .replacing("_", with: "\\_")
            return anchoredAtEnd ? "%\(escaped)" : "%\(escaped)%"
        }

        static func predicate(
            for query: EntryQuery.Plan,
            archives: [String]?,
        ) -> (sql: String, values: [Bind]) {
            var compiled = compile(query.node)
            if let archives {
                let placeholders = [String](repeating: "?", count: archives.count).joined(separator: ", ")
                compiled.sql = "(\(compiled.sql)) AND archive IN (\(placeholders))"
                compiled.values.append(contentsOf: archives.map(Bind.text))
            }
            return (compiled.sql, compiled.values)
        }

        private static func compile(_ node: EntryQuery.Plan.Node) -> (sql: String, values: [Bind]) {
            switch node {
            case let .term(text):
                return textPredicate(like(text.source))

            case let .pattern(text):
                return textPredicate(glob(text.source))

            case let .ext(names):
                let disjunction = [String](repeating: "path LIKE ? ESCAPE '\\'", count: names.count)
                    .joined(separator: " OR ")
                return ("(\(disjunction))", names.map { .text(like($0.source, anchoredAtEnd: true)) })

            case let .category(types):
                return (
                    "(is_directory = 0 AND name_id IN (SELECT id FROM names WHERE (types & ?) != 0))",
                    [.integer(UInt64(types.rawValue))],
                )

            case .file:
                return ("is_directory = 0", [])

            case .folder:
                return ("is_directory = 1", [])

            case let .size(range):
                return numeric(range, column: "size")

            case let .modified(range):
                return numeric(range, column: "modified")

            case let .and(nodes):
                let parts = nodes.map(compile)
                return ("(" + parts.map(\.sql).joined(separator: " AND ") + ")", parts.flatMap(\.values))

            case let .or(nodes):
                let parts = nodes.map(compile)
                return ("(" + parts.map(\.sql).joined(separator: " OR ") + ")", parts.flatMap(\.values))

            case let .not(node):
                let part = compile(node)
                return ("NOT (\(part.sql))", part.values)
            }
        }

        private static func textPredicate(_ pattern: String) -> (sql: String, values: [Bind]) {
            (
                "(name_id IN (SELECT id FROM names WHERE text LIKE ? ESCAPE '\\') OR path LIKE ? ESCAPE '\\')",
                [.text(pattern), .text(pattern)],
            )
        }

        private static func numeric(_ range: EntryRange, column: String) -> (sql: String, values: [Bind]) {
            var clauses = ["\(column) IS NOT NULL"]
            var values: [Bind] = []
            if let lower = range.lower {
                clauses.append("\(column) \(range.lowerExclusive ? ">" : ">=") ?")
                values.append(.integer(lower))
            }
            if let upper = range.upper {
                clauses.append("\(column) \(range.upperExclusive ? "<" : "<=") ?")
                values.append(.integer(upper))
            }
            return ("(" + clauses.joined(separator: " AND ") + ")", values)
        }

        private static func glob(_ text: String) -> String {
            var escaped = ""
            for character in text {
                switch character {
                case "_", "\\", "%":
                    escaped.append("\\")
                    escaped.append(character)

                case "*":
                    escaped.append("%")

                case "?":
                    escaped.append("_")

                default:
                    escaped.append(character)
                }
            }
            return "%\(escaped)%"
        }
    }
}
