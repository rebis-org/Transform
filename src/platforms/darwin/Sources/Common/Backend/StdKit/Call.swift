public import Foundation
import Library
import Macros
import Substrate

private struct SourceIdentity: Hashable {
    private static let inlineThreshold = 15

    private let base: UInt
    private let count: Int

    init?(_ data: Data) {
        guard data.count > Self.inlineThreshold,
              let address = unsafe data.withUnsafeBytes({ $0.baseAddress })
        else { return nil }

        base = UInt(bitPattern: address)
        count = data.count
    }
}

final class TarCache: Sendable {
    private static let cacheLimit = 4

    private struct State: Sendable {
        var order: [CacheKey] = []
        var entries: [CacheKey: (source: Data, decoded: Data)] = [:]
    }

    private let state = Locked(State())

    func value(for source: Data, codec: StdKitCompressionCodec) -> Data? {
        guard let key = key(for: source, codec: codec) else { return nil }

        return state.withLock { state in
            guard let entry = state.entries[key], entry.source == source else { return nil }

            return entry.decoded
        }
    }

    func insert(_ decoded: Data, for source: Data, codec: StdKitCompressionCodec) {
        guard let key = key(for: source, codec: codec) else { return }

        state.withLock { state in
            state.entries[key] = (source, decoded)
            state.order.removeAll { $0 == key }
            state.order.append(key)
            while state.order.count > Self.cacheLimit {
                state.entries.removeValue(forKey: state.order.removeFirst())
            }
        }
    }

    private func key(for source: Data, codec: StdKitCompressionCodec) -> CacheKey? {
        SourceIdentity(source).map { CacheKey(identity: $0, codec: codec) }
    }

    private struct CacheKey: Hashable {
        let identity: SourceIdentity
        let codec: StdKitCompressionCodec
    }
}

@safe
public struct StdKitClient: Sendable {
    public init() {}

    let listingCache = TarCache()
}

extension URL {
    func fileContents() throws -> Data {
        do {
            return try Data(contentsOf: self, options: [.mappedIfSafe])
        } catch {
            return try File(path: Path(string: path), volume: FoundationVolume()).read()
        }
    }

    public func fileContents(limitedTo limit: UInt64) throws -> Data {
        if limit > 0 {
            let values = try? resourceValues(forKeys: [.fileSizeKey])
            if let count = values?.fileSize, count >= 0, UInt64(count) > limit {
                throw overLimit(count: count, limit: limit)
            }
        }
        let data = try fileContents()

        if limit > 0, UInt64(data.count) > limit {
            throw overLimit(count: data.count, limit: limit)
        }
        return data
    }

    private func overLimit(count: Int, limit: UInt64) -> StdKitError {
        .resourceLimit("Archive size \(count) bytes exceeds the input ceiling of \(limit) bytes.")
    }

    public func archiveInputData(execution: StdKitExecutionPreferences) throws -> Data {
        if let joined = try VolumeSet.image(at: self, execution: execution) {
            return joined
        }
        return try fileContents(limitedTo: execution.maxArchiveInputBytes)
    }
}

public enum SessionVerb: String, Sendable, CaseIterable {
    case encode = "encode"
    case decode = "decode"
}

@MemberwiseInit
public struct StdKitSessionPair: Hashable, Sendable {
    public let component: String
    public let verb: SessionVerb
}

public enum StdKitSession {
    public static func stream(
        _ pair: StdKitSessionPair,
        source: URL,
        destination: URL,
        maxOutput: UInt64,
        provider: UInt64 = 0,
        context: String,
    ) throws -> UInt64 {
        try StdKitABIValidator.ensure()
        return try Logs.withSpan("engine.session.stream", category: .engine) { _ in
            _ = Emission.sweep(near: destination)

            let staging = Emission.stagingURL(near: destination)
            do {
                let written = try StdKitCallExecutor.shared.submit {
                    try unsafe pump(
                        pair: pair,
                        source: source,
                        destination: staging,
                        maxOutput: maxOutput,
                        provider: provider,
                        context: context,
                    )
                }
                try Emission.publish(staging, over: destination)
                return written
            } catch {
                try? Emission.discard(staging)
                throw error
            }
        }
    }

