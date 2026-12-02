public import Foundation
import Macros

public enum ModsOutcome<Value> {
    case value(Value)
    case status(ModsStatus, String)
}

@MemberwiseInit
@ModsWire
public struct ModsRequest: ModsWireValue, Equatable {
    public var abi: Int = ModsABI.version
    public var capability: String
    public var version: Int = 1
    public var method: String
    public var id: Int
    public var payload: ModsJSON?

    public func answer(
        _ status: ModsStatus = .ok,
        value: ModsJSON? = nil,
        diagnostic: String? = nil,
        origin: ModsOrigin? = nil,
    ) -> ModsResponse {
        ModsResponse(id: id, status: status, value: value, diagnostic: diagnostic, origin: origin)
    }
}

@MemberwiseInit
@ModsWire
public struct ModsCancel: ModsWireValue, Equatable {
    public var id: Int
}

@MemberwiseInit
@ModsWire
public struct ModsOrigin: ModsWireValue, Equatable {
    public static let sourceByteLimit = 128

    public var source: String
    public var line: Int
    public var column: Int

    public static func validate(_ value: inout Self) -> Bool {
        !value.source.isEmpty
            && value.source.utf8.count <= sourceByteLimit
            && value.line > 0
            && value.column > 0
    }
}

@MemberwiseInit
@ModsWire
public struct ModsResponse: ModsWireValue, Equatable {
    public var id: Int
    public var status: ModsStatus
    public var value: ModsJSON?
    @Wire("message")
    @WireLenient
    public var diagnostic: String?
    @WireLenient
    public var origin: ModsOrigin?
}

@MemberwiseInit
@ModsWire
public struct ModsHello: ModsWireValue, Equatable {
    public var abi: Int
    public var hostVersion: String
    @WireOptional
    public var capabilities: [ModsCapabilityRef]
}

@MemberwiseInit
@ModsWire
public struct ModsCapabilitySummary: ModsWireValue, Equatable {
    public var capability: String
    public var version: Int
    public var state: String
}

@MemberwiseInit
@ModsWire
public struct ModsReady: ModsWireValue, Equatable {
    public var abi: Int
    @WireOptional
    public var capabilities: [ModsCapabilitySummary]
    @WireOptional
    public var diagnostics: [String]
}

@MemberwiseInit
@ModsWire
public struct ModsLoadRequest: ModsWireValue, Equatable {
    public var frontend: ModsFrontend
    public var totalBytes: Int
    public var digest: UInt64
}

extension ModsCapabilityRef: ModsWireScalar {
    public static func decode(_ tree: ModsJSON) -> Self? {
        guard let capability = tree.text("capability"),
              let version = tree.int("version") else { return nil }

        return Self(capability: capability, version: version)
    }

    public var tree: ModsJSON {
        .object(["capability": .string(capability), "version": .integer(Int64(version))])
    }
}

@MemberwiseInit
@ModsWire
public struct ModsABIRange: ModsWireValue, Equatable {
    @Wire("min")
    public var minimum: Int
    @Wire("max")
    public var maximum: Int
}

@MemberwiseInit
@ModsWire
public struct ModsManifest: ModsWireValue, Equatable {
    public var abi: ModsABIRange
    public var schema: Int = ModsABI.manifestSchema
    public var id: String
    public var name: String
    public var version: String
    public var frontend: ModsFrontend
    public var entry: String
    @WireOptional
    public var capabilities: [ModsCapabilityRef] = []
    @WireOptional
    public var limits: [String: Int] = [:]

    public static func validate(_ value: inout Self) -> Bool {
        value.schema == ModsABI.manifestSchema && value.abi.minimum <= value.abi.maximum
    }

    public func tree(limits: [String: Int]) -> ModsJSON {
        var copy = self
        copy.limits = limits
        return copy.tree
    }
}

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

@objc public protocol ModsServiceXPC {
    @objc func open(reply: @escaping (Bool, String) -> Void)

    @objc func send(_ kind: UInt8, _ payload: Data)
}

@objc public protocol ModsClientXPC: Sendable {
    @objc func receive(_ kind: UInt8, _ payload: Data)

    @objc func died(_ reason: String)
}

public enum ModsXPCMessage: Codable, Sendable, Equatable {
    case open

    case opened(ok: Bool, reason: String)

    case frame(kind: ModsFrameKind, payload: Data)

    case died(reason: String)

    case close
}
