public import Foundation
@unsafe @preconcurrency import Darwin
import Library
import Macros
@_exported import Observation
import Substrate

package protocol SharedPreferencesDomain: Sendable {
    init()

    static var sync: [PreferenceSync<Self>] { get }

    func write(to storage: PreferenceStorage)
}

extension SharedPreferencesDomain {
    package static var shared: Self {
        Self(storage: .sharedSuite)
    }

    package init(storage: PreferenceStorage) {
        self.init()
        for field in Self.sync { field.pull(storage, &self) }
    }

    package func write(to storage: PreferenceStorage) {
        for field in Self.sync {
            _ = field.push(self, storage)
        }
    }
}

@MainActor
public protocol PreferenceProjection: AnyObject {
    @discardableResult
    func invalidate(_ keyName: String) -> Bool

    func invalidateAll()
}

package struct PreferenceDomainDescriptor: Sendable {
    package let suite: Defaults
    package let keys: [any SharedPreferenceKey]

    package var names: [String] {
        keys.map(\.name)
    }
}

extension ClosedRange where Bound: Comparable {
    func clamping(_ value: Bound) -> Bound {
        Swift.min(Swift.max(value, lowerBound), upperBound)
    }
}

extension PreferenceCodec where Value: PreferenceScalar & Comparable {
    package static func clamped(in range: ClosedRange<Value>) -> Self {
        Self(
            read: { storage, name in
                storage.object(forKey: name).flatMap(Value.init(preferenceValue:)).map(range.clamping)
            },
            write: { storage, name, value in
                storage.set(range.clamping(value).preferenceValue, forKey: name)
            },
            register: { storage, name, value in
                storage.register(defaults: [name: range.clamping(value).preferenceValue])
            },
            bundled: { $0 },
        )
    }
}

extension PreferenceKey where Value: PreferenceScalar & Comparable {
    package init(name: String, default defaultValue: Value, in range: ClosedRange<Value>) {
        self.init(
            name: name,
            default: range.clamping(defaultValue),
            codec: .clamped(in: range),
        )
    }
}

public enum Preferences {
    package static let domains: [PreferenceDomainDescriptor] = [
        LogPreferences.descriptor,
        LookExtensionPreferences.descriptor,
        FinderExtensionPreferences.descriptor,
        BrowserPreferences.descriptor,
        DiagnosticsPreferences.descriptor,
        StdKitExecutionPreferences.descriptor,
        TunablePreferences.descriptor,
        AssistantPreferences.descriptor,
        SecurityPreferences.descriptor,
        TaskProgressPreferences.descriptor,
        TaskLifecyclePreferences.descriptor,
        ExtractionPreferences.descriptor,
        CachePreferences.descriptor,
        NotificationPreferences.descriptor,
        ModsPreferences.descriptor,
    ]

    private static let sharedDomains = domains.filter { $0.suite == .shared }
    private static let standardDomains = domains.filter { $0.suite == .standard }

    package static var standardKeys: [any SharedPreferenceKey] {
        standardDomains.flatMap(\.keys)
    }

    private static var sharedKeys: [any SharedPreferenceKey] {
        sharedDomains.flatMap(\.keys)
    }

    public static func registerStandardDomainDefaults() {
        register(standardKeys, in: .standard)
    }

    public static func registerSharedDefaults() {
        let keys = sharedKeys
        register(keys, in: .shared)
        BundledDefaults.register(
            plistName: "Defaults-shared.plist",
            in: .shared,
            keys: keys,
        )
    }

    private static func register(_ keys: [any SharedPreferenceKey], in domain: Defaults) {
        for key in keys {
            key.registerDefault(in: domain)
        }
    }
}

@MemberwiseInit
public struct SearchTuning: Equatable, Sendable, Codable {
    public var depth: SearchDepthWeight = .moderate
    public var typos: SearchTypoTolerance = .standard
    public var strictness: SearchStrictness = .standard
    public var emphasis: SearchEmphasis = .balanced

    public static let standard = Self()
}

public enum SearchDepthWeight: String, Codable, CaseIterable, Sendable {
    case ignore = "ignore"
    case slight = "slight"
    case moderate = "moderate"
    case strong = "strong"

    public var coefficient: Double {
        switch self {
        case .ignore:
            0

        case .slight:
            0.01

        case .moderate:
            0.02

        case .strong:
            0.05
        }
    }
}

