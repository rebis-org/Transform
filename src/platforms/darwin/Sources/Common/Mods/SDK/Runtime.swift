public import Foundation
import Macros

public protocol HostTransport {
    func call(_ method: String, _ payload: Data) -> Data
}

@MemberwiseInit
public struct Host {
    public let transport: any HostTransport

    public func call(_ method: String, _ payload: Data = Data()) -> Data {
        transport.call(method, payload)
    }
}

public protocol Mod: Sendable {}

public protocol RulesProvider: Mod {
    static func rules() -> [Rule]
}

public protocol ListingProvider: Mod {
    static func project(_ listing: Listing) -> [Decision]
}

public protocol UIProvider: Mod {
    static func render() -> [Node]
    static func event(action: String, isOn: Bool) -> [Node]
}

public enum PackedPointer {
    private static let layout: (pointer: Int64, length: Int64) = {
        precondition(
            HostcallSignature.pointerBits + HostcallSignature.lengthBits == 64,
            "The packed pointer layout must fill one word.",
        )
        return (Int64(HostcallSignature.pointerBits), Int64(HostcallSignature.lengthBits))
    }()

    public static func pack(pointer: UInt32, length: UInt32) -> Int64 {
        (Int64(length) << layout.length) | Int64(pointer)
    }

    public static func unpack(_ word: Int64) -> (pointer: UInt32, length: UInt32) {
        (UInt32(truncatingIfNeeded: word), UInt32(truncatingIfNeeded: word >> layout.pointer))
    }
}

@safe public struct MemorySlice {
    private let base: UnsafeMutableRawPointer
    private let count: Int

    public init(base: UnsafeMutableRawPointer, count: Int) {
        unsafe self.base = base
        self.count = count
    }

    public func contains(offset: Int, length: Int) -> Bool {
        guard offset >= 0, length >= 0, offset <= count else { return false }

        let (end, overflow) = offset.addingReportingOverflow(length)
        return !overflow && end <= count
    }

    public func read(offset: Int, length: Int) -> [UInt8]? {
        guard contains(offset: offset, length: length) else { return nil }

        return unsafe Array(UnsafeRawBufferPointer(start: base.advanced(by: offset), count: length))
    }

    public func write(offset: Int, bytes: borrowing [UInt8]) -> Bool {
        guard contains(offset: offset, length: bytes.count) else { return false }
        guard !bytes.isEmpty else { return true }

        return bytes.withUnsafeBytes { source in
            guard let address = source.baseAddress else { return false }

            unsafe base.advanced(by: offset).copyMemory(from: address, byteCount: bytes.count)
            return true
        }
    }
}

@safe public final class GuestArena {
    private struct Region {
        let pointer: Int32
        let offset: Int
        let count: Int
    }

    private let base: UnsafeMutableRawPointer
    private let capacity: Int
    private var offset = 0
    private var regions: [Region] = []

    public init(capacity: Int = 16 << 20) {
        self.capacity = max(capacity, 1)
        unsafe base = .allocate(byteCount: self.capacity, alignment: 8)
    }

    deinit { unsafe base.deallocate() }

    public func reset() {
        offset = 0
        regions.removeAll(keepingCapacity: true)
    }

    public func allocate(_ size: Int) -> Int32 {
        guard size > 0, size <= capacity - offset else { return 0 }

        let address = unsafe Int32(truncatingIfNeeded: UInt(bitPattern: base.advanced(by: offset)))
        regions.append(Region(pointer: address, offset: offset, count: size))
        offset += size
        return address
    }

    public func slice(pointer: Int32, length: Int) -> MemorySlice? {
        guard length >= 0,
              let region = regions.last(where: { $0.pointer == pointer }),
              length <= region.count else { return nil }

        let (end, overflow) = region.offset.addingReportingOverflow(length)
        guard !overflow, end <= offset, end <= capacity else { return nil }

        return unsafe MemorySlice(base: base.advanced(by: region.offset), count: length)
    }
}

public enum GuestRuntime {
    // periphery:ignore
    public static let abiVersion: Int32 = GuestABI.abiVersion
    nonisolated(unsafe) private static let arena = GuestArena()

