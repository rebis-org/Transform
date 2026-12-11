import Foundation
import Macros
import Substrate

package enum CloudSyncGroup: String, CaseIterable, Codable, Sendable {
    case language = "language"
    case shortcuts = "shortcuts"
    case fab = "fab"
    case presets = "presets"
    case exclusions = "exclusions"
}

@MemberwiseInit
package struct CloudSyncedKey: Sendable {
    package var name: String
    package var storage: PreferenceStorage
    package var group: CloudSyncGroup
}

package enum ReconcileDirection: Sendable {
    case launch
    case inbound
    case local
}

private struct CloudMetadata: Equatable, Sendable {
    var versions: [String: Int64] = [:]
    var tombstones: [String: Int64] = [:]

    func generation(of key: String) -> Int64 {
        max(versions[key] ?? 0, tombstones[key] ?? 0)
    }

    func isDeleted(_ key: String) -> Bool {
        (tombstones[key] ?? 0) > (versions[key] ?? 0)
    }
}

package final class CloudMirror: Sendable {
    static let versionsKey = "dev.rebis.transform.cloud.versions"
    static let tombstonesKey = "dev.rebis.transform.cloud.tombstones"

    static let rebaseKey = "dev.rebis.transform.cloud.rebase"
    static let cloudValueByteLimit = 512 * 1_024

    static let cloudTotalByteLimit = 1_024 * 1_024
    static let cloudKeyLimit = 1_000
    private static let coalesceWindow: Duration = .milliseconds(250)

    private enum Phase: Hashable, Sendable {
        case observe
        case flush
        case launch
    }

    private enum Effect {
        case skip
        case pushValue
        case pullValue
        case pushDeletion
        case pullDeletion
    }

    private struct Rebase: Sendable {
        var locals: [String: PreferenceValue?] = [:]
    }

    private struct State: Sendable {
        var metadata: CloudMetadata
        var isStarted = false

        var hasStopped = false
        var pending: Set<String> = []
        var rebase: Rebase?
    }

    private struct Pass {
        var metadata: CloudMetadata
        var remote: CloudMetadata
        var didPush = false
    }

    private struct Decision {
        let localValue: PreferenceValue?
        let remoteValue: PreferenceValue?
        let local: CloudMetadata
        let remote: CloudMetadata
        let direction: ReconcileDirection
        let rebase: Rebase?
    }

    private let store: PreferenceStorage
    private let metadataStore: PreferenceStorage
    private let storages: [String: PreferenceStorage]
    private let names: [String]
    private let gate = Locked(())
    private let state: Locked<State>
    private let phases = TaskRegistry<Phase>()

    package init(
        store: PreferenceStorage = .cloud,
        metadata: PreferenceStorage = .standardSuite,
        keys: [CloudSyncedKey],
    ) {
        self.store = store
        metadataStore = metadata

        var storages: [String: PreferenceStorage] = [:]
        var names: [String] = []
        for key in keys where storages[key.name] == nil {
            storages[key.name] = key.storage
            names.append(key.name)
        }
        self.storages = storages
        self.names = names
        let isRebasing = metadata.object(forKey: Self.rebaseKey)?.boolValue ?? false
        state = Locked(State(
            metadata: Self.readMetadata(from: metadata),
            rebase: isRebasing ? Rebase() : nil,
        ))
    }

    package func start() {
        let started = state.withLock { state -> Bool in
            guard !state.isStarted else { return false }

            state.isStarted = true
            state.hasStopped = false
            return true
        }
        guard started else { return }

        observeExternalChanges()

        phases.spawn(.launch) { [weak self] in
            self?.reconcile(direction: .launch)
        }
    }

    package func stop() {
        let stopped = state.withLock { state -> Bool in
            guard state.isStarted else { return false }

            state.isStarted = false
            state.hasStopped = true
            return true
        }
        guard stopped else { return }

        gate.withLock { _ in flushPendingLocalWrites() }
        phases.cancel(.observe)
        phases.cancel(.flush)
    }

    package func publishTombstones() {
        gate.withLock { _ in
            state.withLock { $0.pending.removeAll() }

            inPass { pass in
                for name in names.sorted() {
                    guard storages[name]?.isForced(forKey: name) != true,
                          store.object(forKey: name) != nil || pass.metadata.generation(of: name) > 0
                    else { continue }

                    let decision = Decision(
                        localValue: nil,
                        remoteValue: store.object(forKey: name),
                        local: pass.metadata,
                        remote: pass.remote,
                        direction: .local,
                        rebase: nil,
                    )
                    execute(.pushDeletion, for: name, decision, &pass)
                }
            }
        }
    }

    package func reconcile(direction: ReconcileDirection) {
        gate.withLock { _ in
            reconcileLocked(direction)
        }
    }

    @discardableResult
    package func mirrorLocalChanges(_ keyNames: [String]) -> Bool {
        let allowlisted = keyNames.filter { storages[$0] != nil }

        guard !state.withLock({ $0.hasStopped }), !allowlisted.isEmpty else { return false }

        state.withLock { $0.pending.formUnion(allowlisted) }
        phases.spawn(.flush) { [weak self] in
            guard let self else { return }

            do {
                try await Task.sleep(for: Self.coalesceWindow)
            } catch {
                return
            }
            gate.withLock { _ in
                self.flushPendingLocalWrites()
            }
        }
        return true
    }

    private func observeExternalChanges() {
        guard let name = store.changeNotification, let kind = Notices.Kind(name: name) else { return }

        phases.spawn(.observe) { [weak self] in
            guard let self else { return }

            for await notice in Notices.stream([kind]) {
                handleExternalChange(notice)
            }
        }
    }

    private func handleExternalChange(_ change: Notice) {
        guard let reason = change.reason else {
            return
        }

        if reason == NSUbiquitousKeyValueStoreQuotaViolationChange {
            mirrorLocalChanges(names)
            return
        }
        guard reason == NSUbiquitousKeyValueStoreAccountChange else {
            reconcile(direction: .inbound)
            return
        }

        accountChanged()
    }

    package func accountChanged() {
        gate.withLock { _ in
            let baseline = names.reduce(into: [String: PreferenceValue?]()) { locals, name in
                locals[name] = storages[name]?.persistedObject(forKey: name)
            }
            state.withLock { state in
                state.metadata = CloudMetadata()
                state.pending.removeAll()
                state.rebase = Rebase(locals: baseline)
            }
            Self.writeMetadata(CloudMetadata(), to: metadataStore)
            metadataStore.set(.bool(true), forKey: Self.rebaseKey)
            reconcileLocked(.inbound)
        }
        Logs.emit(
            "preferences.cloud.accountChanged",
            category: .app,
            level: .notice,
        )
    }

    private func reconcileLocked(_ direction: ReconcileDirection) {
        if direction != .local {
            _ = store.synchronize()
        }

        flushPendingLocalWrites()

        inPass { pass in
            let rebase = state.withLock { $0.rebase }
            let snapshots = snapshots()

            for name in names.sorted() {
                guard storages[name]?.isForced(forKey: name) != true else { continue }

                let decision = Decision(
                    localValue: snapshots.local[name],
                    remoteValue: snapshots.remote[name],
                    local: pass.metadata,
                    remote: pass.remote,
                    direction: direction,
                    rebase: rebase,
                )
                execute(effect(for: name, decision), for: name, decision, &pass)
            }
        }
    }

    private func flushPendingLocalWrites() {
        let pending = state.withLock { state -> Set<String> in
            let pending = state.pending
            state.pending.removeAll()
            return pending
        }
        guard !pending.isEmpty else { return }

        flushLocked(pending)
    }

    private func snapshots() -> (local: [String: PreferenceValue], remote: [String: PreferenceValue]) {
        var local: [String: PreferenceValue] = [:]
        var remote: [String: PreferenceValue] = [:]
        for name in names {
            if let value = storages[name]?.persistedObject(forKey: name) {
                local[name] = value
            }
            if let value = store.object(forKey: name) {
                remote[name] = value
            }
        }
        return (local, remote)
    }

    private func flushLocked(_ pending: Set<String>) {
        var didPush = false
        inPass { pass in
            for name in pending.sorted() {
                guard let storage = storages[name], !storage.isForced(forKey: name) else { continue }

                let localValue = storage.persistedObject(forKey: name)
                let remoteValue = store.object(forKey: name)

                guard localValue != remoteValue else { continue }

                let effect: Effect
                if localValue != nil {
                    effect = .pushValue
                } else {
                    guard pass.metadata.generation(of: name) > 0, !pass.metadata.isDeleted(name) else { continue }

                    effect = .pushDeletion
                }
                let decision = Decision(
                    localValue: localValue,
                    remoteValue: remoteValue,
                    local: pass.metadata,
                    remote: pass.remote,
                    direction: .local,
                    rebase: nil,
                )
                execute(effect, for: name, decision, &pass)
            }
            didPush = pass.didPush
        }
        if didPush {
            endRebaseOnUserWrite()
        }
    }

    private func endRebaseOnUserWrite() {
        let wasRebasing = state.withLock { state -> Bool in
            guard state.rebase != nil else { return false }

            state.rebase = nil
            return true
        }
        guard wasRebasing else { return }

        metadataStore.removeObject(forKey: Self.rebaseKey)
    }

    private func effect(for name: String, _ decision: Decision) -> Effect {
        guard let rebase = decision.rebase else {
            return generationEffect(for: name, decision)
        }

        let carries = decision.remoteValue != nil && !decision.remote.isDeleted(name)

        if let recorded = rebase.locals[name], recorded != decision.localValue {
            return .skip
        }
        return carries ? .pullValue : .skip
    }

    private func generationEffect(for name: String, _ decision: Decision) -> Effect {
        let localGeneration = decision.local.generation(of: name)
        let remoteGeneration = decision.remote.generation(of: name)

        if localGeneration > remoteGeneration {
            return decision.local.isDeleted(name) || decision.localValue == nil ? .pushDeletion : .pushValue
        }
        if remoteGeneration > localGeneration {
            return decision.remote.isDeleted(name) || decision.remoteValue == nil ? .pullDeletion : .pullValue
        }
        return equalGenerationEffect(for: name, decision)
    }

    private func equalGenerationEffect(for name: String, _ decision: Decision) -> Effect {
        let localPresent = decision.localValue != nil && !decision.local.isDeleted(name)
        let remotePresent = decision.remoteValue != nil && !decision.remote.isDeleted(name)
        if localPresent != remotePresent {
            return localPresent ? .pushValue : .pullValue
        }
        guard localPresent else { return .skip }

        if decision.localValue == decision.remoteValue { return .skip }

        return decision.direction == .inbound ? .pullValue : .pushValue
    }

    private func execute(
        _ effect: Effect,
        for name: String,
        _ decision: Decision,
        _ pass: inout Pass,
    ) {
        switch effect {
        case .skip:
            return

        case .pushValue:
            guard let localValue = decision.localValue,
                  canPush(name: name, value: localValue, remoteValue: decision.remoteValue)
            else { return }

            let next = nextGeneration(for: name, metadata: pass.metadata, remote: pass.remote)
            store.set(localValue, forKey: name)
            pass.metadata.versions[name] = next
            pass.metadata.tombstones[name] = nil
            pass.remote.versions[name] = next
            pass.remote.tombstones[name] = nil
            pass.didPush = true

        case .pullValue:
            guard let remoteValue = decision.remoteValue, let storage = storages[name] else { return }

            storage.set(remoteValue, forKey: name)
            pass.metadata.versions[name] = pass.remote.versions[name]
            pass.metadata.tombstones[name] = nil
            if decision.rebase != nil {
                state.withLock { $0.rebase?.locals[name] = remoteValue }
            }

        case .pushDeletion:
            let next = nextGeneration(for: name, metadata: pass.metadata, remote: pass.remote)
            store.removeObject(forKey: name)
            pass.metadata.versions[name] = nil
            pass.metadata.tombstones[name] = next
            pass.remote.versions[name] = nil
            pass.remote.tombstones[name] = next
            pass.didPush = true

        case .pullDeletion:
            guard let storage = storages[name] else { return }

            storage.removeObject(forKey: name)
            pass.metadata.versions[name] = nil
            pass.metadata.tombstones[name] = pass.remote.tombstones[name]
        }
    }

    private func nextGeneration(
        for name: String,
        metadata: CloudMetadata,
        remote: CloudMetadata,
    ) -> Int64 {
        let maximum = max(
            metadata.generation(of: name),
            remote.generation(of: name),
        )
        return maximum == .max ? .max : maximum + 1
    }

    private func canPush(name: String, value: PreferenceValue, remoteValue: PreferenceValue?) -> Bool {
        guard let byteCount = Self.encodedSize(of: value) else {
            Logs.emit(
                "preferences.cloud.unsupported",
                category: .app,
                level: .notice,
                fields: ["key": .text(name)],
            )
            return false
        }
        guard byteCount <= Self.cloudValueByteLimit else {
            Logs.emit(
                "preferences.cloud.oversized",
                category: .app,
                level: .notice,
                fields: ["key": .text(name)],
            )
            return false
        }

        let existingSize = remoteValue.flatMap(Self.encodedSize) ?? 0
        let remaining = Self.cloudTotalByteLimit - existingSize - Self.storedByteCount(in: store, excluding: name)
        guard byteCount <= remaining else {
            Logs.emit(
                "preferences.cloud.overBudget",
                category: .app,
                level: .notice,
                fields: ["key": .text(name)],
            )
            return false
        }
        guard remoteValue != nil || Self.userKeyCount(in: store) < Self.cloudKeyLimit else {
            Logs.emit(
                "preferences.cloud.full",
                category: .app,
                level: .notice,
                fields: ["key": .text(name)],
            )
            return false
        }

        return true
    }

    private static func storedByteCount(in store: PreferenceStorage, excluding key: String) -> Int {
        store.dictionaryRepresentation.reduce(0) { total, entry in
            guard entry.key != key else { return total }

            return total + (encodedSize(of: entry.value) ?? 0)
        }
    }

    private static func userKeyCount(in store: PreferenceStorage) -> Int {
        store.dictionaryRepresentation.keys
            .filter { $0 != versionsKey && $0 != tombstonesKey }
            .count
    }

    private static func encodedSize(of value: PreferenceValue) -> Int? {
        guard let data = try? PropertyListSerialization.data(
            fromPropertyList: value.propertyList,
            format: .binary,
            options: 0,
        ) else {
            return nil
        }

        return data.count
    }

    private func inPass(_ body: (inout Pass) -> Void) {
        var pass = Pass(
            metadata: state.withLock { $0.metadata },
            remote: Self.readMetadata(from: store),
        )
        let metadataBefore = pass.metadata
        let remoteBefore = pass.remote
        body(&pass)
        persist(pass, metadataBefore: metadataBefore, remoteBefore: remoteBefore)
    }

    private func persist(
        _ pass: Pass,
        metadataBefore: CloudMetadata,
        remoteBefore: CloudMetadata,
    ) {
        if pass.metadata != metadataBefore {
            state.withLock { $0.metadata = pass.metadata }
            Self.writeMetadata(pass.metadata, to: metadataStore)
        }
        if pass.remote != remoteBefore {
            Self.writeMetadata(pass.remote, to: store)
        }
        if pass.didPush {
            _ = store.synchronize()
        }
    }

    private static func readMetadata(from storage: PreferenceStorage) -> CloudMetadata {
        CloudMetadata(
            versions: readGenerations(from: storage, key: versionsKey),
            tombstones: readGenerations(from: storage, key: tombstonesKey),
        )
    }

    private static func readGenerations(from storage: PreferenceStorage, key: String) -> [String: Int64] {
        guard case let .dictionary(values)? = storage.object(forKey: key) else { return [:] }

        var generations: [String: Int64] = [:]
        for (name, element) in values {
            switch element {
            case let .number(value):
                generations[name] = value

            case let .unsigned(value):
                generations[name] = Int64(clamping: value)

            default:
                continue
            }
        }
        return generations
    }

    private static func writeMetadata(_ metadata: CloudMetadata, to storage: PreferenceStorage) {
        let versions = metadata.versions.mapValues(PreferenceValue.number)
        let tombstones = metadata.tombstones.mapValues(PreferenceValue.number)
        storage.set(.dictionary(versions), forKey: versionsKey)
        storage.set(.dictionary(tombstones), forKey: tombstonesKey)
    }
}

