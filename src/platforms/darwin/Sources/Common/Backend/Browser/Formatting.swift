public import Foundation
import Macros

public enum Formatting {
    public static var presentationLocale: Locale {
        .preferredDisplay
    }

    public static var notAvailable: String {
        #localized("common.notAvailable")
    }

    private static func count(_ value: some BinaryInteger) -> String {
        Int(clamping: value).formatted(.number.locale(presentationLocale))
    }

    public static func quantity(_ value: some BinaryInteger, _ unit: String) -> String {
        "\(count(value)) \(unit)"
    }

    public static func byteCount(_ bytes: UInt64) -> String {
        Int64(clamping: bytes).formatted(.byteCount(style: .file).locale(presentationLocale))
    }

    public static func byteCount(_ bytes: UInt64?) -> String {
        guard let bytes else { return "" }

        return byteCount(bytes)
    }

    public static func duration(
        _ duration: Duration,
        allowedUnits: Set<Duration.UnitsFormatStyle.Unit>,
        width: Duration.UnitsFormatStyle.UnitWidth,
    ) -> String {
        duration.formatted(
            Duration.UnitsFormatStyle(allowedUnits: allowedUnits, width: width)
                .locale(presentationLocale),
        )
    }

    public static func relativeDate(_ date: Date) -> String {
        date.formatted(Date.RelativeFormatStyle(presentation: .named, locale: presentationLocale))
    }

    public static func taskStart(
        _ date: Date,
        now: Date,
        calendar: Calendar = .autoupdatingCurrent,
    ) -> String {
        let locale = presentationLocale
        if calendar.isDate(date, inSameDayAs: now) {
            return date.formatted(Date.FormatStyle(time: .shortened).locale(locale))
        }
        return date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(locale))
    }

    public static func fullTimestamp(_ date: Date) -> String {
        date.formatted(
            Date.FormatStyle(date: .abbreviated, time: .standard)
                .locale(presentationLocale),
        )
    }

    public static func durationMinutes(_ minutes: Int) -> String {
        Duration.seconds(Double(min(max(minutes, 0), Int.max / 60)) * 60).formatted(
            Duration.UnitsFormatStyle(allowedUnits: [.minutes], width: .abbreviated)
                .locale(presentationLocale),
        )
    }

    public static func durationSeconds(_ seconds: Double) -> String {
        Duration.seconds(seconds).formatted(
            Duration.UnitsFormatStyle(allowedUnits: [.seconds], width: .abbreviated)
                .locale(presentationLocale),
        )
    }

    public static func modificationDate(_ timestamp: UInt64?) -> String {
        guard let timestamp else { return "" }
        guard timestamp > 0 else { return notAvailable }

        return Date(timeIntervalSince1970: TimeInterval(timestamp))
            .formatted(
                Date.FormatStyle(date: .abbreviated, time: .shortened)
                    .locale(presentationLocale),
            )
    }

    public static func modificationDate(
        _ timestamp: UInt64?,
        precision: TimestampPrecision,
        usesSystemFormat: Bool = true,
    ) -> String {
        guard precision != .hidden, let timestamp, timestamp > 0 else { return notAvailable }

        let date = Date(timeIntervalSince1970: TimeInterval(timestamp))
        return formatted(date, precision: precision, usesSystemFormat: usesSystemFormat)
    }

    private static func formatted(
        _ date: Date,
        precision: TimestampPrecision,
        usesSystemFormat: Bool,
    ) -> String {
        if usesSystemFormat {
            var style = Date.FormatStyle(date: .abbreviated, time: .standard)
                .locale(presentationLocale)
            if precision == .milliseconds {
                style = style.secondFraction(.fractional(3))
            }
            return date.formatted(style)
        }

        switch precision {
        case .hidden:
            return notAvailable

        case .seconds:
            return date.formatted(
                Date.VerbatimFormatStyle(
                    format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits)",
                    timeZone: .gmt,
                    calendar: Calendar(identifier: .gregorian),
                ),
            )

        case .milliseconds:
            return date.formatted(
                Date.VerbatimFormatStyle(
                    format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits).\(secondFraction: .fractional(3))",
                    timeZone: .gmt,
                    calendar: Calendar(identifier: .gregorian),
                ),
            )
        }
    }
}
