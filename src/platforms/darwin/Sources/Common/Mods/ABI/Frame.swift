public import Foundation

public enum ModsFrameRead: Sendable {
    case frame(kind: ModsFrameKind, payload: [UInt8])
    case end
    case refused(ModsStatus, String)
}

public enum ModsFrame {
    public static func fits(_ payloadBytes: Int) -> Bool {
        payloadBytes <= ModsWire.maxPayloadBytes
    }

    public static func frame(kind: ModsFrameKind, payload: [UInt8]) -> [UInt8]? {
        guard fits(payload.count) else { return nil }

        let length = UInt32(payload.count)
        var bytes = [UInt8](capacity: ModsWire.headerBytes + payload.count) { span in
            span.append(kind.rawValue)
            span.append(UInt8(truncatingIfNeeded: length >> 24))
            span.append(UInt8(truncatingIfNeeded: length >> 16))
            span.append(UInt8(truncatingIfNeeded: length >> 8))
            span.append(UInt8(truncatingIfNeeded: length))
        }
        bytes.append(contentsOf: payload)
        return bytes
    }

    public static func write(kind: ModsFrameKind, payload: [UInt8], to handle: FileHandle) -> ModsStatus? {
        guard let bytes = frame(kind: kind, payload: payload) else {
            return .resourceLimit
        }

        do {
            try handle.write(contentsOf: Data(bytes))
            return nil
        } catch {
            return .unavailable
        }
    }

    public static func read(from handle: FileHandle) -> ModsFrameRead {
        guard let header = readExactly(ModsWire.headerBytes, from: handle) else {
            return .end
        }
        guard case let .bytes(head) = header else {
            return .refused(.invalidData, "A frame header is truncated.")
        }
        guard let kind = ModsFrameKind(rawValue: head[0]) else {
            return .refused(.invalidData, "A frame kind is unknown.")
        }

        var length: UInt32 = 0
        for byte in head[1...] {
            length = (length << 8) | UInt32(byte)
        }
        guard length <= ModsWire.maxPayloadBytes else {
            return .refused(.resourceLimit, "A frame payload exceeds the bound.")
        }
        guard let result = readExactly(Int(length), from: handle),
              case let .bytes(payload) = result else {
            return .refused(.invalidData, "A frame payload is truncated.")
        }

        return .frame(kind: kind, payload: payload)
    }

    private enum ReadResult {
        case bytes([UInt8])
        case truncated
    }

    private static func readExactly(_ count: Int, from handle: FileHandle) -> ReadResult? {
        guard count > 0 else { return .bytes([]) }

        var bytes: [UInt8] = []
        bytes.reserveCapacity(count)
        while bytes.count < count {
            guard let chunk = try? handle.read(upToCount: count - bytes.count), !chunk.isEmpty else {
                return bytes.isEmpty ? nil : .truncated
            }

            bytes.append(contentsOf: chunk)
        }
        return .bytes(bytes)
    }
}

public enum ModsTransfer {
    public static func digest(_ bytes: [UInt8]) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in bytes {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }
        return hash
    }

    public static func chunks(_ bytes: [UInt8]) -> [[UInt8]] {
        let width = ModsWire.chunkBytes
        guard bytes.count > width else { return [bytes] }

        return stride(from: 0, to: bytes.count, by: width).map {
            Array(bytes[$0 ..< min($0 + width, bytes.count)])
        }
    }

    public struct Assembler: ~Copyable, Sendable {
        private var total: Int = 0
        private var expected: UInt64 = 0
        private var bytes: [UInt8] = []
        private var offset: Int = 0
        private var started = false

        public init() {}

        public mutating func begin(totalBytes: Int, digest: UInt64, capacity: Int) -> ModsStatus? {
            guard !started, totalBytes >= 0, totalBytes <= capacity else { return .invalidRequest }

            total = totalBytes
            expected = digest
            bytes.removeAll(keepingCapacity: true)
            bytes.reserveCapacity(totalBytes)
            offset = 0
            started = true
            return nil
        }

        public mutating func append(_ chunk: [UInt8]) -> ModsStatus? {
            guard started else { return .invalidRequest }

            let (next, overflow) = offset.addingReportingOverflow(chunk.count)
            guard !overflow, next <= total else { return .resourceLimit }

            bytes.append(contentsOf: chunk)
            offset = next
            return nil
        }

        public consuming func finish() -> ModsOutcome<[UInt8]> {
            guard started, offset == total, digest(bytes) == expected else {
                return .status(.invalidData, "A transfer does not match its declaration.")
            }

            return .value(bytes)
        }
    }
}
