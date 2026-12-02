public import Foundation
public import ModsABI
import Macros
import Substrate

@MemberwiseInit
public struct ModsRecord: Codable, Sendable, Equatable {
    public var id: String

    public var fingerprint: String
    public var version: String
    public var enabled: Bool
    public var installedAt: Date

    func matches(_ mod: ModsDiscoveredMod) -> Bool {
        fingerprint == mod.entryFingerprint && version == mod.manifest.version
    }
}

@MemberwiseInit
public struct ModsRecords: Sendable, Equatable {
    public var entries: [ModsRecord] = []

    public func record(for id: String) -> ModsRecord? {
        entries.first { $0.id == id }
    }

    public func isEnabled(_ mod: ModsDiscoveredMod) -> Bool {
        guard let record = record(for: mod.manifest.id) else { return false }

        return record.enabled && record.matches(mod)
    }

    public func reconciled(with discovered: [ModsDiscoveredMod], now: Date) -> ModsReconciliation {
        var known = Dictionary(entries.map { ($0.id, $0) }) { first, _ in first }
        var records: [ModsRecord] = []
        records.reserveCapacity(discovered.count)
        var adopted: [String] = []
        var changed: [String] = []

        for mod in discovered {
            let id = mod.manifest.id
            if let existing = known.removeValue(forKey: id) {
                if existing.matches(mod) {
                    records.append(existing)
                } else {
                    changed.append(id)
                    records.append(ModsRecord(
                        id: id,
                        fingerprint: mod.entryFingerprint,
                        version: mod.manifest.version,
                        enabled: false,
                        installedAt: existing.installedAt,
                    ))
                }
            } else {
                adopted.append(id)
                records.append(ModsRecord(
                    id: id,
                    fingerprint: mod.entryFingerprint,
                    version: mod.manifest.version,
                    enabled: false,
                    installedAt: now,
                ))
            }
        }

        let reconciled = Self(entries: records)
        return ModsReconciliation(
            records: reconciled,
            adopted: adopted,
            changed: changed,
            removed: known.keys.sorted(),
            didChange: reconciled != self,
        )
    }
}

@MemberwiseInit
public struct ModsReconciliation: Sendable, Equatable {
    public var records: ModsRecords
    public var adopted: [String]
    public var changed: [String]
    public var removed: [String]
    public var didChange: Bool
}

@MemberwiseInit
public struct ModsRecordStore: Sendable {
    public static let schema = 1
    public static let fileName = ".records.json"

    public var root: URL

    public var url: URL {
        root.appending(path: Self.fileName, directoryHint: .notDirectory)
    }

    public func load() -> ModsRecords {
        guard let data = try? Data(contentsOf: url),
              let file = try? Self.decoder.decode(File.self, from: data),
              file.schema == Self.schema else {
            return ModsRecords()
        }

        return ModsRecords(entries: file.mods)
    }

    @discardableResult
    public func save(_ records: ModsRecords) -> Bool {
        let file = File(schema: Self.schema, mods: records.entries)
        guard let data = try? Self.encoder.encode(file) else { return false }

        do {
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            Log.shared.emit(
                "mods.records.saveFailed",
                category: .mods,
                level: .error,
                message: "The mod record file could not be written.",
                error: error,
            )
            return false
        }
    }

    private struct File: Codable {
        let schema: Int
        let mods: [ModsRecord]
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

@MemberwiseInit(access: "internal")
struct ModsOrder {
    private static let key = "dev.rebis.transform.mods.order"

    private let defaults: UserDefaults

    var ids: [String] {
        defaults.stringArray(forKey: Self.key) ?? []
    }

    func save(_ ids: [String]) {
        defaults.set(ids, forKey: Self.key)
    }
}
