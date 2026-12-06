public import Foundation
public import SwiftProtobuf

public enum RecordFrame {
    public static let headerBytes = 4
    public static let streamFileExtension = "pblog"

    public enum Failure: Swift.Error, Equatable, Sendable {
        case documentTooLarge
    }

    public static func wrap(_ body: Data) throws(Failure) -> Data {
        guard let length = UInt32(exactly: body.count) else { throw Failure.documentTooLarge }

        var data = Data(capacity: headerBytes + body.count)
        for shift in 0 ..< headerBytes {
            data.append(UInt8(truncatingIfNeeded: length >> (shift * 8)))
        }
        data.append(body)
        return data
    }
}

public struct RecordFrameReader {
    private let data: Data
    private var offset = 0

    public init(_ data: Data) {
        self.data = data
    }

    public init?(contentsOf url: URL) {
        guard let data = try? Data(contentsOf: url) else { return nil }

        self.init(data)
    }

    public mutating func next<Message: SwiftProtobuf.Message>(_: Message.Type) -> Message? {
        let bytes = data.span.bytes
        guard offset + RecordFrame.headerBytes <= bytes.byteCount else { return nil }

        var length = 0
        for shift in 0 ..< RecordFrame.headerBytes {
            length |= Int(bytes[offset + shift]) << (shift * 8)
        }
        let begin = offset + RecordFrame.headerBytes
        let end = begin + length
        guard end <= bytes.byteCount else { return nil }

        offset = end
        return try? Message(serializedBytes: bytes.extracting(begin ..< end))
    }
}
