public import Foundation
import Macros
import Substrate

private func bundledPassThrough(_ value: PreferenceValue) -> PreferenceValue? {
    value
}

@MemberwiseInit(access: "internal")
package struct PreferenceCodec<Value: Sendable>: Sendable {
    let read: @Sendable (PreferenceStorage, String) -> Value?
    let write: @Sendable (PreferenceStorage, String, Value) -> Void
    let register: @Sendable (PreferenceStorage, String, Value) -> Void
    let bundled: @Sendable (PreferenceValue) -> PreferenceValue?
}

package struct PreferenceKey<Value: Sendable>: Sendable {
    package let name: String
    package let defaultValue: Value
    private let codec: PreferenceCodec<Value>

    package init(name: String, default defaultValue: Value, codec: PreferenceCodec<Value>) {
        self.name = name
        self.defaultValue = defaultValue
        self.codec = codec
    }

    package init(
        name: String,
        default defaultValue: Value,
        read: @escaping @Sendable (PreferenceStorage, String) -> Value?,
        write: @escaping @Sendable (PreferenceStorage, String, Value) -> Void,
        register: @escaping @Sendable (PreferenceStorage, String, Value) -> Void,
        bundled: @escaping @Sendable (PreferenceValue) -> PreferenceValue? = bundledPassThrough,
    ) {
        self.init(
            name: name,
            default: defaultValue,
            codec: PreferenceCodec(read: read, write: write, register: register, bundled: bundled),
        )
    }

    package func value(in domain: Defaults) -> Value {
        value(in: domain.storage)
    }

    package func value(in storage: PreferenceStorage) -> Value {
        codec.read(storage, name) ?? defaultValue
    }

    package func set(_ value: Value, in storage: PreferenceStorage) {
        codec.write(storage, name, value)
    }

    @discardableResult
    package func update(_ value: Value, in domain: Defaults) -> Bool where Value: Equatable {
        update(value, in: domain.storage)
    }

    @discardableResult
    package func update(_ value: Value, in storage: PreferenceStorage) -> Bool where Value: Equatable {
        guard !storage.isForced(forKey: name), self.value(in: storage) != value else { return false }

        set(value, in: storage)
        Logs.emit("preferences.write", category: .app, level: .debug, fields: ["key": .text(name)])
        return true
    }

    package func registerDefault(in domain: Defaults) {
        registerDefault(in: domain.storage)
    }

    package func registerDefault(in storage: PreferenceStorage) {
        codec.register(storage, name, defaultValue)
    }
}

public protocol SharedPreferenceKey: Sendable {
    var name: String { get }

    func registerDefault(in domain: Defaults)
}

package protocol BundledPreferenceKey: SharedPreferenceKey {
    func bundledValue(_ value: PreferenceValue) -> PreferenceValue?
}

extension PreferenceKey: BundledPreferenceKey {
    package func bundledValue(_ value: PreferenceValue) -> PreferenceValue? {
        codec.bundled(value)
    }
}

extension PreferenceKey where Value: PreferenceScalar {
    package init(name: String, default defaultValue: Value) {
        self.init(
            name: name,
            default: defaultValue,
            read: { storage, name in
                storage.object(forKey: name).flatMap(Value.init(preferenceValue:))
            },
            write: { storage, name, value in
                storage.set(value.preferenceValue, forKey: name)
            },
            register: { storage, name, value in
                storage.register(defaults: [name: value.preferenceValue])
            },
            bundled: { value in
                Value(preferenceValue: value)?.preferenceValue
            },
        )
    }
}

extension PreferenceKey where Value == String? {
    package init(name: String) {
        self.init(
            name: name,
            default: nil,
            read: { storage, name in
                storage.object(forKey: name)?.stringValue
            },
            write: { storage, name, value in
                storage.set(value.map(PreferenceValue.string), forKey: name)
            },
            register: { storage, name, value in
                if let value {
                    storage.register(defaults: [name: .string(value)])
                }
            },
            bundled: { $0.stringValue.map(PreferenceValue.string) },
        )
    }
}

extension PreferenceKey where Value: RawRepresentable, Value.RawValue == String {
    package init(name: String, default defaultValue: Value) {
        self.init(
            name: name,
            default: defaultValue,
            read: { storage, name in
                storage.object(forKey: name)?.stringValue.flatMap(Value.init(rawValue:))
            },
            write: { storage, name, value in
                storage.set(.string(value.rawValue), forKey: name)
            },
            register: { storage, name, value in
                storage.register(defaults: [name: .string(value.rawValue)])
            },
            bundled: { value in
                value.stringValue.flatMap(Value.init(rawValue:)).map { .string($0.rawValue) }
            },
        )
    }
}

