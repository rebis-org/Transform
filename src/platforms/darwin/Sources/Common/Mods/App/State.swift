import ModsABI

struct ModsState: Sendable, Equatable {
    var rows: [ModsSnapshot] = []
    var failures: [ModsDiscoveryFailure] = []
    var records = ModsRecords()
    var failureCounts: [String: Int] = [:]
    var sessionDisabled: Set<String> = []
    var revision = 0

    var mods: [ModsSnapshot] { rows }
    var order: [String] { rows.map(\.id) }

    func row(_ id: String) -> ModsSnapshot? {
        rows.first { $0.id == id }
    }

    mutating func reset(failures: [ModsDiscoveryFailure]) {
        rows.removeAll()
        records = ModsRecords()
        failureCounts.removeAll()
        sessionDisabled.removeAll()
        self.failures = failures
    }

    mutating func install(
        _ discovered: [ModsPackage],
        keeping: Set<String>,
        storedOrder: [String],
        records: ModsRecords,
        failures: [ModsDiscoveryFailure],
    ) {
        self.records = records
        self.failures = failures

        let byID = Dictionary(discovered.map { ($0.manifest.id, $0) }) { first, _ in first }
        let ids = Set(byID.keys)
        var order: [String] = []
        var seen = Set<String>()
        for id in storedOrder where ids.contains(id) && seen.insert(id).inserted {
            order.append(id)
        }
        for package in discovered where seen.insert(package.manifest.id).inserted {
            order.append(package.manifest.id)
        }

        let previous = Dictionary(rows.map { ($0.id, $0) }) { first, _ in first }
        rows = order.compactMap { id in
            if keeping.contains(id), let row = previous[id] {
                return row
            }
            guard let package = byID[id] else { return nil }

            return ModsSnapshot(
                id: id,
                name: package.manifest.name,
                version: package.manifest.version,
                frontend: package.manifest.frontend,
                state: .disabled,
                message: nil,
            )
        }

        failureCounts = failureCounts.filter { ids.contains($0.key) }
        sessionDisabled.formIntersection(ids)
    }

    mutating func update(_ id: String, state: ModsSnapshot.State, message: String?) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }

        rows[index].state = state
        rows[index].message = message
    }

    mutating func move(_ id: String, by offset: Int) -> Bool {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return false }

        let target = index + offset
        guard rows.indices.contains(target) else { return false }

        rows.swapAt(index, target)
        return true
    }

    mutating func countFailure(_ id: String, limit: Int) -> Int? {
        let count = (failureCounts[id] ?? 0) + 1
        failureCounts[id] = count
        guard count >= limit else { return nil }

        sessionDisabled.insert(id)
        return count
    }

    mutating func forget(_ id: String) {
        failureCounts[id] = nil
        sessionDisabled.remove(id)
    }

    mutating func reenable(_ id: String) {
        guard sessionDisabled.remove(id) != nil else { return }

        failureCounts[id] = 0
    }

    func isSessionDisabled(_ id: String) -> Bool {
        sessionDisabled.contains(id)
    }

    mutating func setRecordEnabled(_ enabled: Bool, for id: String) -> Bool {
        guard let index = records.entries.firstIndex(where: { $0.id == id }),
              records.entries[index].enabled != enabled else {
            return false
        }

        records.entries[index].enabled = enabled
        return true
    }
}
