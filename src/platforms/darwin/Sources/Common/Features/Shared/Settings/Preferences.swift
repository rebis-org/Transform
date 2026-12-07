public import Backend
import Macros

public typealias FabAction = OperationKind

extension OperationKind {
    public static let orderedDefaults: [String] = allCases.map(\.rawValue)

    public static func sanitize(_ items: [String]) -> [String] {
        items.filter { Self(rawValue: $0) != nil }
    }
}

public enum PresetSelectionPolicy: String, Codable, CaseIterable, Sendable {
    case lastUsed = "lastUsed"
    case specific = "specific"
}

@MemberwiseInit
package struct PreferenceDescriptor: Sendable {
    package let name: String
    package let storage: Defaults
    package let cloudGroup: CloudSyncGroup?
}

package enum PreferenceCatalog {
    private static let cloudGroups: [String: CloudSyncGroup] = [
        AppSettingsModel.Key.appLanguageName: .language,
        AppSettingsModel.Key.commandKeySchemeName: .shortcuts,
        AppSettingsModel.Key.commandShortcutsName: .shortcuts,
        AppSettingsModel.Key.fabDefaultActionName: .fab,
        AppSettingsModel.Key.fabItemsName: .fab,
        AppSettingsModel.Key.archivePresetsName: .presets,
        AppSettingsModel.Key.archivePresetSelectionName: .presets,
        AppSettingsModel.Key.compressPresetsName: .presets,
        AppSettingsModel.Key.compressPresetSelectionName: .presets,
        AppSettingsModel.Key.extractPresetsName: .presets,
        AppSettingsModel.Key.extractPresetSelectionName: .presets,

        AppSettingsModel.Key.exclusionName: .exclusions,
    ]

    private static let appKeyNames = AppSettingsModel.Key.allKeys
        .map(\.name)
        .filter { $0 != AppSettingsModel.Key.exclusionName }

    package static let descriptors: [PreferenceDescriptor] = (
        appKeyNames.map { ($0, Defaults.standard) }
            + Preferences.domains.flatMap { domain in
                domain.names.map { ($0, domain.suite) }
            },
    ).map { name, storage in
        PreferenceDescriptor(name: name, storage: storage, cloudGroup: cloudGroups[name])
    }

    package static let sharedKeyNames: [String] = descriptors
        .filter { $0.storage == .shared }
        .map(\.name)

    package static let standardKeyNames: [String] = descriptors
        .filter { $0.storage == .standard }
        .map(\.name)

    package static let cloudSyncedKeys: [CloudSyncedKey] = descriptors.compactMap { descriptor in
        descriptor.cloudGroup.map {
            CloudSyncedKey(name: descriptor.name, storage: descriptor.storage.storage, group: $0)
        }
    }
}

@MemberwiseInit
public struct WindowState: Equatable, Sendable {
    public var remembersFrame: Bool = true
    public var frameString: String?
    public var toolbarItemOrder: [String] = []
}

@MemberwiseInit
package struct CloudSyncPolicy: Codable, Equatable, Sendable {
    package var isEnabled: Bool = true
    package var disabledGroups: Set<CloudSyncGroup> = []

    package var enabledGroups: Set<CloudSyncGroup> {
        guard isEnabled else { return [] }

        return Set(CloudSyncGroup.allCases).subtracting(disabledGroups)
    }

    package subscript(group: CloudSyncGroup) -> Bool {
        get { !disabledGroups.contains(group) }
        set {
            if newValue {
                disabledGroups.remove(group)
            } else {
                disabledGroups.insert(group)
            }
        }
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled = "isEnabled"
    }

    private struct GroupKey: CodingKey {
        let stringValue: String

        init?(stringValue: String) {
            self.stringValue = stringValue
        }

        var intValue: Int? {
            nil
        }

        init?(intValue _: Int) {
            nil
        }
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try container.decode(Bool.self, forKey: .isEnabled)

        let groups = try decoder.container(keyedBy: GroupKey.self)
        for group in CloudSyncGroup.allCases {
            guard let key = GroupKey(stringValue: group.rawValue) else { continue }

            if try groups.decode(Bool.self, forKey: key) == false {
                disabledGroups.insert(group)
            }
        }
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(isEnabled, forKey: .isEnabled)

        var groups = encoder.container(keyedBy: GroupKey.self)
        for group in CloudSyncGroup.allCases {
            guard let key = GroupKey(stringValue: group.rawValue) else { continue }

            try groups.encode(self[group], forKey: key)
        }
    }
}