public enum SearchTypoTolerance: String, Codable, CaseIterable, Sendable {
    case literal = "literal"
    case one = "one"
    case standard = "standard"
    case wide = "wide"

    public var edits: Int {
        switch self {
        case .literal:
            0

        case .one:
            1

        case .standard:
            2

        case .wide:
            3
        }
    }

    public var longQueryEdits: Int { if edits == 0 { 0 } else { 3 } }
}

public enum SearchStrictness: String, Codable, CaseIterable, Sendable {
    case lenient = "lenient"
    case standard = "standard"
    case strict = "strict"

    public var minScore: Double {
        switch self {
        case .lenient:
            0.25

        case .standard:
            0.34

        case .strict:
            0.5
        }
    }
}

public enum SearchEmphasis: String, Codable, CaseIterable, Sendable {
    case wordBoundary = "wordBoundary"
    case balanced = "balanced"
    case contiguous = "contiguous"
    case early = "early"

    public var wordBoundaryBonus: Double {
        switch self {
        case .wordBoundary:
            0.15

        case .balanced:
            0.1

        case .contiguous:
            0.08

        case .early:
            0.08
        }
    }

    public var consecutiveBonus: Double {
        switch self {
        case .wordBoundary:
            0.05

        case .balanced:
            0.05

        case .contiguous:
            0.1

        case .early:
            0.05
        }
    }

    public var firstMatchBonus: Double {
        switch self {
        case .wordBoundary:
            0.15

        case .balanced:
            0.15

        case .contiguous:
            0.1

        case .early:
            0.25
        }
    }
}

public enum BrowserViewMode: String, Codable, CaseIterable, Sendable {
    case list = "list"
    case icon = "icon"
    case outline = "outline"
    case column = "column"
}

public enum BrowserSearchMatchMode: String, Codable, CaseIterable, Sendable {
    case automatic = "automatic"
    case contains = "contains"
    case fuzzy = "fuzzy"
}

public enum EntrySearchScope: String, Codable, CaseIterable, Sendable {
    case allIndexed = "all"
    case recentsOnly = "recents"
}

@PreferenceDomain(projection: true)
public struct BrowserPreferences: Equatable, Sendable, SharedPreferencesDomain {
    public init() {}

    public static let previewPaneWidthRange: ClosedRange<Double> = 240 ... 560

    public static func clampedPreviewPaneWidth(_ width: Double) -> Double {
        previewPaneWidthRange.clamping(width)
    }

    @PreferenceKeys(namePrefix: "browserExtension-")
    public enum Key {
        static let showsHiddenFiles: Bool = false

        static let showsPreviewPane: Bool = false

        static let previewPaneWidth = PreferenceKey<Double>(
            name: "browserExtension-previewPaneWidth",
            default: 320,
            in: BrowserPreferences.previewPaneWidthRange,
        )
        static let showsNameColumn: Bool = true
        static let showsSizeColumn: Bool = true
        static let showsKindColumn: Bool = true
        static let showsModifiedColumn: Bool = true
        static let showsCompressedColumn: Bool = false
        static let hiddenItemDimmingOpacity: Double = 0.7
        static let allowsMultipleSelection: Bool = false
        static let groupsDirectoriesFirst: Bool = true
        static let searchMatcher: BrowserSearchMatchMode = .automatic
        static let entrySearchScope: EntrySearchScope = .allIndexed
        static let columnViewMinColumnWidth: Double = 160
        static let outlineIndentationPerLevel: Double = 16
        static let iconSize: Double = 64
        static let defaultExpansionDepth: Int = 1
        static let usesCurrentViewAsDefault: Bool = false
        static let columnWidths = PreferenceKey<[String: Double]>(
            name: "browserExtension-columnWidths", codableDefault: [:],
        )
        static let defaultViewMode = PreferenceKey<BrowserViewMode>(name: "browserExtension-defaultViewMode", default: .list)
        static let defaultSortKey = PreferenceKey<Sort.Key>(name: "browserExtension-defaultSortKey", default: .name)
        static let defaultSortAscending = PreferenceKey<Bool>(name: "browserExtension-defaultSortAscending", default: true)
    }
}

extension BrowserPreferences {
    package static let descriptor = PreferenceDomainDescriptor(suite: .shared, keys: Key.allKeys)
}