@MainActor
package enum CloudSync {
    private static var baseKeys: [CloudSyncedKey] = []
    private static var mirror: CloudMirror?
    private static var monitors: [ExternalChangeMonitor] = []

    private static var enabledKeyNames: [String] = []

    package static func start(keys: [CloudSyncedKey], enabledGroups: Set<CloudSyncGroup>) {
        if baseKeys.isEmpty {
            baseKeys = keys
        }
        apply(enabledGroups: enabledGroups)
    }

    package static func apply(enabledGroups: Set<CloudSyncGroup>) {
        guard !baseKeys.isEmpty else { return }

        let selected = baseKeys.filter { enabledGroups.contains($0.group) }
        let names = selected.map(\.name)
        guard names != enabledKeyNames else { return }

        enabledKeyNames = names
        tearDown()
        guard !selected.isEmpty else { return }

        let mirror = CloudMirror(
            store: Defaults.cloud.storage,
            metadata: Defaults.standard.storage,
            keys: selected,
        )
        self.mirror = mirror
        mirror.start()
        monitors = makeMonitors(for: selected)
    }

    package static func publishReset() {
        mirror?.publishTombstones()
    }

    package static func refreshFromCloud() {
        mirror?.reconcile(direction: .launch)
    }

    @discardableResult
    package static func mirrorLocalChanges(_ keyNames: [String]) -> Bool {
        mirror?.mirrorLocalChanges(keyNames) ?? false
    }

    private static func tearDown() {
        for monitor in monitors {
            monitor.invalidate()
        }
        monitors = []
        mirror?.stop()
        mirror = nil
    }

    private static func makeMonitors(for keys: [CloudSyncedKey]) -> [ExternalChangeMonitor] {
        var groups: [(storage: PreferenceStorage, names: [String])] = []
        for key in keys {
            if let index = groups.firstIndex(where: { $0.storage == key.storage }) {
                if !groups[index].names.contains(key.name) {
                    groups[index].names.append(key.name)
                }
            } else {
                groups.append((key.storage, [key.name]))
            }
        }

        return groups.map { group in
            ExternalChangeMonitor(
                storage: group.storage,
                keys: group.names,
                doorbells: Doorbell.allCases,
            ) { names in
                Self.mirrorLocalChanges(names)
            }
        }
    }
}