    // periphery:ignore
    public static func allocate(_ size: Int32) -> Int32 {
        unsafe arena.allocate(Int(size))
    }

    // periphery:ignore
    public static func slice(pointer: Int32, length: Int) -> MemorySlice? {
        unsafe arena.slice(pointer: pointer, length: length)
    }

    // periphery:ignore
    public static func dispatchPacked(
        _ mod: (some Mod).Type,
        capability: String,
        method: String,
        payload: consuming Data,
    ) -> Int64 {
        unsafe arena.reset()
        let data = dispatch(mod, capability: capability, method: method, payload: payload)
        guard !data.isEmpty, let pointer = copy([UInt8](data)) else { return 0 }

        return PackedPointer.pack(
            pointer: UInt32(bitPattern: pointer),
            length: UInt32(data.count),
        )
    }

    public static func copy(_ bytes: [UInt8]) -> Int32? {
        guard !bytes.isEmpty else { return 0 }

        let pointer = unsafe arena.allocate(bytes.count)
        guard pointer != 0,
              let slice = unsafe arena.slice(pointer: pointer, length: bytes.count),
              slice.write(offset: 0, bytes: bytes) else { return nil }

        return pointer
    }

    public static func dispatch(
        _ mod: (some Mod).Type,
        capability: String,
        method: String,
        payload: consuming Data,
    ) -> Data {
        guard let id = GuestMethod(rawValue: capability + "." + method) else { return Data() }

        switch id {
        case .rulesList:
            guard let provider = mod as? any RulesProvider.Type else { return Data() }

            return Wire.answer("rules", provider.rules())

        case .listingProject:
            guard let provider = mod as? any ListingProvider.Type,
                  let listing = Wire.decode(Listing.self, payload) else { return Data() }

            return Wire.answer("decisions", provider.project(listing))

        case .uiRender:
            guard let provider = mod as? any UIProvider.Type else { return Data() }

            return Wire.answer("nodes", provider.render())

        case .uiEvent:
            guard let provider = mod as? any UIProvider.Type,
                  let event = Wire.decode(UIEvent.self, payload) else { return Data() }

            return Wire.answer("nodes", provider.event(action: event.action, isOn: event.isOn))
        }
    }
}

private enum Wire {
    static func decode<Value: Decodable>(_ type: Value.Type, _ payload: Data) -> Value? {
        try? JSONDecoder().decode(type, from: payload)
    }

    static func answer(_ key: String, _ value: some Encodable) -> Data {
        (try? JSONEncoder().encode([key: value])) ?? Data()
    }
}

private struct UIEvent: Decodable {
    let action: String
    let isOn: Bool
}

#if os(WASI)
    @_extern(wasm, module: "transform_host", name: "call")
    private func transformHostCall(
        _ capability: Int32,
        _ capabilityLength: Int32,
        _ method: Int32,
        _ methodLength: Int32,
        _ payload: Int32,
        _ payloadLength: Int32,
    ) -> Int64

    public struct WasmHostTransport: HostTransport {
        public init() {}

        public func call(_ method: String, _ payload: Data) -> Data {
            let parts = method.split(separator: ".", maxSplits: 1).map(String.init)
            let capability = Array((parts.first ?? "").utf8)
            let name = Array((parts.count > 1 ? parts[1] : "").utf8)
            let bytes = [UInt8](payload)
            guard let capabilityPointer = GuestRuntime.copy(capability), capabilityPointer != 0,
                  let namePointer = GuestRuntime.copy(name), namePointer != 0,
                  let payloadPointer = GuestRuntime.copy(bytes), payloadPointer != 0 else { return Data() }

            let packed = transformHostCall(
                capabilityPointer, Int32(capability.count),
                namePointer, Int32(name.count),
                payloadPointer, Int32(bytes.count),
            )
            let (pointer, length) = PackedPointer.unpack(packed)
            guard length > 0,
                  let slice = GuestRuntime.slice(pointer: Int32(bitPattern: pointer), length: Int(length)),
                  let result = slice.read(offset: 0, length: Int(length)) else { return Data() }

            return Data(result)
        }
    }
#endif