@PreferenceDomain(projection: true)
public struct CachePreferences: Equatable, Sendable, SharedPreferencesDomain {
    public init() {}

    @PreferenceKeys(namePrefix: "cache.")
    public enum Key {
        static let automaticCleanupEnabled: Bool = false

        static let maxAgeDays = PreferenceKey<Int>(
            name: "cache.cleanupMaxAgeDays",
            default: Cache.defaultAgeDays,
            in: Cache.minimumAgeDays ... Cache.maximumAgeDays,
        )
    }
}

extension CachePreferences {
    package static let descriptor = PreferenceDomainDescriptor(suite: .standard, keys: Key.allKeys)
}

public enum AssistantSource: String, Codable, Sendable, CaseIterable {
    case system = "system"

    case custom = "custom"
}

public enum AssistantContextTrim: String, Codable, Sendable, CaseIterable {
    case dropOldest = "dropOldest"

    case summarize = "summarize"
}

@PreferenceDomain(projection: true)
public struct AssistantPreferences: Equatable, Sendable, SharedPreferencesDomain {
    public init() {}

    @PreferenceKeys(namePrefix: "assistant-")
    public enum Key {
        static let enabled = PreferenceKey<Bool>(
            name: "assistant-enabled", default: false,
        )
        static let source = PreferenceKey<AssistantSource>(
            name: "assistant-source", default: .system,
        )
        static let endpointURL = PreferenceKey<String>(
            name: "assistant-endpointURL", default: "",
        )
        static let model = PreferenceKey<String>(
            name: "assistant-model", default: "",
        )
        static let contextTrim = PreferenceKey<AssistantContextTrim>(
            name: "assistant-contextTrim", default: .dropOldest,
        )
    }
}

extension AssistantPreferences {
    package static let descriptor = PreferenceDomainDescriptor(suite: .shared, keys: Key.allKeys)
}

@PreferenceDomain(projection: true)
public struct DiagnosticsPreferences: Equatable, Sendable, SharedPreferencesDomain {
    public init() {}

    public static let logExportWindowHoursRange: ClosedRange<Int> = 1 ... 720

    public static func clampedLogExportWindowHours(_ hours: Int) -> Int {
        logExportWindowHoursRange.clamping(hours)
    }

    @PreferenceKeys(namePrefix: "diagnostics-")
    public enum Key {
        static let collectCrashReports = PreferenceKey<Bool>(
            name: "diagnostics-collectCrashReports", default: false,
        )
        static let includeLogsInExport = PreferenceKey<Bool>(
            name: "diagnostics-includeLogsInExport", default: true,
        )

        static let logExportWindowHours = PreferenceKey<Int>(
            name: "diagnostics-logExportWindowHours",
            default: 24,
            in: DiagnosticsPreferences.logExportWindowHoursRange,
        )
        static let logExportMaxSizeBytes = PreferenceKey<UInt64>(
            name: "diagnostics-logExportMaxSizeBytes", default: 50 << 20,
        )
    }
}

extension DiagnosticsPreferences {
    package static let descriptor = PreferenceDomainDescriptor(suite: .shared, keys: Key.allKeys)
}

public enum StdKitSymlinkPolicy: String, Codable, CaseIterable, Sendable {
    case reject = "reject"
    case skip = "skip"
    case archiveAsFile = "archiveAsFile"
}

public enum StdKitPackageDescendantsPolicy: String, Codable, CaseIterable, Sendable {
    case skip = "skip"
    case include = "include"
}

public enum StdKitDuplicateNaming: String, Codable, CaseIterable, Sendable {
    case appendCounter = "appendCounter"
    case replace = "replace"
}

public enum StdKitTransport: String, Codable, CaseIterable, Sendable {
    case envelope = "envelope"
    case session = "session"
    case stream = "stream"
}

public enum StdKitProvider: UInt64, CaseIterable, Sendable {
    case onprem = 0
    case offprem = 1
    case vendor = 2
    case system = 3

    public var isAvailable: Bool {
        stdk_bridge_available(UInt32(rawValue)) != 0
    }

    public static var availableCases: [Self] {
        allCases.filter(\.isAvailable)
    }
}

@PreferenceDomain(projection: true)
public struct StdKitExecutionPreferences: Equatable, Sendable, SharedPreferencesDomain {
    public init() {}

