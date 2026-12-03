public import Foundation
public import SwiftProtobuf

extension Message {
    public init(serializedBytesAt url: URL) throws {
        self.init()
        try merge(serializedBytes: Data(contentsOf: url))
    }

    public func writeAtomically(to url: URL) throws {
        try serializedData().write(to: url, options: .atomic)
    }
}
