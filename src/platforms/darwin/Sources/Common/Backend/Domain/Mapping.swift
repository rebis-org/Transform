public import Foundation
import Macros

extension EntryIndex {
    public actor Mapped: Store {
        private let url: URL
        private var image: EntryIndexImage?
        private var classifier: EntryType.Classifier

        public init(url: URL, classifier: EntryType.Classifier = .system) {
            self.url = url
            self.classifier = classifier
        }

        public func reclassify(_ classifier: EntryType.Classifier) {
            self.classifier = classifier
            let groups = groups()
            guard !groups.isEmpty else { return }

            write(groups)
        }

        @discardableResult
        public func replaceArchive(_ archive: URL, records: [Record]) -> Bool {
            var groups = groups().filter { $0.archive != archive }
            groups.append((archive, records))
            return write(groups)
        }

        @discardableResult
        public func replaceAll(_ groups: [(archive: URL, records: [Record])]) -> Bool {
            guard !groups.isEmpty else {
                image = nil
                try? FileManager.default.removeItem(at: url)
                return !FileManager.default.fileExists(atPath: url.fileSystemPath)
            }

            return write(groups)
        }

        public func archiveCount() -> Int {
            loaded()?.archiveCount ?? 0
        }

        public func dump() -> [(archive: URL, records: [Record])] {
            groups()
        }

        public func search(_ query: String, limit: Int = 100, archives: [String]? = nil) async -> SearchOutcome {
            let image = loaded()
            let request = EntryIndex.SearchRequest(query: query, limit: limit, archives: archives)
            switch await request.admit(indexed: image?.archivePaths ?? []) {
            case let .hits(hits):
                return .hits(hits)

            case .invalidQuery:
                return .invalidQuery

            case let .run(plan, allowed, _):
                guard let image else { return .hits([]) }

                let matches = image.hits(for: plan, limit: limit, allowed: allowed)
                guard !Task.isCancelled else { return .hits([]) }

                return .hits(matches.map { hit in
                    Hit(
                        archive: hit.archive,
                        entryPath: hit.path,
                        isDirectory: hit.isDirectory,
                    )
                })
            }
        }

        private func groups() -> [(archive: URL, records: [Record])] {
            loaded()?.groups() ?? []
        }

        private func loaded() -> EntryIndexImage? {
            if let image { return image }
            guard let data = try? Data(contentsOf: url, options: .alwaysMapped),
                  let image = EntryIndex.Snapshot.image(data)
            else { return nil }

            self.image = image
            return image
        }

        @discardableResult
        private func write(_ groups: [(archive: URL, records: [Record])]) -> Bool {
            guard let data = EntryIndex.Snapshot.encode(groups, classifier: classifier) else {
                Logs.emit(
                    "index.snapshot.write.failed",
                    category: .app,
                    level: .notice,
                    message: "Entry index snapshot outgrew its offset width",
                )
                return false
            }

            do {
                try data.write(to: url, options: .atomic)
                image = nil
                return true
            } catch {
                Logs.emit(
                    "index.snapshot.write.failed",
                    category: .app,
                    level: .notice,
                    message: "Entry index snapshot could not be written",
                    error: error,
                )
                return false
            }
        }
    }
}

@MemberwiseInit
public struct Tagged<Tag, RawValue>: RawRepresentable {
    public var rawValue: RawValue

    public init(_ rawValue: RawValue) {
        self.rawValue = rawValue
    }
}

extension Tagged: Equatable where RawValue: Equatable {}
extension Tagged: Hashable where RawValue: Hashable {}
extension Tagged: Sendable where Tag: Sendable, RawValue: Sendable {}
extension Tagged: Codable where RawValue: Codable {}

public enum TaskTag: Sendable {}
public typealias TaskID = Tagged<TaskTag, UUID>

public enum ArchiveEntryTag: Sendable {}
public typealias ArchiveEntryID = Tagged<ArchiveEntryTag, String>

extension UInt64 {
    public func addingClamped(_ other: UInt64) -> UInt64 {
        let (sum, overflow) = addingReportingOverflow(other)
        return overflow ? .max : sum
    }
}

extension UInt64? {
    public func addingClamped(_ other: UInt64?) -> UInt64? {
        guard let self, let rhs = other else { return nil }

        return self.addingClamped(rhs)
    }
}
