import Backend
import Foundation
import Substrate

extension TaskCenter {
    func persistUnfinished() {
        let persistable = tasks.filter(\.isActive)
        let terminalIDs = tasks.filter(\.isTerminal).map(\.id)
        let dtos = persistable.compactMap { snapshot -> TaskRecord? in
            guard let operation = snapshot.operation else { return nil }

            return TaskRecord(
                id: snapshot.id,
                title: snapshot.title,
                operation: operation.strippingPassword(),
                bytesProcessed: snapshot.bytesProcessed,
                totalBytes: snapshot.totalBytes,
                detail: snapshot.detail,
                startedAt: snapshot.startedAt,
            )
        }
        let passwords = persistable.compactMap { snapshot in
            snapshot.operation?.password.map { (snapshot.id, $0) }
        }
        let bookmarkedURLs = persistable.compactMap(\.operation).flatMap(\.bookmarkedURLs)

        for url in bookmarkedURLs {
            Bookmarks.shared.store(url)
        }
        for (id, password) in passwords {
            snapshots.storePassword(password, id)
        }
        for id in terminalIDs {
            snapshots.deletePassword(id)
        }
        snapshots.save(dtos)
        discardGates(terminalIDs)
    }

    func evict() {
        trim(tasks.filter(\.isTerminal), to: limits.terminalLimit())
        trim(tasks.filter { $0.phase == .pending }, to: limits.pendingLimit())
    }

    private func trim(_ rows: [TaskProgressSnapshot], to limit: Int) {
        let removed = Array(rows.prefix(max(0, rows.count - limit)))
        removeRows(removed.map(\.id))
        discardGates(removed.filter(\.isTerminal).map(\.id))
    }
}
