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

        return switch precision {
        case .hidden:
            notAvailable

        case .seconds:
            date.formatted(
                Date.VerbatimFormatStyle(
                    format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits)",
                    timeZone: .gmt,
                    calendar: Calendar(identifier: .gregorian),
                ),
            )

        case .milliseconds:
            date.formatted(
                Date.VerbatimFormatStyle(
                    format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits).\(secondFraction: .fractional(3))",
                    timeZone: .gmt,
                    calendar: Calendar(identifier: .gregorian),
                ),
            )
        }
    }
}

@MemberwiseInit
public struct ByteRate: Hashable, Sendable {
    public var bytesPerSecond: Double

    public init(_ bytesPerSecond: some BinaryInteger) {
        self.bytesPerSecond = Double(bytesPerSecond)
    }
}

extension ByteRate {
    fileprivate static let units = ["B", "kB", "MB", "GB", "TB", "PB", "EB"]

    fileprivate static func scaled(_ rate: Double) -> (magnitude: Double, unit: Int) {
        var magnitude = rate
        var unit = 0
        while magnitude >= 999.5, unit < units.count - 1 {
            magnitude /= 1_000
            unit += 1
        }

        return (magnitude, unit)
    }

    @MemberwiseInit
    public struct FormatStyle: Foundation.FormatStyle, Sendable {
        public var locale: Locale = .preferredDisplay

        public func format(_ value: ByteRate) -> String {
            let rate = value.bytesPerSecond
            guard rate.isFinite, rate > 0 else { return zero }

            let (magnitude, unit) = ByteRate.scaled(rate)
            guard magnitude >= 0.05 else { return zero }

            let number = unit == 0 && magnitude < 1
                ? magnitude.formatted(.number.precision(.fractionLength(1)).locale(locale))
                : magnitude.formatted(.number.precision(.significantDigits(1 ... 3)).locale(locale))
            return "\(number) \(ByteRate.units[unit])/s"
        }

        private var zero: String {
            "0 \(ByteRate.units[0])/s"
        }

        public func locale(_ locale: Locale) -> Self {
            var style = self
            style.locale = locale
            return style
        }
    }

    public func formatted(_ style: FormatStyle = FormatStyle()) -> String {
        style.format(self)
    }
}

extension FormatStyle where Self == ByteRate.FormatStyle {
    public static var byteRate: ByteRate.FormatStyle {
        ByteRate.FormatStyle()
    }
}

public enum Dimming {
    public static func iconOpacity(dimming: Double) -> Double {
        min(max(dimming - 0.2, 0), 1)
    }
}