extension PreferenceKey where Value: Codable {
    package init(name: String, codableDefault defaultValue: Value) {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        self.init(
            name: name,
            default: defaultValue,
            read: { storage, name in
                guard let data = storage.object(forKey: name)?.dataValue else { return nil }

                do {
                    return try decoder.decode(Value.self, from: data)
                } catch {
                    Logs.emit(
                        "preferences.value.undecodable",
                        category: .app,
                        level: .notice,
                        fields: ["key": .text(name)],
                    )
                    return nil
                }
            },
            write: { storage, name, value in
                do {
                    let data = try encoder.encode(value)
                    storage.set(.data(data), forKey: name)
                } catch {
                    Logs.emit(
                        "preferences.value.uncodable",
                        category: .app,
                        level: .notice,
                        fields: ["key": .text(name)],
                    )
                }
            },
            register: { storage, name, value in
                if let data = try? encoder.encode(value) {
                    storage.register(defaults: [name: .data(data)])
                }
            },
            bundled: { value in
                if case .data = value { return value }
                guard let data = try? JSONSerialization.data(
                    withJSONObject: value.propertyList,
                    options: .fragmentsAllowed,
                ) else { return nil }

                return .data(data)
            },
        )
    }
}

package struct PreferenceSync<Root> {
    private let _pull: (PreferenceStorage, inout Root) -> Void
    private let _push: (Root, PreferenceStorage) -> Bool

    package func pull(_ storage: PreferenceStorage, _ root: inout Root) {
        _pull(storage, &root)
    }

    package func push(_ root: Root, _ storage: PreferenceStorage) -> Bool {
        _push(root, storage)
    }

    package init<Value: Equatable & Sendable>(
        _ keyPath: WritableKeyPath<Root, Value>,
        _ key: PreferenceKey<Value>,
    ) {
        self.init(
            keyPath,
            key,
            decode: { $0 },
            encode: { $0 },
        )
    }

    package init<Value: Equatable & Sendable, Stored: Equatable & Sendable>(
        _ keyPath: WritableKeyPath<Root, Value>,
        _ key: PreferenceKey<Stored>,
        decode: @escaping (Stored) -> Value,
        encode: @escaping (Value) -> Stored,
    ) {
        let row = Row(keyPath: keyPath, key: key, decode: decode, encode: encode)
        _pull = { storage, root in row.pull(storage, &root) }
        _push = { root, storage in row.push(root, storage) }
    }
}

private struct Row<Root, Value: Equatable & Sendable, Stored: Equatable & Sendable> {
    let keyPath: WritableKeyPath<Root, Value>
    let key: PreferenceKey<Stored>
    let decode: (Stored) -> Value
    let encode: (Value) -> Stored

    func pull(_ storage: PreferenceStorage, _ root: inout Root) {
        root[keyPath: keyPath] = decode(key.value(in: storage))
    }

    func push(_ root: Root, _ storage: PreferenceStorage) -> Bool {
        key.update(encode(root[keyPath: keyPath]), in: storage)
    }
}

@MemberwiseInit(access: "internal")
package struct PreferenceBackend: Sendable {
    let read: @Sendable (String) -> Any?
    let readPersisted: @Sendable (String) -> Any?
    let write: @Sendable (Any?, String) -> Void
    let register: @Sendable ([String: Any]) -> Void
    let isForced: @Sendable (String) -> Bool
    let synchronize: @Sendable () -> Bool
    let representation: @Sendable () -> [String: Any]
    let suite: @Sendable () -> UserDefaults?
    let changeNotification: Notification.Name?
}

extension PreferenceBackend {
    static func suite(
        resolve: @escaping @Sendable () -> UserDefaults?,
        persistentDomain: @escaping @Sendable () -> String?,
        notification: Notification.Name? = UserDefaults.didChangeNotification,
    ) -> Self {
        Self(
            read: { resolve()?.object(forKey: $0) },
            readPersisted: { key in
                guard let name = persistentDomain() else { return nil }

                return UserDefaults.standard.persistentDomain(forName: name)?[key]
            },
            write: { value, key in resolve()?.set(value, forKey: key) },
            register: { resolve()?.register(defaults: $0) },
            isForced: { resolve()?.objectIsForced(forKey: $0) ?? false },
            synchronize: { true },
            representation: { resolve()?.dictionaryRepresentation() ?? [:] },
            suite: resolve,
            changeNotification: notification,
        )
    }

