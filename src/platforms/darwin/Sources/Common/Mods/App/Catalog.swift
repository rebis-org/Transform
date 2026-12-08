import ModsABI

struct ModsCatalog: Sendable, Equatable {
    var rows: [String: ModsSnapshot] = [:]
    var order: [String] = []
    var failures: [ModsDiscoveryFailure] = []
    var records = ModsRecords()
    var failureCounts: [String: Int] = [:]
    var sessionDisabled: Set<String> = []
    var revision = 0

    var mods: [ModsSnapshot] {
        order.compactMap { rows[$0] }
    }

    mutating func reset(failures: [ModsDiscoveryFailure]) {
        rows.removeAll()
        order.removeAll()
        records = ModsRecords()
        failureCounts.removeAll()
        sessionDisabled.removeAll()
        self.failures = failures
    }

    mutating func install(
        _ discovered: [ModsDiscoveredMod],
        keeping: Set<String>,
        storedOrder: [String],
        records: ModsRecords,
        failures: [ModsDiscoveryFailure],
    ) {
        self.records = records
        self.failures = failures

        var nextRows: [String: ModsSnapshot] = [:]
        nextRows.reserveCapacity(discovered.count)
        for mod in discovered {
            let id = mod.manifest.id
            if keeping.contains(id), let row = rows[id] {
                nextRows[id] = row
            } else {
                nextRows[id] = ModsSnapshot(
                    id: id,
                    name: mod.manifest.name,
                    version: mod.manifest.version,
                    frontend: mod.manifest.frontend,
                    state: .disabled,
                    message: nil,
                )
            }
        }
        rows = nextRows

        let ids = Set(discovered.map(\.manifest.id))
        let stored = storedOrder.filter(ids.contains)
        order = stored + discovered.map(\.manifest.id).filter { !stored.contains($0) }

        failureCounts = failureCounts.filter { ids.contains($0.key) }
        sessionDisabled.formIntersection(ids)
    }

    mutating func update(_ id: String, state: ModsSnapshot.State, message: String?) {
        guard var row = rows[id] else { return }

        row.state = state
        row.message = message
        rows[id] = row
    }

    mutating func move(_ id: String, by offset: Int) -> Bool {
        guard let index = order.firstIndex(of: id) else { return false }

        let target = index + offset
        guard order.indices.contains(target) else { return false }

        order.swapAt(index, target)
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