    public static let workerStackBytesRange: ClosedRange<UInt64> = 16 << 20 ... 1 << 30

    public static func clampedWorkerStackBytes(_ bytes: UInt64) -> UInt64 {
        workerStackBytesRange.clamping(bytes) & ~UInt64(vm_page_size - 1)
    }

    public static let workerCountRange: ClosedRange<Int> = 1 ... 64

    public static func clampedWorkerCount(_ count: Int) -> Int {
        workerCountRange.clamping(count)
    }

    public static let entryReadConcurrencyRange: ClosedRange<Int> = 0 ... 64

    public static func clampedEntryReadConcurrency(_ count: Int) -> Int {
        entryReadConcurrencyRange.clamping(count)
    }

    public var effectiveMaxOutputAllocation: UInt64 {
        if maxOutputAllocation == 0 { .max } else { maxOutputAllocation }
    }

    public static var providerRuntimeKeyNames: [String] { Key.providerRuntimeKeyNames }

    public static var providerRequestMaxAge: Double { Key.providerRequestMaxAge.value(in: .shared) }
    public static var maxConcurrentProviderLoads: Int { Key.maxConcurrentProviderLoads.value(in: .shared) }
    public static var providerMaxCachedArchiveSize: UInt64 { Key.providerMaxCachedArchiveSize.value(in: .shared) }

    public static func setProviderRequestMaxAge(_ value: Double) { Key.providerRequestMaxAge.update(value, in: .shared) }
    public static func restoreProviderRuntimeDefaults() {
        Defaults.shared.removeValues(forKeyNames: providerRuntimeKeyNames)
    }

    @PreferenceKeys(namePrefix: "stdKitExecution-")
    public enum Key {
        static let transport: StdKitTransport = .envelope
        static let deliveryMode: UInt64 = 0
        static let resourceCapabilities: UInt64 = 0
        static let maxOutputAllocation: UInt64 = 1 << 30
        static let maxArchiveInputBytes: UInt64 = 4 << 30
        static let workspaceInitialBytes: UInt64 = 4 << 20
        static let workspaceMaxGrowthRounds: Int = 3
        static let workerCount = PreferenceKey<Int>(
            name: "stdKitExecution-workerCount",
            default: 4,
            in: StdKitExecutionPreferences.workerCountRange,
        )
        static let workerStackBytes: UInt64 = 64 << 20

        static let parallelEntryReads: Bool = false
        static let entryReadConcurrency = PreferenceKey<Int>(
            name: "stdKitExecution-entryReadConcurrency",
            default: 0,
            in: StdKitExecutionPreferences.entryReadConcurrencyRange,
        )
        static let progressMinIntervalMilliseconds: Int = 250
        static let progressMinBytesDelta: Int = 1 << 20
        static let throughputSampleWindow: Int = 10
        static let throughputMaxSamples: Int = 200

        static let provider: UInt64 = 0
        @PreferenceGroup("providerRuntime")
        static let maxConcurrentProviderLoads = PreferenceKey<Int>(name: "stdKitExecution-maxConcurrentProviderLoads", default: 32)
        @PreferenceGroup("providerRuntime")
        static let providerRequestMaxAge = PreferenceKey<Double>(name: "stdKitExecution-providerRequestMaxAge", default: 15 * 60)
        @PreferenceGroup("providerRuntime")
        static let providerMaxCachedArchiveSize = PreferenceKey<UInt64>(name: "stdKitExecution-providerMaxCachedArchiveSize", default: 0)
        static let extractFileMode: UInt32 = 0o644
        static let extractDirectoryMode: UInt32 = 0o755
        static let symlinkPolicy: StdKitSymlinkPolicy = .reject
        static let packageDescendantsPolicy: StdKitPackageDescendantsPolicy = .skip
        static let duplicateNaming: StdKitDuplicateNaming = .appendCounter
    }
}

extension StdKitExecutionPreferences {
    package static let descriptor = PreferenceDomainDescriptor(suite: .shared, keys: Key.allKeys)
}

public enum OpenAfterExtractionBehavior: String, Equatable, Sendable, CaseIterable {
    case doNothing = "none"
    case reveal = "reveal"
    case open = "open"
}

@PreferenceDomain(projection: true)
public struct ExtractionPreferences: Equatable, Sendable, SharedPreferencesDomain {
    public init() {}

