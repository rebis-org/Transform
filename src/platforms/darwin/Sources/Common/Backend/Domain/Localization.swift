public import Foundation
import Substrate

public enum Language: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case englishGB = "en-GB"
    case englishUS = "en-US"
    case simplifiedChineseMainland = "zh-Hans-CN"
    case traditionalChineseTaiwan = "zh-Hant-TW"
    case traditionalChineseHongKong = "zh-Hant-HK"
    case traditionalChineseMacao = "zh-Hant-MO"

    public static var recommended: Self {
        let tags = allCases.map(\.rawValue)
        let nearest = Bundle.preferredLocalizations(from: tags, forPreferences: Locale.preferredLanguages).first
        return nearest.flatMap(Self.init(rawValue:)) ?? .englishUS
    }

    public func displayName(locale: Locale? = nil) -> String {
        LocalizationTable.string(displayNameKey, locale: locale ?? .preferredDisplay)
    }

    public var locale: Locale {
        Locale(identifier: rawValue)
    }

    public static var uiLocale: Locale {
        uiLocaleState.withLock { $0 }
    }

    public static func activate(_ locale: Locale) {
        uiLocaleState.withLock { $0 = locale }
    }

    private static let uiLocaleState = Locked<Locale>(launchLocale)

    private static var launchLocale: Locale {
        guard let identifier = Bundle.main.preferredLocalizations.first else {
            return .current
        }

        return Locale(identifier: identifier)
    }

    public var appleLanguagesValue: [String] {
        [rawValue]
    }

    private static let displayNameKeys: [Self: String] = [
        .englishGB: "common.language.englishGB",
        .englishUS: "common.language.englishUS",
        .simplifiedChineseMainland: "common.language.simplifiedChineseMainland",
        .traditionalChineseTaiwan: "common.language.traditionalChineseTaiwan",
        .traditionalChineseHongKong: "common.language.traditionalChineseHongKong",
        .traditionalChineseMacao: "common.language.traditionalChineseMacao",
    ]

    private var displayNameKey: String {
        Self.displayNameKeys[self] ?? "common.language.englishUS"
    }
}

extension Locale {
    public static var preferredDisplay: Locale {
        guard let language = preferredLanguages.first else {
            return .autoupdatingCurrent
        }

        return Locale(identifier: language)
    }
}

public enum Localization {
    public static func string(_ key: String, locale: Locale = Language.uiLocale) -> String {
        LocalizationTable.string(key, locale: locale)
    }

    public static func format(
        _ key: String,
        _ argument: some CVarArg,
        locale: Locale = Language.uiLocale,
    ) -> String {
        LocalizationTable.format(key, argument, locale: locale)
    }

    public static func format(
        _ key: String,
        _ first: some CVarArg,
        _ second: some CVarArg,
        locale: Locale = Language.uiLocale,
    ) -> String {
        LocalizationTable.format(key, first, second, locale: locale)
    }

    public static func resolve(_ key: String) -> String {
        string(key)
    }

    public static func resolve(_ key: String, _ argument: some CVarArg) -> String {
        format(key, argument)
    }

    public static func resolve(_ key: String, _ first: some CVarArg, _ second: some CVarArg) -> String {
        format(key, first, second)
    }

    public static func resource(
        _ resource: LocalizedStringResource,
        locale: Locale = Language.uiLocale,
    ) -> String {
        string(resource.key, locale: locale)
    }

    public static func listJoin(_ parts: [String], locale: Locale = Language.uiLocale) -> String {
        parts.joined(separator: string("common.listSeparator", locale: locale))
    }
}

public enum LocalizationTable {
    public static func string(
        _ key: String,
        locale: Locale = Language.uiLocale,
    ) -> String {
        for table in tables(for: locale) {
            let value = table.localizedString(forKey: key, value: nil, table: nil)
            guard value == key else { return value }
        }

        return key
    }

    public static func format(
        _ key: String,
        _ argument: some CVarArg,
        locale: Locale = Language.uiLocale,
    ) -> String {
        String.localizedStringWithFormat(string(key, locale: locale), argument)
    }

    public static func format(
        _ key: String,
        _ first: some CVarArg,
        _ second: some CVarArg,
        locale: Locale = Language.uiLocale,
    ) -> String {
        String.localizedStringWithFormat(string(key, locale: locale), first, second)
    }

    public static func narrow(to bundle: Bundle) {
        named.withLock { $0 = bundle }
    }

    private static let named = Locked(Bundle.main)

    private static func tables(for locale: Locale) -> [Bundle] {
        let host = named.withLock { $0 }
        let available = tables(in: host)

        guard !available.isEmpty else { return [host] }

        let nearest = Bundle.preferredLocalizations(
            from: available.keys.sorted(),
            forPreferences: [locale.identifier],
        ).first ?? localizedSourceTag

        let resolved = (localizedFallbackTable[nearest] ?? [localizedSourceTag])
            .compactMap { available[$0] }

        return resolved.isEmpty ? [host] : resolved
    }

    private static func tables(in bundle: Bundle) -> [String: Bundle] {
        cache.cached(bundle) { bundle in
            var tables: [String: Bundle] = [:]

            for code in bundle.localizations {
                guard let path = bundle.path(forResource: code, ofType: "lproj"),
                      let table = Bundle(path: path)
                else { continue }

                tables[code] = table
            }

            return tables
        }
    }

    private static let cache = Locked<[Bundle: [String: Bundle]]>([:])
}