@MainActor
package final class ExternalChangeMonitor {
    private let storage: PreferenceStorage
    private let keys: [String]
    private let onChange: @MainActor @Sendable ([String]) -> Void
    private var observations: [NoticeObservation] = []
    private var doorbellObservers: [Doorbell.Observer] = []
    private var snapshot: [String: PreferenceValue] = [:]
    private var isObserving = true

    package init(
        storage: PreferenceStorage,
        keys: [String],
        doorbells: [Doorbell] = [],
        onChange: @escaping @MainActor @Sendable ([String]) -> Void,
    ) {
        self.storage = storage
        self.keys = keys
        self.onChange = onChange
        snapshot = Self.capture(storage, keys)
        subscribe(doorbells)
    }

    package func refresh() {
        guard isObserving else { return }

        let next = Self.capture(storage, keys)
        let changed = keys.filter { snapshot[$0] != next[$0] }
        snapshot = next
        guard !changed.isEmpty else { return }

        Logs.emit(
            "preferences.externalChange",
            category: .app,
            level: .debug,
            message: "external preference change detected",
            fields: ["keys": .text(changed.joined(separator: ","))],
        )
        onChange(changed)
    }

    package func invalidate() {
        guard isObserving else { return }

        isObserving = false
        observations.removeAll()
        doorbellObservers.removeAll()
    }

    private func subscribe(_ doorbells: [Doorbell]) {
        if let name = storage.changeNotification, let kind = Notices.Kind(name: name) {
            observations.append(Notices.observe(kind) { [weak self] _ in self?.refresh() })
        }
        observations.append(Notices.observe(.defaultsValuesRemoved) { [weak self] _ in self?.refresh() })
        for doorbell in doorbells {
            doorbellObservers.append(Doorbell.Observer(doorbell) { [weak self] in
                self?.refresh()
            })
        }
    }

    private static func capture(_ storage: PreferenceStorage, _ keys: [String]) -> [String: PreferenceValue] {
        var values: [String: PreferenceValue] = [:]
        for key in keys {
            if let value = storage.object(forKey: key) {
                values[key] = value
            }
        }
        return values
    }
}
