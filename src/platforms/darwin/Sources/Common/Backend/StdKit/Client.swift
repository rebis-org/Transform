public import Foundation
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
        guard let identity = SourceIdentity(source) else { return nil }

        let key = CacheKey(identity: identity, codec: codec)
        return state.withLock { state in
            guard let entry = state.entries[key], entry.source == source else { return nil }

            return entry.decoded
        }
    }

    func insert(_ decoded: Data, for source: Data, codec: StdKitCompressionCodec) {
        guard let identity = SourceIdentity(source) else { return }

        let key = CacheKey(identity: identity, codec: codec)
        state.withLock { state in
            state.entries[key] = (source, decoded)
            state.order.removeAll { $0 == key }
            state.order.append(key)
            while state.order.count > Self.cacheLimit {
                state.entries.removeValue(forKey: state.order.removeFirst())
            }
        }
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
