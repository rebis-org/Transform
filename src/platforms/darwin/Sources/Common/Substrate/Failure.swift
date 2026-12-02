public import Foundation

public func failure(_ verb: String, _ target: String? = nil, because cause: String? = nil) -> String {
    "Failed to \(verb)\(target.map { " '\($0)'" } ?? "")\(cause.map { ": \($0)" } ?? "")"
}

public protocol ErrorChain: Error {
    var underlyingError: any Error? { get }
}

public protocol DescribedError: LocalizedError {}

extension DescribedError {
    public var errorDescription: String? {
        let shape = ErrorShape(self)
        guard shape.isEnum, let caseName = shape.caseName else {
            return Self.describe("\(self)")
        }

        return Self.describe(caseName)
    }

    static func describe(_ name: String) -> String {
        let characters = Array(name)
        var words: [String] = []
        var current = ""
        for (index, character) in characters.enumerated() {
            let previous = index > 0 ? characters[index - 1] : nil
            let next = index + 1 < characters.count ? characters[index + 1] : nil
            let startsWord = index > 0
                && ((character.isUppercase && previous?.isLowercase == true)
                    || (character.isUppercase && previous?.isUppercase == true && next?.isLowercase == true))
            if startsWord {
                words.append(current)
                current = String(character)
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty {
            words.append(current)
        }
        guard !words.isEmpty else { return name }

        let sentence = words.enumerated().map { index, word -> String in
            guard index > 0, !word.allSatisfy(\.isUppercase) else { return word }

            return "\(word.prefix(1).lowercased())\(word.dropFirst())"
        }
        let first = sentence[0]
        let capitalized = "\(first.prefix(1).uppercased())\(first.dropFirst())"
        let body = ([capitalized] + sentence.dropFirst()).joined(separator: " ")
        return "\(body)."
    }
}

extension ErrorChain {
    public var underlyingError: any Error? {
        nil
    }
}

extension Error {
    public var underlyingError: any Error? {
        (self as? any ErrorChain)?.underlyingError
    }
}

public final class ErrorSnapshot: Sendable {
    public let typeName: String
    public let caseName: String?
    public let caseDescription: String?
    public let kindName: String
    public let localizedDescription: String
    public let underlyingError: ErrorSnapshot?

    public init(error: some Error) {
        let shape = ErrorShape(error)
        typeName = shape.typeName
        caseName = shape.caseName
        caseDescription = shape.caseDescription
        kindName = shape.kindName
        localizedDescription = (error as? any LocalizedError)?.errorDescription
            ?? (error as NSError).localizedDescription
        underlyingError = error.underlyingError.map { Self(error: $0) }
    }
}

extension ErrorSnapshot {
    public var chainDescription: String {
        snapshots
            .enumerated()
            .map { index, snapshot in
                let indent = String(repeating: "  ", count: index)
                let heading = "\(indent)\(snapshot.formattedType)"
                guard snapshot.underlyingError != nil else {
                    return "\(heading)\n\(indent)  \(snapshot.localizedDescription)"
                }

                return heading
            }
            .joined(separator: "\n")
    }

    var depth: Int {
        snapshots.count
    }

    private var snapshots: [ErrorSnapshot] {
        Array(sequence(first: self, next: \.underlyingError))
    }

    private var formattedType: String {
        if caseName != nil, let caseDescription {
            return "\(typeName).\(caseDescription)"
        }
        return "\(typeName) [\(kindName)]"
    }
}

private struct ErrorShape {
    let typeName: String
    let kindName: String
    let caseName: String?
    let caseDescription: String?
    let isEnum: Bool

    init(_ error: some Error) {
        let mirror = Mirror(reflecting: error)
        typeName = String(describing: type(of: error))
        isEnum = mirror.displayStyle == .enum
        if isEnum {
            caseName = mirror.children.first?.label
            caseDescription = String(describing: error)
            kindName = "Enum"
        } else {
            caseName = nil
            caseDescription = nil
            kindName = type(of: error) is AnyClass ? "Class" : "Struct"
        }
    }
}
