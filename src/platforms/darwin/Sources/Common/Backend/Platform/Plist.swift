public import Foundation

package enum PreferenceValue: Hashable, Sendable {
    case bool(Bool)
    case number(Int64)
    case unsigned(UInt64)
    case double(Double)
    case string(String)
    case data(Data)
    case date(Date)
    case array([Self])
    case dictionary([String: Self])
}

extension PreferenceValue {
    package init?(propertyList value: Any) {
        guard let bridged = Self.bridge(value) else { return nil }

        self = bridged
    }

    static func dictionary(fromPropertyList data: Data) -> [String: Self]? {
        guard let contents = (unsafe try? PropertyListSerialization.propertyList(
            from: data,
            options: [],
            format: nil,
        )) as? [String: Any]
        else { return nil }

        return contents.compactMapValues(Self.init(propertyList:))
    }

    private static func bridge(_ number: NSNumber) -> Self {
        if CFGetTypeID(number) == CFBooleanGetTypeID() {
            return .bool(number.boolValue)
        }
        switch unsafe String(cString: number.objCType) {
        case "d", "f":
            return .double(number.doubleValue)

        case "L", "Q":
            let magnitude = number.uint64Value
            return magnitude > UInt64(Int64.max) ? .unsigned(magnitude) : .number(Int64(magnitude))

        case "c", "i", "I", "l", "q", "s":
            return .number(number.int64Value)

        default:
            return .double(number.doubleValue)
        }
    }

    private static func bridge(_ value: Any) -> Self? {
        switch value {
        case let number as NSNumber:
            return Self.bridge(number)

        case let value as String:
            return .string(value)

        case let value as Data:
            return .data(value)

        case let value as Date:
            return .date(value)

        case let value as [Any]:
            var elements: [Self] = []
            elements.reserveCapacity(value.count)
            for element in value {
                guard let element = Self(propertyList: element) else { return nil }

                elements.append(element)
            }
            return .array(elements)

        case let value as [String: Any]:
            var elements: [String: Self] = [:]
            elements.reserveCapacity(value.count)
            for (key, element) in value {
                guard let element = Self(propertyList: element) else { return nil }

                elements[key] = element
            }
            return .dictionary(elements)

        default:
            return nil
        }
    }

    package var propertyList: Any {
        switch self {
        case let .bool(value):
            value

        case let .number(value):
            NSNumber(value: value)

        case let .unsigned(value):
            NSNumber(value: value)

        case let .double(value):
            NSNumber(value: value)

        case let .string(value):
            value

        case let .data(value):
            value

        case let .date(value):
            value

        case let .array(values):
            values.map(\.propertyList)

        case let .dictionary(values):
            values.mapValues(\.propertyList)
        }
    }
}

extension PreferenceValue {
    package var boolValue: Bool? {
        guard case let .bool(value) = self else { return nil }

        return value
    }

    package var intValue: Int? {
        switch self {
        case let .number(value):
            Int(exactly: value)

        case let .unsigned(value):
            Int(exactly: value)

        default:
            nil
        }
    }

    package var uint64Value: UInt64? {
        switch self {
        case let .number(value) where value >= 0:
            UInt64(value)

        case let .unsigned(value):
            value

        default:
            nil
        }
    }

    package var doubleValue: Double? {
        switch self {
        case let .double(value):
            value

        case let .number(value):
            Double(value)

        case let .unsigned(value):
            Double(value)

        default:
            nil
        }
    }

    package var stringValue: String? {
        guard case let .string(value) = self else { return nil }

        return value
    }

    package var dataValue: Data? {
        guard case let .data(value) = self else { return nil }

        return value
    }
}

package protocol PreferenceScalar: Sendable {
    init?(preferenceValue: PreferenceValue)

    var preferenceValue: PreferenceValue { get }
}

extension Bool: PreferenceScalar {
    package init?(preferenceValue: PreferenceValue) {
        guard let value = preferenceValue.boolValue else { return nil }

        self = value
    }

    package var preferenceValue: PreferenceValue {
        .bool(self)
    }
}

extension Int: PreferenceScalar {
    package init?(preferenceValue: PreferenceValue) {
        guard let value = preferenceValue.intValue else { return nil }

        self = value
    }

    package var preferenceValue: PreferenceValue {
        .number(Int64(self))
    }
}

extension UInt64: PreferenceScalar {
    package init?(preferenceValue: PreferenceValue) {
        guard let value = preferenceValue.uint64Value else { return nil }

        self = value
    }

    package var preferenceValue: PreferenceValue {
        if self > UInt64(Int64.max) { .unsigned(self) } else { .number(Int64(self)) }
    }
}

extension UInt32: PreferenceScalar {
    package init?(preferenceValue: PreferenceValue) {
        guard let value = preferenceValue.uint64Value, let value = UInt32(exactly: value) else { return nil }

        self = value
    }

    package var preferenceValue: PreferenceValue {
        .number(Int64(self))
    }
}

extension Double: PreferenceScalar {
    package init?(preferenceValue: PreferenceValue) {
        guard let value = preferenceValue.doubleValue else { return nil }

        self = value
    }

    package var preferenceValue: PreferenceValue {
        .double(self)
    }
}

extension String: PreferenceScalar {
    package init?(preferenceValue: PreferenceValue) {
        guard let value = preferenceValue.stringValue else { return nil }

        self = value
    }

    package var preferenceValue: PreferenceValue {
        .string(self)
    }
}
