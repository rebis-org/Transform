public import Backend
public import Foundation
public import Observation
public import Shared
import Macros
import Substrate

enum ChecksumReference {
    @MemberwiseEquatable
    struct Verdict: Equatable {
        let algorithm: StdKitDigestAlgorithm
        let matches: Bool
    }

    static func normalize(_ text: borrowing String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var value = trimmed
        if let equals = value.lastIndex(of: "=") {
            value = String(value[value.index(after: equals)...])
        }
        value = value.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? value
        if value.lowercased().hasPrefix("0x") {
            value = String(value.dropFirst(2))
        }
        value = strippingSeparators(value)
        guard !value.isEmpty, isHex(value) else { return nil }

        return value.lowercased()
    }

    private static func strippingSeparators(_ value: String) -> String {
        if #available(macOS 26, iOS 26, *) {
            let span = value.utf8Span.span
            var bytes: [UInt8] = []
            bytes.reserveCapacity(span.count)
            for index in span.indices {
                let byte = span[index]
                if byte != 0x3A, byte != 0x2D, byte != 0x20 {
                    bytes.append(byte)
                }
            }
            return String(decoding: bytes, as: UTF8.self)
        }
        let separators: Set<Character> = [":", "-", " "]
        return String(value.filter { !separators.contains($0) })
    }

    private static func isHex(_ value: String) -> Bool {
        if #available(macOS 26, iOS 26, *) {
            let span = value.utf8Span.span
            for index in span.indices where !isHexByte(span[index]) {
                return false
            }
            return true
        }
        return value.utf8.allSatisfy(isHexByte)
    }

    private static func isHexByte(_ byte: UInt8) -> Bool {
        (0x30 ... 0x39).contains(byte)
            || (0x41 ... 0x46).contains(byte)
            || (0x61 ... 0x66).contains(byte)
    }

    static func verdict(
        _ text: borrowing String,
        results: borrowing [StdKitDigestAlgorithm: String],
    ) -> Verdict? {
        guard let normalized = normalize(text) else { return nil }

        let candidates = StdKitDigestAlgorithm.allCases.filter {
            $0.digestByteCount * 2 == normalized.count && results[$0] != nil
        }
        guard let first = candidates.first else { return nil }

        if let match = candidates.first(where: { results[$0]?.lowercased() == normalized }) {
            return Verdict(algorithm: match, matches: true)
        }
        return Verdict(algorithm: first, matches: false)
    }

    static func isInvalid(_ text: borrowing String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && normalize(text) == nil
    }
}

enum ChecksumFailure: Error, Sendable {
    case cancelled
    case read
    case digest(String?)
}

@Client
public struct ChecksumClient: Sendable {
    public var readFile: @Sendable (_ url: URL) throws -> Data = { url in
        try Bookmarks.withScope(to: url) {
            try Data(contentsOf: url, options: [.mappedIfSafe])
        }
    }

    public var digest: @Sendable (_ algorithm: StdKitDigestAlgorithm, _ payload: Data, _ key: String?) throws -> Data = {
        algorithm, payload, key in
        try StdKitClient().digest(
            algorithm,
            of: payload,
            key: key,
            execution: StdKitExecutionPreferences(),
        )
    }

    public static let liveValue = Self()

    @concurrent func digests(
        fileURL: URL,
        algorithms: [StdKitDigestAlgorithm],
        secret: String?,
    ) async throws(ChecksumFailure) -> [StdKitDigestAlgorithm: String] {
        let payload: Data
        do {
            payload = try readFile(fileURL)
        } catch {
            throw .read
        }

        var computed: [StdKitDigestAlgorithm: String] = [:]
        for algorithm in algorithms {
            if Task.isCancelled {
                throw .cancelled
            }
            do {
                computed[algorithm] = try Hex.encode(
                    digest(algorithm, payload, algorithm.requiresKey ? secret : nil),
                )
            } catch let error as StdKitError {
                throw .digest(error.localizedDescription)
            } catch {
                throw .digest(nil)
            }
        }
        return computed
    }
}

@Observable
@MainActor
public final class ChecksumModel: Identifiable {
    public let id = UUID()

    public private(set) var fileURL: URL?
    public private(set) var results: [StdKitDigestAlgorithm: String] = [:]
    public private(set) var isRunning = false
    public private(set) var failure: OperationError?

    public var key = ""
    public var reference = ""

    private let client: ChecksumClient
    private let panel: PanelClient
    private let registry = TaskRegistry<RegistryKey>()

    public enum RegistryKey: Sendable {
        case choose
        case compute
    }

    public init(
        fileURL: URL? = nil,
        client: ChecksumClient = .liveValue,
        panel: PanelClient = .liveValue,
    ) {
        self.fileURL = fileURL
        self.client = client
        self.panel = panel
    }

    public var algorithms: [StdKitDigestAlgorithm] {
        if key.isEmpty { [.crc32, .xxh64, .sha256] } else { [.crc32, .xxh64, .sha256, .hmacSha256] }
    }

    public var canRun: Bool {
        fileURL != nil && !isRunning && !showsKeyError
    }

    public var showsKeyError: Bool {
        key.count > StdKitEncryptionOptions.maxPasswordLength
    }

    public func chooseFile() {
        registry.spawn(.choose, priority: .userInitiated) { [weak self, panel] in
            guard let url = try? await panel.chooseFile() else { return }

            await self?.setFile(url)
        }
    }

    public func setFile(_ url: URL) {
        registry.cancel(.compute)
        fileURL = url
        results = [:]
        failure = nil
    }

    public func run() {
        guard canRun else { return }

        registry.spawn(.compute, priority: .userInitiated) { [weak self] in
            await self?.compute()
        }
    }

    public func cancel() {
        registry.cancel(.compute)
    }

    public func dismiss() {
        cancel()
        key = ""
    }

    var referenceVerdict: ChecksumReference.Verdict? {
        ChecksumReference.verdict(reference, results: results)
    }

    public var hasInvalidReference: Bool {
        ChecksumReference.isInvalid(reference)
    }

    private func compute() async {
        guard let fileURL else { return }

        isRunning = true
        failure = nil
        defer { isRunning = false }

        do {
            results = try await client.digests(
                fileURL: fileURL,
                algorithms: algorithms,
                secret: key.isEmpty ? nil : key,
            )
        } catch {
            switch error {
            case .cancelled:
                break

            case .read:
                failure = OperationError(
                    title: #localized("error.checksumFailed"),
                    message: #localized("checksum.unreadable"),
                )

            case let .digest(message):
                failure = OperationError(
                    title: #localized("error.checksumFailed"),
                    message: message ?? #localized("checksum.unreadable"),
                )
            }
        }
    }
}