    @PreferenceKeys(namePrefix: "extraction.")
    public enum Key {
        @PreferenceGroup("afterExtraction")
        static let movesArchiveToTrashAfterExtraction: Bool = false
        @PreferenceGroup("afterExtraction")
        static let openAfterExtractionBehavior: OpenAfterExtractionBehavior = .doNothing
        @PreferenceGroup("afterExtraction")
        static let openAfterExtractionDelay: Double = 0
        @PreferenceGroup("workingDirectory")
        static let temporaryDirectoryPolicy: Temporary.Directory = .systemDefault
    }
}

extension ExtractionPreferences {
    package static let descriptor = PreferenceDomainDescriptor(suite: .standard, keys: Key.allKeys)
}

public enum ArchiveNameFormat: String, Codable, CaseIterable, Sendable {
    case source = "source"
    case sourceDated = "sourceDated"

    private static let stamp = Date.VerbatimFormatStyle(
        format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits)",
        locale: Locale(identifier: "en_US_POSIX"),
        timeZone: .current,
        calendar: Calendar(identifier: .gregorian),
    )

    public func name(_ base: String, at date: Date = Date()) -> String {
        guard self == .sourceDated else { return base }

        return "\(base) \(date.formatted(Self.stamp))"
    }
}

@PreferenceDomain(projection: true)
public struct FinderExtensionPreferences: Equatable, Sendable, SharedPreferencesDomain {
    public init() {}

    @PreferenceKeys(namePrefix: "finderExtension-")
    public enum Key {
        @PreferenceGroup("finder")
        static let showsOpenItem: Bool = true

        @PreferenceGroup("commands")
        static let hiddenCommands = PreferenceKey<[String]>(
            name: "finderExtension-hiddenCommands", codableDefault: [],
        )
        @PreferenceGroup("finder")
        static let archiveNameFormat: ArchiveNameFormat = .source
        @PreferenceGroup("finder")
        static let monitoredDirectories = PreferenceKey<[String]>(
            name: "finderExtension-monitoredDirectories", codableDefault: [],
        )
    }
}

extension FinderExtensionPreferences {
    package static let descriptor = PreferenceDomainDescriptor(suite: .shared, keys: Key.allKeys)

    public func shows(_ row: ActionMenuRow) -> Bool {
        !hiddenCommands.contains(row.message)
    }
}

extension FinderExtensionPreferences.Projection {
    public func shows(_ row: ActionMenuRow) -> Bool {
        !hiddenCommands.contains(row.message)
    }

    public func setShows(_ shows: Bool, for row: ActionMenuRow) {
        if shows {
            hiddenCommands.removeAll { $0 == row.message }
        } else if !hiddenCommands.contains(row.message) {
            hiddenCommands.append(row.message)
        }
    }

    public func removeMonitoredDirectory(at index: Int) {
        guard monitoredDirectories.indices.contains(index) else { return }

        monitoredDirectories.remove(at: index)
    }
}

@PreferenceDomain(projection: true)
public struct LogPreferences: Equatable, Sendable, SharedPreferencesDomain {
    public init() {}

    @PreferenceKeys(namePrefix: "log-")
    public enum Key {
        static let minimumLevel: Level = .info
    }
}

extension LogPreferences {
    package static let descriptor = PreferenceDomainDescriptor(suite: .shared, keys: Key.allKeys)
}

@PreferenceDomain(projection: true)
public struct ModsPreferences: Equatable, Sendable, SharedPreferencesDomain {
    public init() {}

    @PreferenceKeys(namePrefix: "mods.")
    public enum Key {
        package static let limits = PreferenceKey<[String: Int]>(
            name: "mods.limits", codableDefault: [:],
        )

        package static let rootBookmark = PreferenceKey<Data?>(
            name: "mods.rootBookmark", codableDefault: nil,
        )

        static let transport: String = "service"
    }
}

extension ModsPreferences {
    package static let descriptor = PreferenceDomainDescriptor(suite: .standard, keys: Key.allKeys)
}

public enum LookExtensionViewMode: String, Codable, CaseIterable, Sendable {
    case hierarchy = "hierarchy"
    case flat = "flat"
}

public enum TimestampPrecision: String, Codable, CaseIterable, Sendable {
    case hidden = "none"
    case seconds = "seconds"
    case milliseconds = "milliseconds"
}