    private static func trimmedOffer(
        _ storage: UnsafeMutableRawBufferPointer,
        offered: Int,
    ) -> Int? {
        var detailStatus: UInt32 = 0
        var shortfall: UInt64 = 0
        _ = unsafe stdk_session_failure(storage.baseAddress, &detailStatus, &shortfall)
        let trim = Int(clamping: shortfall)
        let width = offered - trim
        guard trim > 0, width > 0 else { return nil }

        return width
    }

    private static let maxStorageBytes = UInt64(1 << 30)
    private static let inputWindow = 131_064
    private static let outputWindow = 128 << 10

    @unsafe
    private static func pump(
        pair: StdKitSessionPair,
        source: URL,
        destination: URL,
        maxOutput: UInt64,
        provider: UInt64,
        context: String,
    ) throws -> UInt64 {
        let providerStatus = stdk_bridge_set_provider(UInt32(clamping: provider))
        guard providerStatus == StdKitStatusCode.ok.rawValue else {
            throw StdKitError.unsupportedOperation(
                "\(context): the \(provider) engine provider is unavailable.",
            )
        }

        let storage = try unsafe createStorage(pair: pair, maxOutput: maxOutput, context: context)

        defer {
            _ = unsafe stdk_session_destroy(storage.baseAddress)
            unsafe storage.deallocate()
        }

        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        FileManager.default.createFile(atPath: destination.fileSystemPath, contents: nil)
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }

