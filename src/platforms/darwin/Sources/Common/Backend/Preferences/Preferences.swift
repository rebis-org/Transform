import Foundation
import Macros
import Observation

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

extension PreferenceKey where Value == Int {
    package init(name: String, default defaultValue: Int, in range: ClosedRange<Int>) {
        self.init(
            name: name,
            default: defaultValue,
            read: { storage, name in
                storage.object(forKey: name)?.intValue.map(range.clamping)
            },
            write: { storage, name, value in
                storage.set(.number(Int64(range.clamping(value))), forKey: name)
            },
            register: { storage, name, value in
                storage.register(defaults: [name: .number(Int64(range.clamping(value)))])
            },
        )
    }
}

extension PreferenceKey where Value == Double {
    package init(name: String, default defaultValue: Double, in range: ClosedRange<Double>) {
        self.init(
            name: name,
            default: defaultValue,
            read: { storage, name in
                storage.object(forKey: name)?.doubleValue.map(range.clamping)
            },
            write: { storage, name, value in
                storage.set(.double(range.clamping(value)), forKey: name)
            },
            register: { storage, name, value in
                storage.register(defaults: [name: .double(range.clamping(value))])
            },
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

    public static func registerStandardDomainDefaults() {
        for key in standardKeys {
            key.registerDefault(in: .standard)
        }
    }

    public static func registerSharedDefaults() {
        let keys = sharedDomains.flatMap(\.keys)
        for key in keys {
            key.registerDefault(in: .shared)
        }
        BundledDefaults.register(
            plistName: "Defaults-shared.plist",
            in: .shared,
            keys: keys,
        )
    }
}

@MemberwiseInit
public struct SearchTuning: Equatable, Sendable, Codable {
    public var depth: SearchDepthWeight = .moderate
    public var typos: SearchTypoTolerance = .standard
    public var strictness: SearchStrictness = .standard
    public var emphasis: SearchEmphasis = .balanced

    public static let standard = Self()

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = Self()
        depth = try container.decodeIfPresent(SearchDepthWeight.self, forKey: .depth) ?? fallback.depth
        typos = try container.decodeIfPresent(SearchTypoTolerance.self, forKey: .typos) ?? fallback.typos
        strictness = try container.decodeIfPresent(SearchStrictness.self, forKey: .strictness) ?? fallback.strictness
        emphasis = try container.decodeIfPresent(SearchEmphasis.self, forKey: .emphasis) ?? fallback.emphasis
    }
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
