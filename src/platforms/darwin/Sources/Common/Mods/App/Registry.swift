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

    private enum ListingOutcome {
        case decoded([Decision])
        case invalid
    }

    private var catalog = ModsCatalog()
    private var fibers: [String: ModsFiber] = [:]
    private let helperURL: URL?
    private let transportFactory: @MainActor (URL) -> any ModsTransport
    private let orderStore: UserDefaults

    private var recordStore: ModsRecordStore?

    private let limits: @MainActor () -> [String: Int]
    private static let orderKey = "dev.rebis.transform.mods.order"
    private var listingCache: (key: ListingCacheKey, result: ModsClient.ListingResult)?

    private let gate = AsyncMutex()

    private let listingGate = AsyncMutex()

    private let live = Locked(Live())

    public var mods: [ModsSnapshot] { catalog.mods }
    public var failures: [ModsDiscoveryFailure] { catalog.failures }
    public var revision: Int { catalog.revision }
    public private(set) var rules: [Exclusions.Rule] = []

    public init(
        helperURL: URL? = ModsPaths.bundledHelper(),
        transportFactory: @escaping @MainActor (URL) -> any ModsTransport = { ModsSession(executable: $0) },
        orderStore: UserDefaults = .standard,
        limits: @escaping @MainActor () -> [String: Int] = { [:] },
    ) {
        self.helperURL = helperURL
        self.transportFactory = transportFactory
        self.orderStore = orderStore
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
        catalog.reenable(id)
    }

    public var isReady: Bool {
        catalog.mods.contains { $0.state == .active }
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
        guard let fiber = orderedFibers.first(where: { isProvider($0, .listing) }) else {
            return .unavailable
        }

        return await listingGate.withLock { [weak self] in
            guard let self else { return .unavailable }

            return await projection(request, fiber)
        }
    }

    public func panes() async -> [ModsPane] {
        var panes: [ModsPane] = []
        for fiber in orderedFibers where isUIProvider(fiber) {
            let id = fiber.discovered.manifest.id
            let name = catalog.rows[id]?.name ?? fiber.discovered.manifest.name
            let context = ModsJSON.object(["locale": .string(Locale.current.identifier)])
            let tree: ModsViewIR.Node? = if let response = await fiber.call(.uiRender, payload: context),
                                            response.status == .ok,
                                            let nodes = response.value?["nodes"] {
                ModsViewIR.decode(
                    nodes,
                    nodeBudget: fiber.effectiveLimits[.uiNodes],
                    labelBytes: fiber.effectiveLimits[.labelBytes],
                )
            } else {
                nil
            }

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
        guard let fiber = fibers[id], isUIProvider(fiber),
              let response = await fiber.call(
                  .uiEvent,
                  payload: .object(["action": .string(action), "isOn": .bool(isOn)]),
              ),
              response.status == .ok,
              let nodes = response.value?["nodes"],
              let node = ModsViewIR.decode(
                  nodes,
                  nodeBudget: fiber.effectiveLimits[.uiNodes],
                  labelBytes: fiber.effectiveLimits[.labelBytes],
              ) else {
            return nil
        }

        publish()
        return node
    }

    public func move(id: String, by offset: Int) {
        guard catalog.move(id, by: offset) else { return }

        orderStore.set(catalog.order, forKey: Self.orderKey)
        rebuildRules()
        publish()
    }

    private func scanLocked(root: URL) async {
        let scanned = await OwnedTask.value(priority: .utility) { () -> Result<ModsScanResult, ModsDiscoveryError> in
            do {
                return try .success(ModsDiscovery(root: root).scan())
            } catch let error as ModsDiscoveryError {
                return .failure(error)
            } catch {
                return .failure(ModsDiscoveryError(String(describing: error)))
            }
        }

        switch scanned {
        case let .failure(error):
            let message = error.message
            for fiber in fibers.values {
                await fiber.deactivate()
            }
            fibers.removeAll()
            recordStore = nil
            catalog.reset(failures: [ModsDiscoveryFailure(directory: root, message: message)])
            rebuildRules()
            publish()
            Log.shared.emit(
                "mods.scan.failed",
                category: .mods,
                level: .error,
                message: message,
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

            var nextFibers: [String: ModsFiber] = [:]
            var keeping = Set<String>()
            for mod in discovered {
                let id = mod.manifest.id
                if let fiber = fibers[id], fiber.discovered == mod {
                    nextFibers[id] = fiber
                    keeping.insert(id)
                } else {
                    if let old = fibers[id] {
                        await old.deactivate()
                    }

                    catalog.forget(id)
                    nextFibers[id] = makeFiber(mod)
                }
            }
            for (id, fiber) in fibers where nextFibers[id] == nil {
                await fiber.deactivate()
            }
            fibers = nextFibers

            catalog.install(
                discovered,
                keeping: keeping,
                storedOrder: orderStore.stringArray(forKey: Self.orderKey) ?? [],
                records: reconciliation.records,
                failures: result.failures,
            )
            rebuildRules()
            publish()

            for mod in discovered where reconciliation.records.isEnabled(mod) {
                guard catalog.rows[mod.manifest.id]?.state == .disabled else { continue }

                await activateLocked(mod.manifest.id)
            }
        }
    }

    private func activateLocked(_ id: String) async {
        guard let fiber = fibers[id] else { return }

        if catalog.isSessionDisabled(id) {
            catalog.update(id, state: .disabled, message: "The mod is disabled for this session after repeated failures.")
            publish()
            return
        }

        if let refusal = refusal(for: fiber) {
            catalog.update(id, state: .disabled, message: refusal)
            publish()
            return
        }

        let started = ContinuousClock.now
        let outcome = await fiber.activate()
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
        catalog.update(id, state: outcome.state, message: outcome.message)
        if outcome.state == .active {
            setRecordEnabled(true, for: id)
        }
        if outcome.state == .failed,
           let count = catalog.countFailure(id, limit: fiber.sessionLimits[.failuresBeforeDisable]) {
            await fiber.deactivate()
            catalog.update(id, state: .disabled, message: "The mod is disabled after \(count) failures.")
        }

        rebuildRules()
        publish()
    }

    private func deactivateLocked(_ id: String) async {
        guard let fiber = fibers[id] else { return }

        await fiber.deactivate()
        catalog.update(id, state: .disabled, message: nil)
        setRecordEnabled(false, for: id)
        rebuildRules()
        publish()
    }

    private func projection(_ request: ModsClient.ListingRequest, _ fiber: ModsFiber) async -> ModsClient.ListingResult {
        let key = ListingCacheKey(modsRevision: catalog.revision, listingRevision: request.listingRevision)
        if let listingCache, listingCache.key == key {
            return listingCache.result
        }

        let capped = Array(request.entries.prefix(fiber.effectiveLimits[.listingEntries]))
        defer { fiber.clearArchive() }
        fiber.setArchive(request.archive, entries: capped)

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

        let response = await fiber.call(.listingProject, payload: payload)

        var outcome = ListingOutcome.invalid
        if response?.status == .ok, let array = response?.value?["decisions"]?.arrayValue {
            outcome = await OwnedTask.value(priority: .utility) { () -> ListingOutcome in
                guard let decisions = ModsCodec.decode([Decision].self, from: .array(array)) else {
                    return .invalid
                }

                return .decoded(decisions)
            }
        }
        guard case let .decoded(decisions) = outcome else {
            return .unavailable
        }

        var projected: [ArchiveEntryID: ModsClient.Decision] = [:]
        var ordinals = Set<Int>()
        let labelLimit = fiber.effectiveLimits[.labelBytes]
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

    private func refusal(for fiber: ModsFiber) -> String? {
        let caps = fiber.sessionLimits

        let active = catalog.mods.filter {
            $0.state == .active && $0.id != fiber.discovered.manifest.id
        }.count
        if active >= caps[.activeMods] {
            return "The active-mods limit (\(caps[.activeMods])) is reached."
        }

        let listing = ModsABI.capability(.listing).name
        guard fiber.discovered.manifest.capabilities.contains(where: { $0.capability == listing }) else {
            return nil
        }

        let other = catalog.mods.contains { row in
            guard row.id != fiber.discovered.manifest.id, row.state == .active,
                  let other = fibers[row.id] else { return false }

            return other.discovered.manifest.capabilities.contains { $0.capability == listing }
        }
        return other ? "Another mod already projects the listing." : nil
    }

    private func isProvider(_ fiber: ModsFiber, _ capability: ModsCapabilityID) -> Bool {
        let id = fiber.discovered.manifest.id
        guard catalog.rows[id]?.state == .active else { return false }

        let name = ModsABI.capability(capability).name
        return fiber.discovered.manifest.capabilities.contains { $0.capability == name }
    }

    private func isUIProvider(_ fiber: ModsFiber) -> Bool {
        isProvider(fiber, .ui)
    }

    private var orderedFibers: [ModsFiber] {
        catalog.order.compactMap { fibers[$0] }
    }

    private func rebuildRules() {
        rules = orderedFibers.flatMap(\.rules)
    }

    private func publish() {
        catalog.revision += 1
        let snapshot = Live(rules: rules, revision: catalog.revision)
        live.withLock { $0 = snapshot }
    }

    private func makeFiber(_ mod: ModsDiscoveredMod) -> ModsFiber {
        ModsFiber(
            discovered: mod,
            helperURL: helperURL,
            transportFactory: transportFactory,
            limits: limits,
        )
    }

    private func setRecordEnabled(_ enabled: Bool, for id: String) {
        guard catalog.setRecordEnabled(enabled, for: id) else { return }

        recordStore?.save(catalog.records)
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

@MemberwiseInit
public struct ModsPane: Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var tree: ModsViewIR.Node?
    public var message: String?
}
