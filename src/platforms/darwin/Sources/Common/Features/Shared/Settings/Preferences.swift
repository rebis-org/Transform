public import Backend
import Foundation
import Macros
import Observation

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
    package static let descriptors: [PreferenceDescriptor] =
        AppSettingsModel.Key.allKeys
            .filter { $0.name != AppSettingsModel.Key.exclusionName }
            .map { descriptor($0.name, in: .standard) }
            + Preferences.domains.flatMap { domain in
                domain.names.map { descriptor($0, in: domain.suite) }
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

    private static func descriptor(_ name: String, in storage: Defaults) -> PreferenceDescriptor {
        PreferenceDescriptor(name: name, storage: storage, cloudGroup: cloudGroups[name])
    }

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

@ObservablePreferenceDomain
@MainActor
public final class AppSettingsModel {
    @ObservationIgnored package var preferenceStores: PreferenceStores = .live

    public var revealInFinderAfterCompletion: Bool = Key.revealInFinderAfterCompletionKey.defaultValue
    @StorageKey(Key.archivePresets)
    public var archivePresets: [ArchivePreset] = Key.archivePresets.defaultValue
    public var archivePresetSelection: PresetSelectionPolicy = Key.archivePresetSelectionKey.defaultValue

    @StorageKey(Key.archiveMemory)
    public var archiveMemory: ArchiveSheetMemory = Key.archiveMemory.defaultValue

    @StorageKey(Key.compressPresets)
    public var compressPresets: [ArchivePreset] = Key.compressPresets.defaultValue
    public var compressPresetSelection: PresetSelectionPolicy = Key.compressPresetSelectionKey.defaultValue
    @StorageKey(Key.compressMemory)
    public var compressMemory: ArchiveSheetMemory = Key.compressMemory.defaultValue
    @StorageKey(Key.extractPresets)
    public var extractPresets: [ExtractPreset] = Key.extractPresets.defaultValue
    public var extractPresetSelection: PresetSelectionPolicy = Key.extractPresetSelectionKey.defaultValue
    @StorageKey(Key.extractMemory)
    public var extractMemory: ExtractSheetMemory = Key.extractMemory.defaultValue
    @StorageKey(Key.extractionResourceLimit)
    public var extractionResourceLimit: UInt64 = Key.extractionResourceLimit.defaultValue
    public var extractionResourceLimitEnabled: Bool = Key.extractionResourceLimitEnabledKey.defaultValue
    public var rememberRecentArchives: Bool = Key.rememberRecentArchivesKey.defaultValue
    @StorageKey(Key.searchTuning)
    public var searchTuning: SearchTuning = Key.searchTuning.defaultValue

    public var entryIndexBackend: EntryIndex.Backend {
        get {
            access(keyPath: \.entryIndexBackend)
            return Key.entryIndexBackendKey.value(in: preferenceStores.standard)
        }
        set {
            if Key.entryIndexBackendKey.update(newValue, in: preferenceStores.standard) {
                withMutation(keyPath: \.entryIndexBackend) {}
            }
            FireAndForget.run { await EntryIndex.Router.shared.select(newValue) }
        }
    }

    public var commandKeyScheme: CommandKeyScheme = Key.commandKeySchemeKey.defaultValue
    @StorageKey(Key.commandShortcuts)
    public var commandShortcuts: [String: String] = Key.commandShortcuts.defaultValue
    public var fabDefaultAction: FabAction = Key.fabDefaultActionKey.defaultValue
    @StorageKey(Key.fabItems)
    public var fabItems: [String] = Key.fabItems.defaultValue
    public var showsWorkbenchWindowAtLaunch: Bool = Key.showsWorkbenchWindowAtLaunchKey.defaultValue
    public var showsAllSettings: Bool = Key.showsAllSettingsKey.defaultValue

    public var inheritsQuarantine: Bool {
        get {
            access(keyPath: \.inheritsQuarantine)
            return SecurityPreferences.inheritsQuarantine(in: preferenceStores.shared)
        }
        set {
            guard SecurityPreferences.setInheritsQuarantine(newValue, in: preferenceStores.shared) else { return }

            withMutation(keyPath: \.inheritsQuarantine) {}
        }
    }

    public var exclusion: Exclusions.Preferences {
        get {
            access(keyPath: \.exclusion)
            return Key.exclusion.value(in: preferenceStores.shared)
        }
        set {
            if Key.exclusion.update(newValue, in: preferenceStores.shared) {
                withMutation(keyPath: \.exclusion) {}
            }
            applyExclusionRules(newValue)
        }
    }

    private func applyExclusionRules(_ preferences: Exclusions.Preferences) {
        FireAndForget.run { await EntryIndex.Router.shared.applyRules(preferences.effectiveFileTypeRules) }
    }

    @PreferenceObserved
    @StorageKey(Key.exclusionTokenPolicy)
    public var exclusionTokenPolicy: Exclusions.TokenPolicy

    @ObservationIgnored public var assistant: AssistantPreferences.Projection
    @ObservationIgnored public var lookExtension: LookExtensionPreferences.Projection
    @ObservationIgnored public var finderExtension: FinderExtensionPreferences.Projection
    @ObservationIgnored public var browserExtension: BrowserPreferences.Projection
    @ObservationIgnored public var security: SecurityPreferences.Projection
    @ObservationIgnored public var tunables: TunablePreferences.Projection
    @ObservationIgnored public var execution: StdKitExecutionPreferences.Projection
    @ObservationIgnored public var log: LogPreferences.Projection
    @ObservationIgnored public var diagnostics: DiagnosticsPreferences.Projection
    @ObservationIgnored public var progress: TaskProgressPreferences.Projection
    @ObservationIgnored public var tasks: TaskLifecyclePreferences.Projection
    @ObservationIgnored public var extraction: ExtractionPreferences.Projection
    @ObservationIgnored public var cache: CachePreferences.Projection
    @ObservationIgnored public var notifications: NotificationPreferences.Projection
    @ObservationIgnored public var mods: ModsPreferences.Projection

    public var window: WindowState {
        get {
            access(keyPath: \.window)
            return WindowState(
                remembersFrame: Key.rememberMainWindowFrameKey.value(in: preferenceStores.standard),
                frameString: Key.mainWindowFrameString.value(in: preferenceStores.standard),
                toolbarItemOrder: Key.toolbarItemOrder.value(in: preferenceStores.standard),
            )
        }
        set {
            var wrote = Key.rememberMainWindowFrameKey.update(newValue.remembersFrame, in: preferenceStores.standard)
            wrote = Key.mainWindowFrameString.update(newValue.frameString, in: preferenceStores.standard) || wrote
            wrote = Key.toolbarItemOrder.update(newValue.toolbarItemOrder, in: preferenceStores.standard) || wrote
            if wrote {
                withMutation(keyPath: \.window) {}
            }
        }
    }

    public var appLanguage: Language {
        get {
            access(keyPath: \.appLanguage)
            return Key.appLanguageKey.value(in: preferenceStores.standard)
        }
        set {
            if Key.appLanguageKey.update(newValue, in: preferenceStores.standard) {
                writeAppleLanguages(newValue)
                withMutation(keyPath: \.appLanguage) {}
            }

            Language.activate(newValue.locale)
        }
    }

    package var cloudSyncPolicy: CloudSyncPolicy {
        get {
            access(keyPath: \.cloudSyncPolicy)
            return Key.cloudSyncPolicy.value(in: preferenceStores.standard)
        }
        set {
            guard Key.cloudSyncPolicy.update(newValue, in: preferenceStores.standard) else { return }

            withMutation(keyPath: \.cloudSyncPolicy) {}
            CloudSync.apply(enabledGroups: newValue.enabledGroups)
        }
    }

    public var archivePresetWorkspace: ArchivePresetWorkspace {
        ArchivePresetWorkspace(
            storage: PresetStorage(
                readPresets: { self.archivePresets },
                writePresets: { self.archivePresets = $0 },
                readMemory: { self.archiveMemory },
                writeMemory: { self.archiveMemory = $0 },
            ),
            pinnedDefaultID: archivePresetSelection == .specific
                ? archivePresets.first(where: \.isDefault)?.id
                : nil,
        )
    }

    public var compressPresetWorkspace: ArchivePresetWorkspace {
        ArchivePresetWorkspace(
            storage: PresetStorage(
                readPresets: { self.compressPresets },
                writePresets: { self.compressPresets = $0 },
                readMemory: { self.compressMemory },
                writeMemory: { self.compressMemory = $0 },
            ),
            pinnedDefaultID: compressPresetSelection == .specific
                ? compressPresets.first(where: \.isDefault)?.id
                : nil,
        )
    }

    public var extractPresetWorkspace: ExtractPresetWorkspace {
        ExtractPresetWorkspace(
            storage: PresetStorage(
                readPresets: { self.extractPresets },
                writePresets: { self.extractPresets = $0 },
                readMemory: { self.extractMemory },
                writeMemory: { self.extractMemory = $0 },
            ),
            pinnedDefaultID: extractPresetSelection == .specific
                ? extractPresets.first(where: \.isDefault)?.id
                : nil,
        )
    }

    public var defaultArchivePreset: ArchivePreset? {
        archivePresetWorkspace.storage.defaultPreset
    }

    public func presetsArchive(_ presets: [ArchivePreset]) {
        archivePresetWorkspace.storage.save(presets)
    }

    public func presetsExtract(_ presets: [ExtractPreset]) {
        extractPresetWorkspace.storage.save(presets)
    }

    public func appending(_ preset: ArchivePreset) {
        archivePresetWorkspace.storage.append(preset)
    }

    public func archiveSelectionPolicy(_ policy: PresetSelectionPolicy) {
        archivePresetSelection = policy
    }

    public func compressSelectionPolicy(_ policy: PresetSelectionPolicy) {
        compressPresetSelection = policy
    }

    public func extractSelectionPolicy(_ policy: PresetSelectionPolicy) {
        extractPresetSelection = policy
    }

    public var visibleFabItems: [String] {
        let items = FabAction.sanitize(fabItems)
        return items.isEmpty ? [fabDefaultAction.rawValue] : items
    }

    @ObservationIgnored private var monitors: [ExternalChangeMonitor] = []

    @ObservationIgnored private var isResetting: Bool = false

    package init(stores: PreferenceStores = .live) {
        preferenceStores = stores

        assistant = AssistantPreferences.Projection(storage: stores.shared, ignoreExternalChanges: true)
        lookExtension = LookExtensionPreferences.Projection(storage: stores.shared, ignoreExternalChanges: true)
        finderExtension = FinderExtensionPreferences.Projection(storage: stores.shared, ignoreExternalChanges: true)
        browserExtension = BrowserPreferences.Projection(storage: stores.shared, ignoreExternalChanges: true)
        security = SecurityPreferences.Projection(storage: stores.shared, ignoreExternalChanges: true)
        tunables = TunablePreferences.Projection(storage: stores.shared, ignoreExternalChanges: true)
        execution = StdKitExecutionPreferences.Projection(storage: stores.shared, ignoreExternalChanges: true)
        log = LogPreferences.Projection(storage: stores.shared, ignoreExternalChanges: true)
        diagnostics = DiagnosticsPreferences.Projection(storage: stores.shared, ignoreExternalChanges: true)
        progress = TaskProgressPreferences.Projection(storage: stores.standard, ignoreExternalChanges: true)
        tasks = TaskLifecyclePreferences.Projection(storage: stores.standard, ignoreExternalChanges: true)
        extraction = ExtractionPreferences.Projection(storage: stores.standard, ignoreExternalChanges: true)
        cache = CachePreferences.Projection(storage: stores.standard, ignoreExternalChanges: true)
        notifications = NotificationPreferences.Projection(storage: stores.standard, ignoreExternalChanges: true)
        mods = ModsPreferences.Projection(storage: stores.standard, ignoreExternalChanges: true)
        monitors = [
            ExternalChangeMonitor(
                storage: stores.standard,
                keys: Self.standardMonitoredKeyNames,
            ) { [weak self] names in
                self?.invalidate(names)
            },
            ExternalChangeMonitor(
                storage: stores.shared,
                keys: Self.sharedMonitoredKeyNames,
                doorbells: [
                    .lookExtension,
                    .finderExtension,
                    .browserExtension,
                    .tunables,
                    .log,
                    .diagnostics,
                    .security,

                    .stdKitExecution,
                ],
            ) { [weak self] names in
                self?.invalidate(names)
            },
        ]

        writeAppleLanguages(appLanguage)
    }

    public func teardown() {
        for monitor in monitors {
            monitor.invalidate()
        }
        monitors.removeAll()
    }

    public func refreshFromCloud() {
        CloudSync.refreshFromCloud()
    }

    public func reset() {
        isResetting = true
        defer { isResetting = false }

        CloudSync.publishReset()
        Self.resetStoredValues(in: preferenceStores)

        for monitor in monitors {
            monitor.refresh()
        }
        invalidateAllObservations()
        Language.activate(appLanguage.locale)

        CloudSync.apply(enabledGroups: cloudSyncPolicy.enabledGroups)

        Logs.emit(
            "preferences.restored",
            category: .app,
            level: .notice,
            fields: ["count": .integer(Int64(Key.allKeys.count))],
        )
    }

    private func invalidate(_ names: [String]) {
        guard !isResetting else { return }

        for name in names {
            if _invalidate(name) { continue }

            if invalidateCustom(name) { continue }
            _ = invalidateProjection(name)
        }
    }

    private func invalidateProjection(_ keyName: String) -> Bool {
        projections.contains { $0.invalidate(keyName) }
    }

    private var projections: [any PreferenceProjection] {
        [
            assistant,
            lookExtension,
            finderExtension,
            browserExtension,
            security,
            tunables,
            execution,
            log,
            diagnostics,
            progress,
            tasks,
            extraction,
            cache,
            notifications,
            mods,
        ]
    }

    private static var customObservations: [(keys: [String], invalidate: @MainActor (AppSettingsModel) -> Void)] {
        [
            ([SecurityPreferences.Key.inheritsQuarantineName], { $0.withMutation(keyPath: \.inheritsQuarantine) {} }),

            ([Key.exclusionName], {
                $0.withMutation(keyPath: \.exclusion) {}
                $0.applyExclusionRules($0.exclusion)
            }),

            ([Key.entryIndexBackendName], { model in
                let backend = model.entryIndexBackend
                model.withMutation(keyPath: \.entryIndexBackend) {}
                FireAndForget.run { await EntryIndex.Router.shared.select(backend) }
            }),
            ([Key.exclusionTokenPolicyName], { $0.withMutation(keyPath: \.exclusionTokenPolicy) {} }),
            (
                [Key.mainWindowFrameStringName, Key.rememberMainWindowFrameName, Key.toolbarItemOrderName],
                { $0.withMutation(keyPath: \.window) {} },
            ),
            ([Key.appLanguageName], { $0.externalLanguageChange() }),
            ([Key.cloudSyncPolicyName], { $0.externalCloudPolicyChange() }),
        ]
    }

    private func invalidateCustom(_ keyName: String) -> Bool {
        guard let row = Self.customObservations.first(where: { $0.keys.contains(keyName) }) else {
            return false
        }

        row.invalidate(self)
        return true
    }

    private func invalidateAllObservations() {
        for row in Self._generatedObservations {
            row.invalidate(self)
        }
        for row in Self.customObservations {
            row.invalidate(self)
        }
        for projection in projections {
            projection.invalidateAll()
        }
    }

    private func externalCloudPolicyChange() {
        CloudSync.apply(enabledGroups: cloudSyncPolicy.enabledGroups)
        withMutation(keyPath: \.cloudSyncPolicy) {}
    }

    private func externalLanguageChange() {
        let language = appLanguage
        writeAppleLanguages(language)
        Language.activate(language.locale)
        withMutation(keyPath: \.appLanguage) {}
    }

    private func writeAppleLanguages(_ language: Language) {
        let standard = preferenceStores.standard
        standard.set(
            .array(language.appleLanguagesValue.map(PreferenceValue.string)),
            forKey: Self.appleLanguagesKey,
        )
    }

    public static let sharedKeyNames: [String] = PreferenceCatalog.sharedKeyNames

    public static let standardKeyNames: [String] = PreferenceCatalog.standardKeyNames

    public static let windowKeyNames: [String] = Key.windowKeyNames
    public static let behaviorKeyNames: [String] = Key.behaviorKeyNames
    public static let languageKeyNames: [String] = Key.languageKeyNames
    public static let securityKeyNames: [String] = SecurityPreferences.Key.securityKeyNames
    public static let planningKeyNames: [String] = Key.planningKeyNames
    public static let fabKeyNames: [String] = Key.fabKeyNames

    public static let appleLanguagesKey = "AppleLanguages"

    package static let cloudSyncedKeys: [CloudSyncedKey] = PreferenceCatalog.cloudSyncedKeys

    public static func registerDefaults() {
        Preferences.registerSharedDefaults()
        Preferences.registerStandardDomainDefaults()
        for key in Key.allKeys {
            key.registerDefault(in: .standard)
        }
        BundledDefaults.register(
            plistName: "Defaults-standard.plist",
            in: .standard,
            keys: Key.allKeys + Preferences.standardKeys,
        )
        CloudSync.start(
            keys: cloudSyncedKeys,
            enabledGroups: Key.cloudSyncPolicy.value(in: .standard).enabledGroups,
        )
    }

    private static func resetStoredValues(in stores: PreferenceStores) {
        for name in standardKeyNames {
            stores.standard.removeObject(forKey: name)
        }

        for name in sharedKeyNames {
            stores.shared.removeObject(forKey: name)
        }
        Notices.post(.defaultsValuesRemoved)

        stores.standard.removeObject(forKey: appleLanguagesKey)
    }

    public func isForced(_ key: String, in domain: Defaults = .shared) -> Bool {
        domain.storage.isForced(forKey: key)
    }

    private static var standardMonitoredKeyNames: [String] {
        PreferenceCatalog.standardKeyNames
    }

    private static var sharedMonitoredKeyNames: [String] {
        PreferenceCatalog.sharedKeyNames
    }

    @PreferenceKeys(namePrefix: "appSettings-")
    package enum Key {
        @PreferenceGroup("behavior")
        static let revealInFinderAfterCompletion: Bool = false

        private static func presetKey<Preset: OperationPreset & Codable>(name: String) -> PreferenceKey<[Preset]> {
            PreferenceKey<[Preset]>(
                name: name,
                default: [],
                read: { storage, key in
                    guard let data = storage.object(forKey: key)?.dataValue,
                          let presets = try? JSONDecoder().decode([Preset].self, from: data)
                    else { return nil }

                    return PresetCollection.normalized(presets)
                },
                write: { storage, key, presets in
                    guard let data = try? JSONEncoder().encode(PresetCollection.normalized(presets)) else { return }

                    storage.set(.data(data), forKey: key)
                },
                register: { storage, key, presets in
                    guard let data = try? JSONEncoder().encode(presets) else { return }

                    storage.register(defaults: [key: .data(data)])
                },
            )
        }

        static let archivePresets: PreferenceKey<[ArchivePreset]> = presetKey(name: "presets.archive")
        static let archivePresetSelection: PresetSelectionPolicy = .specific
        static let archiveMemory = PreferenceKey<ArchiveSheetMemory>(
            name: "presets.archiveSheet", codableDefault: ArchiveSheetMemory(),
        )
        static let compressPresets: PreferenceKey<[ArchivePreset]> = presetKey(name: "presets.compress")
        static let compressPresetSelection: PresetSelectionPolicy = .specific
        static let compressMemory = PreferenceKey<ArchiveSheetMemory>(
            name: "presets.compressSheet", codableDefault: ArchiveSheetMemory(),
        )
        static let extractPresets: PreferenceKey<[ExtractPreset]> = presetKey(name: "presets.extract")
        static let extractPresetSelection: PresetSelectionPolicy = .specific
        static let extractMemory = PreferenceKey<ExtractSheetMemory>(
            name: "presets.extractSheet", codableDefault: ExtractSheetMemory(),
        )
        @PreferenceGroup("planning")
        static let extractionResourceLimit = PreferenceKey<UInt64>(
            name: "extraction.resourceLimit", default: 0,
        )
        @PreferenceGroup("planning")
        static let extractionResourceLimitEnabled: Bool = false
        @PreferenceGroup("window")
        static let rememberMainWindowFrame: Bool = true
        @PreferenceGroup("window")
        static let mainWindowFrameString = PreferenceKey<String?>(
            name: "mainWindowFrameString",
        )
        @PreferenceGroup("window")
        static let showsWorkbenchWindowAtLaunch: Bool = true
        @PreferenceGroup("language")
        static let appLanguage: Language = .recommended

        @PreferenceGroup("cloudSync")
        static let cloudSyncPolicy = PreferenceKey<CloudSyncPolicy>(
            name: "cloudSyncPolicy", codableDefault: CloudSyncPolicy(),
        )
        @PreferenceGroup("scope")
        static let showsAllSettings: Bool = false
        static let commandKeyScheme: CommandKeyScheme = .finder
        static let commandShortcuts = PreferenceKey<[String: String]>(
            name: "commandShortcuts", codableDefault: [:],
        )
        static let toolbarItemOrder = PreferenceKey<[String]>(
            name: "toolbarItemOrder", codableDefault: [],
        )
        @PreferenceGroup("fab")
        static let fabDefaultAction: FabAction = .archive
        @PreferenceGroup("fab")
        static let fabItems = PreferenceKey<[String]>(
            name: "fabItems", codableDefault: FabAction.orderedDefaults,
        )
        static let exclusion = PreferenceKey<Exclusions.Preferences>(
            name: "exclusion", codableDefault: Exclusions.Preferences(),
        )

        static let exclusionTokenPolicy = PreferenceKey<Exclusions.TokenPolicy>(
            name: "exclusion.tokenPolicy", codableDefault: Exclusions.TokenPolicy(),
        )
        @PreferenceGroup("behavior")
        static let rememberRecentArchives: Bool = true
        static let searchTuning = PreferenceKey<SearchTuning>(
            name: "searchTuning", codableDefault: SearchTuning(),
        )

        static let entryIndexBackend: EntryIndex.Backend = .database

        package static let appIconChoice = PreferenceKey<String>(
            name: "appIcon.choice", default: "",
        )
        package static let appIconSelection = PreferenceKey<String?>(
            name: "appIcon.selectedCustom",
        )
    }
}