@PreferenceDomain(projection: true)
public struct LookExtensionPreferences: Equatable, Sendable, SharedPreferencesDomain {
    public static let maximumExpansionDepth = 8

    public static let expansionDepthRange: ClosedRange<Int> = 0 ... maximumExpansionDepth

    public init() {}

    @PreferenceKeys(namePrefix: "lookExtension-")
    public enum Key {
        static let viewMode: LookExtensionViewMode = .hierarchy
        static let showsUnarchiveButton: Bool = true
        static let showsUnarchiveSelectedButton: Bool = true
        static let showsHiddenFiles: Bool = false

        static let expansionDepth = PreferenceKey<Int>(
            name: "lookExtension-expansionDepth",
            default: 1,
            in: LookExtensionPreferences.expansionDepthRange,
        )
        static let allowsNestedArchiveDrillDown: Bool = true
        static let sortKey: Sort.Key = .name
        static let sortAscending: Bool = true
        static let timestampPrecision: TimestampPrecision = .hidden
        static let usesSystemTimestampFormat: Bool = true
        @PreferenceExcluded
        static let exclusion = PreferenceKey<Exclusions.Preferences>(
            name: "exclusion", codableDefault: Exclusions.Preferences(),
        )
        static let maxPreviewArchiveSize: UInt64 = 0
        static let previewLoadTimeoutSeconds: Double = 0
        static let drillDownFormats = PreferenceKey<[String]>(
            name: "lookExtension-drillDownFormats", codableDefault: ["tgz", "zip", "tar"],
        )
        static let columnWidths = PreferenceKey<[String: Double]>(
            name: "lookExtension-columnWidths", codableDefault: [:],
        )
    }
}

extension LookExtensionPreferences {
    package static let descriptor = PreferenceDomainDescriptor(suite: .shared, keys: Key.allKeys)

    package static func recordColumnWidths(_ widths: [String: Double]) {
        Key.columnWidths.update(widths, in: .sharedSuite)
    }
}

@PreferenceDomain(projection: true)
public struct NotificationPreferences: Equatable, Sendable, SharedPreferencesDomain {
    public init() {}

    @PreferenceKeys(namePrefix: "notifications.")
    public enum Key {
        static let sendCompletionNotifications: Bool = false
    }
}

extension NotificationPreferences {
    package static let descriptor = PreferenceDomainDescriptor(suite: .standard, keys: Key.allKeys)
}

public enum KeychainAccessibility: String, Codable, Sendable, CaseIterable {
    case afterFirstUnlock = "afterFirstUnlock"
    case whenUnlockedThisDeviceOnly = "whenUnlockedThisDeviceOnly"
}

@PreferenceDomain(projection: true)
public struct SecurityPreferences: Equatable, Sendable, SharedPreferencesDomain {
    public init() {}

    @PreferenceKeys(namePrefix: "security-")
    public enum Key {
        static let taskPasswords = PreferenceKey<KeychainAccessibility>(
            name: "security-taskPasswords", default: .afterFirstUnlock,
        )
        @PreferenceGroup("security")
        static let inheritsQuarantine = PreferenceKey<Bool>(name: "inheritsQuarantine", default: true)
        @PreferenceGroup("privacy")
        static let showsPrivacyOverlay = PreferenceKey<Bool>(
            name: "security-privacyOverlay", default: true,
        )
    }
}

extension SecurityPreferences {
    package static let descriptor = PreferenceDomainDescriptor(suite: .shared, keys: Key.allKeys)

    package static func inheritsQuarantine(in storage: PreferenceStorage = .sharedSuite) -> Bool {
        Key.inheritsQuarantine.value(in: storage)
    }

    @discardableResult
    package static func setInheritsQuarantine(
        _ value: Bool,
        in storage: PreferenceStorage = .sharedSuite,
    ) -> Bool {
        Key.inheritsQuarantine.update(value, in: storage)
    }
}

public enum SuspendedTaskCancelConfirmation: String, Equatable, Sendable, CaseIterable {
    case followRunning = "followRunning"

    case immediate = "immediate"
}

public enum SuspendedTaskRecovery: String, Equatable, Sendable, CaseIterable {
    case waitForClaim = "waitForClaim"

    case autoResume = "autoResume"
}