        let chunk = inputWindow
        let inputStorage = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: chunk)
        defer { unsafe inputStorage.deallocate() }
        let outputStorage = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: outputWindow)
        defer { unsafe outputStorage.deallocate() }
        let countsStorage = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 2)
        defer { unsafe countsStorage.deallocate() }
        let statePointer = UnsafeMutablePointer<Int32>.allocate(capacity: 1)
        defer { unsafe statePointer.deallocate() }
        guard let inputBase = inputStorage.baseAddress, let outputBase = outputStorage.baseAddress else {
            throw StdKitError.internalFailure("\(context): pump buffers have no storage.")
        }

        var sink = unsafe PumpSink(
            output: output,
            outputBase: outputBase,
            maxOutput: maxOutput,
            context: context,
        )

        var inputLength = 0
        var inputOffset = 0
        var inputExhausted = false

        var offerLimit = Int.max

        while true {
            if inputOffset == inputLength, !inputExhausted {
                let data = try input.read(upToCount: chunk) ?? Data()
                inputLength = data.count
                inputOffset = 0
                offerLimit = Int.max
                if inputLength > 0 {
                    _ = unsafe inputStorage.initialize(from: data)
                } else {
                    inputExhausted = true
                }
            }
            let endOfInput = inputExhausted && inputOffset == inputLength
            let offered = min(inputLength - inputOffset, offerLimit)
            unsafe countsStorage[0] = 0
            unsafe countsStorage[1] = 0
            unsafe statePointer.pointee = 0

            let status = unsafe stdk_session_step(
                storage.baseAddress,
                inputBase.advanced(by: inputOffset),
                UInt64(offered),
                outputBase,
                UInt64(outputStorage.count),
                endOfInput ? 1 : 0,
                countsStorage.baseAddress,
                statePointer,
            )

            guard status == 0 else {
                if status == StdKitStatusCode.insufficientCapacity.rawValue,
                   let width = unsafe trimmedOffer(storage, offered: offered) {
                    offerLimit = width
                    continue
                }
                throw StdKitError.from(status: status, context: context)
            }

            offerLimit = Int.max

            let consumed = Int(clamping: unsafe countsStorage[0])
            guard consumed <= offered else {
                throw StdKitError.internalFailure("\(context): session consumed \(consumed) bytes past its \(offered)-byte window.")
            }

            inputOffset += consumed
            let produced = Int(clamping: unsafe countsStorage[1])

            guard produced <= outputStorage.count else {
                throw StdKitError.internalFailure("\(context): session produced \(produced) bytes past its \(outputStorage.count)-byte window.")
            }

            if produced > 0 {
                try unsafe sink.write(produced)
            }

            let state = unsafe statePointer.pointee
            if state == 1 { return unsafe sink.producedTotal }

            if state == -1 {
                throw StdKitError.internalFailure("\(context): session failed without a status.")
            }

            try checkProgress(
                consumed: consumed,
                produced: produced,
                endOfInput: endOfInput,
                hasPendingInput: inputOffset < inputLength,
                context: context,
            )
        }
    }

    private static func pairName(_ pair: StdKitSessionPair) -> String {
        "\(pair.component)/\(pair.verb.rawValue)"
    }

    private static func unsupported(_ pair: StdKitSessionPair, context: String) -> StdKitError {
        .unsupportedOperation(
            "StdK exposes no session for \(pairName(pair)) during \(context).",
        )
    }

    private static func supportsSession(_ pair: StdKitSessionPair) -> Bool {
        let wanted = pairName(pair)
        let catalog = unsafe String(cString: stdk_session_catalog())

        return catalog.split(separator: ",").contains { segment in
            let name = segment.split(separator: ":").last.map(String.init) ?? ""
            return name == wanted || name.hasSuffix("/" + wanted)
        }
    }

    @unsafe
    private static func createStorage(
        pair: StdKitSessionPair,
        maxOutput: UInt64,
        context: String,
    ) throws -> UnsafeMutableRawBufferPointer {
        guard supportsSession(pair) else {
            throw unsupported(pair, context: context)
        }

        let storageSize = unsafe stdk_session_storage(pair.component, pair.verb.rawValue)
        guard storageSize > 0 else {
            throw unsupported(pair, context: context)
        }
        guard storageSize <= maxStorageBytes else {
            throw StdKitError.resourceLimit(
                "\(context): session storage demand \(storageSize) bytes exceeds the sanity ceiling.",
            )
        }

        let storage = UnsafeMutableRawBufferPointer.allocate(
            byteCount: Int(clamping: storageSize),
            alignment: 16,
        )
        do {
            let ceiling = maxOutput > 0 ? maxOutput : UInt64.max

            let outputCeiling = pair.verb == .encode ? ceiling : UInt64.max
            let decodedCeiling = pair.verb == .encode ? UInt64.max : ceiling
            let createStatus = unsafe stdk_session_bounded(
                pair.component,
                pair.verb.rawValue,
                storage.baseAddress,
                UInt64(storage.count),
                outputCeiling,
                decodedCeiling,
                UInt64.max,
                UInt64.max,
            )
            guard createStatus == 0 else {
                throw StdKitError.from(status: createStatus, context: context)
            }
        } catch {
            unsafe storage.deallocate()
            throw error
        }
        return unsafe storage
    }

    @unsafe
    private struct PumpSink {
        let output: FileHandle
        let outputBase: UnsafeMutablePointer<UInt8>
        var producedTotal: UInt64 = 0
        let maxOutput: UInt64
        let context: String

        mutating func write(_ produced: Int) throws {
            let limit = unsafe maxOutput
            let reason = unsafe context
            let handle = unsafe output
            let total = unsafe producedTotal.addingClamped(UInt64(produced))
            unsafe producedTotal = total
            if limit > 0, total > limit {
                throw StdKitError.resourceLimit(
                    "\(reason): streamed output exceeds the \(limit)-byte limit.",
                )
            }
            let producedData = unsafe Data(bytes: outputBase, count: produced)
            try handle.write(contentsOf: producedData)
        }
    }

    private static func checkProgress(
        consumed: Int,
        produced: Int,
        endOfInput: Bool,
        hasPendingInput: Bool,
        context: String,
    ) throws {
        guard consumed == 0, produced == 0 else { return }

        if endOfInput {
            throw StdKitError.invalidData("\(context): stream ended without a complete member.")
        }
        if hasPendingInput {
            throw StdKitError.internalFailure(
                "\(context): session made no progress with input available.",
            )
        }
    }
}
