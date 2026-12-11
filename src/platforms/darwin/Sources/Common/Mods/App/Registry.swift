public import Backend
public import Foundation
public import ModsABI
public import Shared
import Macros
import ModsSDK
import Observation
import Substrate

@MemberwiseInit
public struct ModsSnapshot: Sendable, Equatable, Identifiable {
    public enum State: String, Sendable {
        case active = "active"
        case failed = "failed"
        case disabled = "disabled"
    }

    public var id: String
    public var name: String
    public var version: String
    public var frontend: ModsFrontend
    public var state: State
    public var message: String?
}

@MemberwiseInit
public struct ModsPane: Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var tree: ModsViewIR.Node?
    public var message: String?
}

private struct ModsState: Sendable, Equatable {
    var rows: [ModsSnapshot] = []
    var failures: [ModsDiscoveryFailure] = []
    var records = ModsRecords()
    var failureCounts: [String: Int] = [:]
    var sessionDisabled: Set<String> = []
    var revision = 0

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

@MainActor
@Observable
public final class ModsRegistry {
    private struct Live: Sendable {
        var rules: [Exclusions.Rule] = []
        var revision = 0
    }

    private struct ListingCacheKey: Equatable {
        let modsRevision: Int
        let listingRevision: Int
    }

    private var state = ModsState()
    private var guests: [String: ModsGuest] = [:]
    private let helperURL: URL?
    private let transportFactory: @MainActor (URL) -> any ModsTransport
    private let order: ModsOrder
    private var recordStore: ModsRecordStore?
    private let limits: @MainActor () -> [String: Int]
    private var listingCache: (key: ListingCacheKey, result: ModsClient.ListingResult)?
    private let gate = AsyncMutex()
    private let listingGate = AsyncMutex()
    private let live = Locked(Live())

    public var mods: [ModsSnapshot] { state.rows }
    public var failures: [ModsDiscoveryFailure] { state.failures }
    public var revision: Int { state.revision }
    public private(set) var rules: [Exclusions.Rule] = []

    public init(
        helperURL: URL? = ModsPaths.bundledHelper(),
        transportFactory: @escaping @MainActor (URL) -> any ModsTransport = { ModsSession(executable: $0) },
        orderStore: UserDefaults = .standard,
        limits: @escaping @MainActor () -> [String: Int] = { [:] },
    ) {
        self.helperURL = helperURL
        self.transportFactory = transportFactory
        order = ModsOrder(defaults: orderStore)
        self.limits = limits
    }

    public func scan(root: URL = ModsPaths.defaultRoot) async {
        await gate.withLock { [weak self] in
            await self?.scanLocked(root: root)
        }
    }

    public func activate(_ id: String) async {
        await gate.withLock { [weak self] in
            await self?.activateLocked(id)
        }
    }

    public func deactivate(_ id: String) async {
        await gate.withLock { [weak self] in
            await self?.deactivateLocked(id)
        }
    }

    public func reenable(_ id: String) {
        state.reenable(id)
    }

    public var isReady: Bool {
        state.rows.contains { $0.state == .active }
    }

    public var client: ModsClient {
        let live = live
        return ModsClient(
            revision: { live.withLock { $0.revision } },
            rules: { live.withLock { $0.rules } },
            ready: { [weak self] in await self?.isReady ?? false },
            listing: { [weak self] request in
                await self?.listing(request) ?? .unavailable
            },
        )
    }

    public func listing(_ request: ModsClient.ListingRequest) async -> ModsClient.ListingResult {
        guard let guest = orderedGuests.first(where: { isProvider($0, .listing) }) else {
            return .unavailable
        }

        return await listingGate.withLock { [weak self] in
            guard let self else { return .unavailable }

            return await projection(request, guest)
        }
    }

    public func panes() async -> [ModsPane] {
        var panes: [ModsPane] = []
        for guest in orderedGuests where isUIProvider(guest) {
            let id = guest.package.manifest.id
            let name = state.row(id)?.name ?? guest.package.manifest.name
            let context = ModsJSON.object(["locale": .string(Locale.current.identifier)])
            let tree = await decodeTree(guest.call(.uiRender, payload: context), guest)

            panes.append(ModsPane(
                id: id,
                name: name,
                tree: tree,
                message: tree == nil ? "The mod pane did not answer with a valid tree." : nil,
            ))
        }
        return panes
    }

    public func uiEvent(_ id: String, action: String, isOn: Bool) async -> ModsViewIR.Node? {
        guard let guest = guests[id], isUIProvider(guest),
              let node = await decodeTree(
                  guest.call(
                      .uiEvent,
                      payload: .object(["action": .string(action), "isOn": .bool(isOn)]),
                  ),
                  guest,
              ) else {
            return nil
        }

        publish()
        return node
    }