    static let cloud = Self(
        read: { NSUbiquitousKeyValueStore.default.object(forKey: $0) },
        readPersisted: { NSUbiquitousKeyValueStore.default.object(forKey: $0) },
        write: { value, key in NSUbiquitousKeyValueStore.default.set(value, forKey: key) },
        register: { _ in },
        isForced: { _ in false },
        synchronize: { NSUbiquitousKeyValueStore.default.synchronize() },
        representation: { NSUbiquitousKeyValueStore.default.dictionaryRepresentation },
        suite: { nil },
        changeNotification: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
    )

    #if DEBUG
        static func memory(_ store: MemoryPreferenceStore) -> Self {
            Self(
                read: { store.object(forKey: $0)?.propertyList },
                readPersisted: { store.persistedObject(forKey: $0)?.propertyList },
                write: { value, key in
                    store.set(value.flatMap(PreferenceValue.init(propertyList:)), forKey: key)
                },
                register: { store.register(defaults: $0.compactMapValues(PreferenceValue.init(propertyList:))) },
                isForced: { store.isForced(forKey: $0) },
                synchronize: { store.synchronize() },
                representation: { store.dictionaryRepresentation.mapValues(\.propertyList) },
                suite: { nil },
                changeNotification: store.changeNotification,
            )
        }
    #endif
}

@MemberwiseInit(access: "internal")
package struct PreferenceStorage: Sendable {
    package enum Identity: Sendable, Hashable {
        case standard
        case shared
        case cloud
        case scratch(String)
        case memory(ObjectIdentifier)
    }

    let identity: Identity
    let backend: PreferenceBackend

    package var crossesProcess: Bool { identity == .shared }
}

extension PreferenceStorage: Equatable {
    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.identity == rhs.identity
    }
}

extension PreferenceStorage {
    package static let standardSuite = Self(
        identity: .standard,
        backend: .suite(
            resolve: { .standard },
            persistentDomain: { Bundle.main.bundleIdentifier },
        ),
    )

    package static let sharedSuite = Self(
        identity: .shared,
        backend: .suite(
            resolve: { Transport.sharedDefaults ?? .standard },
            persistentDomain: { Transport.appGroupIdentifier },
        ),
    )

    package static let cloud = Self(identity: .cloud, backend: .cloud)

    #if DEBUG
        package static func scratch(_ name: String) -> Self {
            Self(
                identity: .scratch(name),
                backend: .suite(
                    resolve: { UserDefaults(suiteName: name) },
                    persistentDomain: { name },
                ),
            )
        }

        package static func memory(_ store: MemoryPreferenceStore) -> Self {
            Self(identity: .memory(ObjectIdentifier(store)), backend: .memory(store))
        }
    #endif
}

extension PreferenceStorage {
    package func object(forKey key: String) -> PreferenceValue? {
        backend.read(key).flatMap(PreferenceValue.init(propertyList:))
    }

    package func persistedObject(forKey key: String) -> PreferenceValue? {
        backend.readPersisted(key).flatMap(PreferenceValue.init(propertyList:))
    }

    package func set(_ value: PreferenceValue?, forKey key: String) {
        backend.write(value?.propertyList, key)
        ring(key)
    }

    package func removeObject(forKey key: String) {
        set(nil, forKey: key)
    }

    private func ring(_ key: String) {
        guard crossesProcess, let doorbell = Doorbell.ringing(forKeyNames: [key]).first else { return }

        doorbell.post()
    }

    package func register(defaults: [String: PreferenceValue]) {
        backend.register(defaults.mapValues(\.propertyList))
    }

    package func isForced(forKey key: String) -> Bool {
        backend.isForced(key)
    }

    @discardableResult
    package func synchronize() -> Bool {
        backend.synchronize()
    }

    package var dictionaryRepresentation: [String: PreferenceValue] {
        backend.representation().compactMapValues(PreferenceValue.init(propertyList:))
    }

    package var notificationSuite: UserDefaults? {
        backend.suite()
    }

    package var changeNotification: Notification.Name? {
        backend.changeNotification
    }
}

public enum Defaults: Sendable {
    case standard
    case shared
    case cloud
}

