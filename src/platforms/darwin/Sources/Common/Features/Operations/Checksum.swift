public import Backend
public import Foundation
public import Observation
public import Shared
import Macros
import Substrate

#if canImport(AppKit)
    package import SwiftUI
    import AppKit
    import Design
#endif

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
        let separators: Set<Character> = [":", "-", " "]
        value = String(value.filter { !separators.contains($0) })
        guard !value.isEmpty, value.utf8.allSatisfy(isHexByte) else { return nil }

        return value.lowercased()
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

#if canImport(AppKit)
    @MemberwiseInit
    package struct ChecksumSheet: View {
        @Bindable package var model: ChecksumModel
        let onDismiss: () -> Void

        package var body: some View {
            SheetFrame(
                title: #localized("checksum.title"),
                subject: model.fileURL?.lastPathComponent,
                primaryTitle: #localized("checksum.compute"),
                isPrimaryEnabled: model.canRun,
                onPrimary: { model.run() },
                onCancel: {
                    model.dismiss()
                    onDismiss()
                },
            ) {
                EmptyView()
            } content: {
                fileSection
                digestSection
                keySection
                referenceSection
            }
            .modifier(Sizing(width: Dimensions.OperationSheet.width))
            .accessibilityIdentifier("checksum.root")
        }

        private var fileSection: some View {
            Section {
                ValueRow {
                    Text(verbatim: model.fileURL?.lastPathComponent ?? #localized("checksum.file"))
                        .lineLimit(1)
                        .truncationMode(.middle)
                } caption: {
                    if let path = model.fileURL?.path {
                        Text(verbatim: path)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                } trailing: {
                    Button(#localized("checksum.chooseFile")) {
                        model.chooseFile()
                    }
                    .accessibilityIdentifier("checksum.file.choose")
                }
                .accessibilityIdentifier("checksum.file")
            }
        }

        private var digestSection: some View {
            Section {
                ForEach(model.algorithms) { algorithm in
                    LabeledContent(algorithm.displayName) {
                        digestValue(algorithm)
                    }
                    .accessibilityIdentifier("checksum.digest.\(algorithm.rawValue)")
                }
            }
        }

        private func digestValue(_ algorithm: StdKitDigestAlgorithm) -> some View {
            HStack(spacing: Dimensions.Layout.base) {
                Text(verbatim: model.results[algorithm] ?? "—")
                    .font(.system(.body, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)

                Button {
                    copy(model.results[algorithm] ?? "")
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .disabled(model.results[algorithm] == nil)
                .accessibilityLabel(#localized("command.copy"))
                .accessibilityIdentifier("checksum.copy.\(algorithm.rawValue)")
            }
        }

        private var keySection: some View {
            Section {
                SecureField(#localized("checksum.hmacKey"), text: $model.key)
                    .accessibilityIdentifier("checksum.hmacKey")

                if model.showsKeyError {
                    Text(#localized("checksum.keyTooLong", StdKitEncryptionOptions.maxPasswordLength))
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("checksum.keyError")
                }
            } footer: {
                Text(#localized("checksum.hmacKeyHint"))
            }
        }

        private var referenceSection: some View {
            Section {
                TextField(#localized("checksum.reference"), text: $model.reference)
                    .accessibilityIdentifier("checksum.reference")

                if model.hasInvalidReference {
                    Text(#localized("checksum.referenceInvalid"))
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("checksum.referenceInvalid")
                }

                if let verdict = model.referenceVerdict {
                    Text(
                        verdict.matches
                            ? #localized("checksum.match", verdict.algorithm.displayName)
                            : #localized("checksum.mismatch", verdict.algorithm.displayName),
                    )
                    .accessibilityIdentifier("checksum.verdict")
                }

                if let failure = model.failure {
                    Text(failure.message)
                        .foregroundStyle(Palette.destructive)
                        .accessibilityIdentifier("checksum.error")
                }
            } footer: {
                Text(#localized("checksum.referenceHint"))
            }
        }

        private func copy(_ value: String) {
            guard !value.isEmpty else { return }

            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(value, forType: .string)
        }
    }
#endif
