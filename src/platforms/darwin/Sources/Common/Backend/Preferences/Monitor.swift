import Foundation
import Substrate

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

        var next: [String: PreferenceValue] = [:]
        var changed: [String] = []
        for key in keys {
            let value = storage.object(forKey: key)
            if let value {
                next[key] = value
            }
            if snapshot[key] != value {
                changed.append(key)
            }
        }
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
