public import Foundation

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

        @discardableResult
        public func removeAll() -> Bool {
            replaceAll([])
        }

        public func archiveCount() -> Int {
            loaded()?.archiveCount ?? 0
        }

        public func dump() -> [(archive: URL, records: [Record])] {
            groups()
        }

        public func search(_ query: String, limit: Int = 100, archives: [String]? = nil) async -> SearchOutcome {
            guard limit > 0,
                  !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { return .hits([]) }

            if let archives, archives.isEmpty { return .hits([]) }
            guard let plan = EntryQuery.plan(query) else { return .invalidQuery }
            guard let image = loaded() else { return .hits([]) }

            let all = Set(groups().map(\.archive.fileSystemPath))
            let live = await EntryIndex.liveArchivePaths(all)
            let scope = archives.map(Set.init)
            let allowed = scope.map { $0.intersection(live) } ?? live
            guard !allowed.isEmpty else { return .hits([]) }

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