@PreferenceDomain(projection: true)
public struct TaskLifecyclePreferences: Equatable, Sendable, SharedPreferencesDomain {
    public init() {}

    @PreferenceKeys(namePrefix: "tasks.")
    public enum Key {
        static let suspendedCancelConfirmation: SuspendedTaskCancelConfirmation = .followRunning
        static let suspendedRecovery: SuspendedTaskRecovery = .waitForClaim
        static let showsCompletionFeedback: Bool = true
    }
}

extension TaskLifecyclePreferences {
    package static let descriptor = PreferenceDomainDescriptor(suite: .standard, keys: Key.allKeys)
}

@PreferenceDomain(projection: true)
public struct TaskProgressPreferences: Equatable, Sendable, SharedPreferencesDomain {
    public init() {}

    public static let sampleCountRange: ClosedRange<Int> = 10 ... 120

    public static func clampedSampleCount(_ count: Int) -> Int {
        sampleCountRange.clamping(count)
    }

    @PreferenceKeys(namePrefix: "progress.")
    public enum Key {
        static let showsHUD: Bool = true
        static let showsThroughputChart: Bool = true
        static let sampleCount = PreferenceKey<Int>(
            name: "progress.sampleCount",
            default: 60,
            in: TaskProgressPreferences.sampleCountRange,
        )
    }
}

extension TaskProgressPreferences {
    package static let descriptor = PreferenceDomainDescriptor(suite: .standard, keys: Key.allKeys)
}

@PreferenceDomain(projection: true)
public struct TunablePreferences: Equatable, Sendable, SharedPreferencesDomain {
    @PreferenceKeys(namePrefix: "tunables-")
    public enum Key {
        static let lookSelectedExtractionRetentionSeconds: Double = 86_400
        static let fileProviderTemporaryRetentionSeconds: Double = 600
        static let sheetHeightCap: Double = 0.85
        static let windowClampMinWidth: Double = 400
        static let windowClampMinHeight: Double = 300
        static let motionMicroDuration: Double = 0.12
        static let motionHighlightDuration: Double = 0.18
        static let motionStandardDuration: Double = 0.2
        static let motionPresentDuration: Double = 0.35
        static let motionPressDuration: Double = 0.3
        static let motionPressScale: Double = 0.97
        static let motionModalShadowRadius: Double = 20
        static let motionModalShadowOpacity: Double = 0.3
        static let taskCenterTerminalLimit: Double = 50
        static let taskCenterPendingLimit: Double = 50
        static let windowMinWidth: Double = 860
        static let windowMinHeight: Double = 560
        static let browserSheetMinWidth: Double = 640
        static let browserSheetIdealWidth: Double = 800
        static let browserSheetMinHeight: Double = 480
        static let browserSearchFieldMinWidth: Double = 160
        static let browserSearchFieldIdealWidth: Double = 280
        static let browserSearchFieldMaxWidth: Double = 360
        static let settingsSheetMinWidth: Double = 720
        static let settingsSheetIdealWidth: Double = 920
        static let editorSheetMinWidth: Double = 380
        static let operationSheetCreateArchiveWidth: Double = 480
        static let operationSheetWidth: Double = 520
        static let hudMinWidth: Double = 420
        static let hudMaxWidth: Double = 640
        static let taskCenterColumnMinWidth: Double = 200
        static let taskCenterColumnIdealWidth: Double = 220
        static let taskCenterColumnMaxWidth: Double = 300
        static let cardCornerRadius: Double = 16
        static let cardPadding: Double = 16
        static let cardSpacing: Double = 16
        static let cardSidebarMargin: Double = 16
        static let settingsSidebarMinWidth: Double = 180
        static let settingsSidebarIdealWidth: Double = 200
        static let settingsSidebarMaxWidth: Double = 260
        static let settingsDetailMinWidth: Double = 520
        static let browserIconCellWidth: Double = 88
        static let browserIconCellHeight: Double = 100
        static let iconTaskPhaseWidth: Double = 16
        static let chartThroughputHeight: Double = 44
        static let licensesSheetMinWidth: Double = 480
        static let licensesSheetIdealWidth: Double = 640
    }

    public init() {}
}

extension TunablePreferences {
    package static let descriptor = PreferenceDomainDescriptor(suite: .shared, keys: Key.allKeys)
}
