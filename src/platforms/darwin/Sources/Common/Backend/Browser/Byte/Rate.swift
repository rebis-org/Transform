public import Foundation
import Macros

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