extension Defaults {
    package var storage: PreferenceStorage {
        switch self {
        case .standard:
            .standardSuite

        case .shared:
            .sharedSuite

        case .cloud:
            .cloud
        }
    }

    public func isForced(_ keyName: String) -> Bool {
        storage.isForced(forKey: keyName)
    }

    public func removeValues(forKeyNames names: [String]) {
        guard !names.isEmpty else { return }

        let storage = storage
        for name in names {
            storage.removeObject(forKey: name)
        }
        Notices.post(.defaultsValuesRemoved, object: storage.notificationSuite, notice: Notice(keyNames: names))
    }
}

#if DEBUG
    package final class MemoryPreferenceStore: Sendable {
        private struct State: Sendable {
            var values: [String: PreferenceValue] = [:]
            var registered: [String: PreferenceValue] = [:]
            var syncCount = 0
        }

        private let state = Locked(State())
        private let announcesChanges: Bool
        private let forcedKeys: Set<String>

        package init(announcesChanges: Bool = true, forcedKeys: Set<String> = []) {
            self.announcesChanges = announcesChanges
            self.forcedKeys = forcedKeys
        }

        package var changeNotification: Notification.Name? {
            if announcesChanges { .memoryPreferencesChanged } else { nil }
        }

        package var synchronizeCount: Int {
            state.withLock { $0.syncCount }
        }

        func isForced(forKey key: String) -> Bool {
            forcedKeys.contains(key)
        }

        func object(forKey key: String) -> PreferenceValue? {
            state.withLock { $0.values[key] ?? $0.registered[key] }
        }

        func persistedObject(forKey key: String) -> PreferenceValue? {
            state.withLock { $0.values[key] }
        }

        func set(_ value: PreferenceValue?, forKey key: String) {
            state.withLock { $0.values[key] = value }
            postChange()
        }

        func register(defaults values: [String: PreferenceValue]) {
            state.withLock { state in
                for (key, value) in values {
                    state.registered[key] = value
                }
            }
        }

        func synchronize() -> Bool {
            state.withLock { $0.syncCount += 1 }
            return true
        }

        var dictionaryRepresentation: [String: PreferenceValue] {
            state.withLock { state in
                var representation = state.registered
                representation.merge(state.values) { _, stored in stored }
                return representation
            }
        }

        private func postChange() {
            guard announcesChanges else { return }

            Notices.post(.memoryPreferencesChanged)
        }
    }

    extension PreferenceStorage {
        package static func memory(
            announcesChanges: Bool = true,
            forcedKeys: Set<String> = [],
        ) -> Self {
            memory(MemoryPreferenceStore(announcesChanges: announcesChanges, forcedKeys: forcedKeys))
        }
    }
#endif

@MemberwiseInit
package struct PreferenceStores: Sendable {
    package var standard: PreferenceStorage
    package var shared: PreferenceStorage

    package static let live = Self(
        standard: .standardSuite,
        shared: .sharedSuite,
    )
}

public enum BundledDefaults {
    public static func register(
        plistName: String,
        in domain: Defaults,
        keys: some Sequence<any SharedPreferenceKey>,
    ) {
        guard let url = plistURL(named: plistName),
              let data = try? Data(contentsOf: url),
              let contents = (unsafe try? PropertyListSerialization.propertyList(
                  from: data,
                  options: [],
                  format: nil,
              )) as? [String: Any]
        else {
            return
        }

        var catalog: [String: any BundledPreferenceKey] = [:]
        for key in keys {
            guard let key = key as? any BundledPreferenceKey else { continue }

            catalog[key.name] = key
        }

        var filtered: [String: PreferenceValue] = [:]
        for (name, object) in contents {
            guard let key = catalog[name], let value = PreferenceValue(propertyList: object),
                  let stored = key.bundledValue(value)
            else { continue }

            filtered[name] = stored
        }
        domain.storage.register(defaults: filtered)
    }

    private static func plistURL(named name: String) -> URL? {
        if let identifier = Transport.appGroupIdentifier,
           let container = FileManager.default.containerURL(
               forSecurityApplicationGroupIdentifier: identifier,
           ) {
            let candidate = container.appending(path: name, directoryHint: .notDirectory)
            if FileManager.default.fileExists(atPath: candidate.fileSystemPath) {
                return candidate
            }
        }
        return Bundle.main.url(forResource: name, withExtension: nil)
    }
}