    private func decodeTree(_ response: ModsResponse?, _ guest: ModsGuest) -> ModsViewIR.Node? {
        guard let response, response.status == .ok, let nodes = response.value?["nodes"] else { return nil }

        return ModsViewIR.decode(
            nodes,
            nodeBudget: guest.effectiveLimits[.uiNodes],
            labelBytes: guest.effectiveLimits[.labelBytes],
        )
    }

    public func move(id: String, by offset: Int) {
        guard state.move(id, by: offset) else { return }

        order.save(state.order)
        publish()
    }

    private func scanLocked(root: URL) async {
        let scanned = await OwnedTask.value(priority: .utility) { () -> Result<ModsScanResult, ModsPackageError> in
            do {
                return try .success(ModsDiscovery(root: root).scan())
            } catch let error as ModsPackageError {
                return .failure(error)
            } catch {
                return .failure(ModsPackageError(message: String(describing: error)))
            }
        }

        switch scanned {
        case let .failure(error):
            for guest in guests.values {
                await guest.deactivate()
            }
            guests.removeAll()
            recordStore = nil
            state.reset(failures: [ModsDiscoveryFailure(directory: root, message: error.message)])
            publish()
            Log.shared.emit(
                "mods.scan.failed",
                category: .mods,
                level: .error,
                message: error.message,
            )

        case let .success(result):
            let discovered = result.mods
            let store = ModsRecordStore(root: root)
            let reconciliation = store.load().reconciled(with: discovered, now: Date())
            recordStore = store
            if reconciliation.didChange {
                store.save(reconciliation.records)
            }
            logRecords(reconciliation)

            var nextGuests: [String: ModsGuest] = [:]
            var keeping = Set<String>()
            for package in discovered {
                let id = package.manifest.id
                if let guest = guests[id], guest.package == package {
                    nextGuests[id] = guest
                    keeping.insert(id)
                } else {
                    if let old = guests[id] {
                        await old.deactivate()
                    }

                    state.forget(id)
                    nextGuests[id] = makeGuest(package)
                }
            }
            for (id, guest) in guests where nextGuests[id] == nil {
                await guest.deactivate()
            }
            guests = nextGuests

            state.install(
                discovered,
                keeping: keeping,
                storedOrder: order.ids,
                records: reconciliation.records,
                failures: result.failures,
            )
            publish()

            for package in discovered where reconciliation.records.isEnabled(package) {
                guard state.row(package.manifest.id)?.state == .disabled else { continue }

                await activateLocked(package.manifest.id)
            }
        }
    }

    private func activateLocked(_ id: String) async {
        guard let guest = guests[id] else { return }

        if state.isSessionDisabled(id) {
            state.update(id, state: .disabled, message: "The mod is disabled for this session after repeated failures.")
            publish()
            return
        }

        if let refusal = refusal(for: guest) {
            state.update(id, state: .disabled, message: refusal)
            publish()
            return
        }

        let started = ContinuousClock.now
        let outcome = await guest.activate()
        let elapsed = ContinuousClock.now - started

        Log.shared.emit(
            "mods.activation.completed",
            category: .mods,
            level: outcome.state == .failed ? .error : .notice,
            fields: [
                "id": .text(id),
                "state": .text(outcome.state.rawValue),
                "milliseconds": .integer(
                    Int64(elapsed.components.seconds) * 1_000
                        + Int64(elapsed.components.attoseconds / 1_000_000_000_000_000),
                ),
            ],
        )
        if let message = outcome.message {
            Log.shared.emit(
                "mods.activation.failed",
                category: .mods,
                level: .error,
                message: message,
                fields: ["id": .text(id)],
            )
        }
        state.update(id, state: outcome.state, message: outcome.message)
        if outcome.state == .active {
            setRecordEnabled(true, for: id)
        }
        if outcome.state == .failed,
           let count = state.countFailure(id, limit: guest.sessionLimits[.failuresBeforeDisable]) {
            await guest.deactivate()
            state.update(id, state: .disabled, message: "The mod is disabled after \(count) failures.")
        }

        publish()
    }

    private func deactivateLocked(_ id: String) async {
        guard let guest = guests[id] else { return }

        await guest.deactivate()
        state.update(id, state: .disabled, message: nil)
        setRecordEnabled(false, for: id)
        publish()
    }

