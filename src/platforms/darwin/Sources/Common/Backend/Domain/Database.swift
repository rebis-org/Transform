public import Foundation
import SQLite3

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

        private static let migration =
            """
            PRAGMA foreign_keys = OFF;
            BEGIN IMMEDIATE;
            DROP TABLE IF EXISTS entry_search;
            CREATE TABLE IF NOT EXISTS names (
                id INTEGER PRIMARY KEY,
                text TEXT NOT NULL UNIQUE
            );
            INSERT OR IGNORE INTO names (text) SELECT DISTINCT name FROM entries;
            CREATE TABLE entries_pooled (
                archive TEXT NOT NULL,
                path TEXT NOT NULL,
                name_id INTEGER NOT NULL REFERENCES names (id),
                is_directory INTEGER NOT NULL,
                PRIMARY KEY (archive, path)
            );
            INSERT INTO entries_pooled (archive, path, name_id, is_directory)
                SELECT entries.archive, entries.path, names.id, entries.is_directory
                FROM entries JOIN names ON names.text = entries.name;
            DROP TABLE entries;
            ALTER TABLE entries_pooled RENAME TO entries;
            CREATE INDEX IF NOT EXISTS entries_name ON entries (name_id);
            COMMIT;
            """

        private let path: String
        private var classifier: EntryType.Classifier
        private var database: SQLiteDatabase?
        private var indexed = false

        public init(url: URL, classifier: EntryType.Classifier = .system) {
            path = url.fileSystemPath
            self.classifier = classifier
            guard let database = SQLiteDatabase(path: path) else { return }

            self.database = database
            indexed = Self.prepareStore(database, classifier: classifier)
            if indexed { Self.synchronizeSearchIndex(database) }
        }

        public func reclassify(_ classifier: EntryType.Classifier) {
            self.classifier = classifier
            guard let database = openConnection() else { return }

            Self.rewriteNameTypes(database, classifier: classifier, onlyUnclassified: false)
        }

        @discardableResult
        private static func prepareStore(_ database: SQLiteDatabase, classifier: EntryType.Classifier) -> Bool {
            database.exec("PRAGMA journal_mode = WAL")
            if holdsNameColumn(database), !database.exec(migration) {
                Logs.emit(
                    "index.migration.failed",
                    category: .app,
                    level: .notice,
                    message: "Stored entry index could not adopt the name pool, so it was dropped",
                )
                database.exec("ROLLBACK")
                database.exec("DROP TABLE IF EXISTS entries")
                database.exec("DROP TABLE IF EXISTS names")
                database.exec("DROP TABLE IF EXISTS entry_search")
            }
            database.exec(schema)
            addColumn("size", to: "entries", on: database)
            addColumn("modified", to: "entries", on: database)
            if addColumn("types", to: "names", on: database) {
                rewriteNameTypes(database, classifier: classifier, onlyUnclassified: true)
            }
            return database.exec(searchSchema)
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

        @discardableResult
        private static func addColumn(_ name: String, to table: String, on database: SQLiteDatabase) -> Bool {
            guard let statement = database.prepare(
                "SELECT COUNT(*) FROM pragma_table_info('\(table)') WHERE name = '\(name)'",
            ), statement.step() == SQLITE_ROW, statement.int(0) == 0 else { return false }

            return database.exec("ALTER TABLE \(table) ADD COLUMN \(name) INTEGER")
        }

        private static func rewriteNameTypes(
            _ database: SQLiteDatabase,
            classifier: EntryType.Classifier,
            onlyUnclassified: Bool,
        ) {
            let selection = onlyUnclassified
                ? "SELECT id, text FROM names WHERE types IS NULL OR types = 0"
                : "SELECT id, text FROM names"
            guard let read = database.prepare(selection) else { return }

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

        private static func holdsNameColumn(_ database: SQLiteDatabase) -> Bool {
            guard let statement = database.prepare(
                "SELECT COUNT(*) FROM pragma_table_info('entries') WHERE name = 'name'",
            ), statement.step() == SQLITE_ROW else { return false }

            return statement.int(0) > 0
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

        @discardableResult
        public func removeAll() -> Bool {
            guard let database = openConnection() else { return false }

            database.exec("BEGIN IMMEDIATE")
            database.exec("DELETE FROM entries")
            database.exec("DELETE FROM names")
            database.exec("DELETE FROM entry_search")
            return database.exec("COMMIT")
        }

        @discardableResult
        public func replaceAll(_ groups: [(archive: URL, records: [Record])]) -> Bool {
            guard let database = openConnection() else { return false }

            database.exec("BEGIN IMMEDIATE")
            database.exec("DELETE FROM entries")
            database.exec("DELETE FROM names")
            database.exec("DELETE FROM entry_search")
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