    private func projection(_ request: ModsClient.ListingRequest, _ guest: ModsGuest) async -> ModsClient.ListingResult {
        let key = ListingCacheKey(modsRevision: state.revision, listingRevision: request.listingRevision)
        if let listingCache, listingCache.key == key {
            return listingCache.result
        }

        let capped = Array(request.entries.prefix(guest.effectiveLimits[.listingEntries]))
        defer { guest.clearArchive() }
        guest.setArchive(request.archive, entries: capped)

        let format = request.format
        let pathComponents = request.pathComponents
        let payload = await OwnedTask.value(priority: .utility) { () -> ModsJSON in
            let entries = capped.enumerated().map { index, listed in
                ModsCodec.encode(ModsListing.entry(listed, ordinal: index)) ?? .null
            }
            return ModsJSON.object([
                "format": .string(format),
                "pathComponents": .array(pathComponents.map(ModsJSON.string)),
                "entries": .array(entries),
            ])
        }

        let response = await guest.call(.listingProject, payload: payload)

        guard response?.status == .ok, let array = response?.value?["decisions"]?.arrayValue,
              let decisions = await OwnedTask.value(priority: .utility, {
                  ModsCodec.decode([Decision].self, from: .array(array))
              }) else {
            return .unavailable
        }

        var projected: [ArchiveEntryID: ModsClient.Decision] = [:]
        var ordinals = Set<Int>()
        let labelLimit = guest.effectiveLimits[.labelBytes]
        for decision in decisions {
            guard capped.indices.contains(decision.ordinal),
                  ordinals.insert(decision.ordinal).inserted,
                  ModsText.isDisplayable(decision.label, limit: labelLimit),
                  ModsText.isDisplayable(decision.symbol, limit: labelLimit),
                  ModsText.isDisplayable(decision.badge, limit: labelLimit),
                  ModsText.isDisplayable(decision.accent, limit: labelLimit) else {
                return .unavailable
            }

            projected[ArchiveEntryID(capped[decision.ordinal].name)] = ModsClient.Decision(
                hidden: decision.hidden,
                label: decision.label,
                symbol: decision.symbol,
                rank: decision.rank,
                badge: decision.badge,
                accent: decision.accent,
            )
        }
        let result = ModsClient.ListingResult.projected(projected)
        listingCache = (key, result)
        return result
    }

    private func refusal(for guest: ModsGuest) -> String? {
        let caps = guest.sessionLimits
        let active = state.rows.filter {
            $0.state == .active && $0.id != guest.package.manifest.id
        }.count
        if active >= caps[.activeMods] {
            return "The active-mods limit (\(caps[.activeMods])) is reached."
        }

        let listing = ModsABI.capability(.listing).name
        guard guest.package.manifest.capabilities.contains(where: { $0.capability == listing }) else {
            return nil
        }

        let other = state.rows.contains { row in
            guard row.id != guest.package.manifest.id, row.state == .active,
                  let other = guests[row.id] else { return false }

            return other.package.manifest.capabilities.contains { $0.capability == listing }
        }
        return other ? "Another mod already projects the listing." : nil
    }

    private func isProvider(_ guest: ModsGuest, _ capability: ModsCapabilityID) -> Bool {
        let id = guest.package.manifest.id
        guard state.row(id)?.state == .active else { return false }

        let name = ModsABI.capability(capability).name
        return guest.package.manifest.capabilities.contains { $0.capability == name }
    }

    private func isUIProvider(_ guest: ModsGuest) -> Bool {
        isProvider(guest, .ui)
    }

    private var orderedGuests: [ModsGuest] {
        state.order.compactMap { guests[$0] }
    }

    private func publish() {
        rules = orderedGuests.flatMap(\.rules)
        state.revision += 1
        let snapshot = Live(rules: rules, revision: state.revision)
        live.withLock { $0 = snapshot }
    }

    private func makeGuest(_ package: ModsPackage) -> ModsGuest {
        ModsGuest(
            package: package,
            helperURL: helperURL,
            transportFactory: transportFactory,
            limits: limits,
        )
    }

    private func setRecordEnabled(_ enabled: Bool, for id: String) {
        guard state.setRecordEnabled(enabled, for: id) else { return }

        recordStore?.save(state.records)
    }

    private func logRecords(_ reconciliation: ModsReconciliation) {
        guard !reconciliation.adopted.isEmpty
            || !reconciliation.changed.isEmpty
            || !reconciliation.removed.isEmpty else { return }

        Log.shared.emit(
            "mods.records.reconciled",
            category: .mods,
            level: .notice,
            fields: [
                "adopted": .integer(Int64(reconciliation.adopted.count)),
                "changed": .integer(Int64(reconciliation.changed.count)),
                "removed": .integer(Int64(reconciliation.removed.count)),
            ],
        )
    }
}
