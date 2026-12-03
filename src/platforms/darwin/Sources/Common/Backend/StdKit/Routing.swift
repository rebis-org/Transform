package import Foundation

internal import kernel
import Macros

enum FormatRoute: Equatable, Sendable {
    case container(ArchiveContainer)
    case payload(PayloadCodec)
}

struct ArchiveContainer: Equatable, Sendable {
    enum Wrapping: Equatable, Sendable {
        case flate(StdKitFlateContainer)
        case codec(StdKitCompressionCodec)
    }

    var name: String
    var profile: StdKitID
    var kernelFormat: kernel_format
    var wrapping: Wrapping?

    var readsThroughKernel: Bool

    var forwardsListing: Bool

    var splitCreation: Bool

    var editable: Bool

    var profileName: String { name }

    var isComposedTar: Bool { wrapping != nil }

    package var decodeSurface: StdKitDecodeSurface {
        wrapping?.codec.decodeSurface ?? []
    }

    func listingData(
        from source: Data,
        decompression: StdKitDecompressionOptions,
        execution: StdKitExecutionPreferences,
    ) throws -> Data {
        guard let wrapping else { return source }

        return try StdKitClient().decode(
            payload: source,
            codec: wrapping.codec,
            container: wrapping.flateContainer?.rawValue,
            options: decompression,
            execution: execution,
        )
    }

    func tarSource(
        from url: URL,
        decompression: StdKitDecompressionOptions,
        execution: StdKitExecutionPreferences,
    ) throws -> Data {
        try listingData(
            from: url.archiveInputData(execution: execution),
            decompression: decompression,
            execution: execution,
        )
    }
}

extension ArchiveContainer.Wrapping {
    var codec: StdKitCompressionCodec {
        switch self {
        case .flate:
            .flate

        case let .codec(codec):
            codec
        }
    }

    var flateContainer: StdKitFlateContainer? {
        if case let .flate(container) = self { container } else { nil }
    }
}

struct PayloadCodec: Equatable, Sendable {
    var codec: StdKitCompressionCodec
    var container: StdKitFlateContainer?

    var decodeSurface: StdKitDecodeSurface {
        codec.decodeSurface
    }
}

@MemberwiseInit
package struct StdKitDecodeSurface: OptionSet, Sendable {
    package let rawValue: Int

    package static let window = Self(rawValue: 1 << 0)
    package static let zstdDictionary = Self(rawValue: 1 << 1)
    package static let ppmdUnpackSize = Self(rawValue: 1 << 2)
    package static let deltaDistance = Self(rawValue: 1 << 3)
    package static let bcjKind = Self(rawValue: 1 << 4)
    package static let bcj2Streams = Self(rawValue: 1 << 5)
}

extension StdKitCompressionCodec {
    package var decodeSurface: StdKitDecodeSurface {
        switch self {
        case .lzma2, .xz:
            .window

        case .zstd:
            [.window, .zstdDictionary]

        case .ppmd:
            .ppmdUnpackSize

        case .delta:
            .deltaDistance

        case .bcj:
            .bcjKind

        case .bcj2:
            .bcj2Streams

        case .brotli, .bzip2, .flate, .lz4, .lzma, .lzo, .zlib:
            []
        }
    }
}

enum FormatOperation: String {
    case create = "Archive creation"
    case browse = "Archive browsing"
    case readEntry = "Entry reads"
    case extract = "Archive extraction"
    case compress = "Single-file compression"
    case decompress = "Single-file decompression"
}

extension Format {
    package static func detect(url: URL, header: Data) -> Format? {
        if let format = Format(url: url) {
            return format
        }
        return Signature.format(from: header)
    }

    public var supportsArchiveCreation: Bool {
        if case .container = route { true } else { false }
    }

    public var isEditableInArchive: Bool {
        containerOrNil?.editable ?? false
    }

    package var decodeSurface: StdKitDecodeSurface {
        switch route {
        case let .container(container):
            container.decodeSurface

        case let .payload(payload):
            payload.decodeSurface
        }
    }

    package var creationCodec: StdKitCompressionCodec? {
        switch route {
        case let .payload(payload):
            payload.codec

        case let .container(container):
            container.wrapping?.codec ?? (container.profile == .zipProfile ? .flate : nil)
        }
    }

    var containerOrNil: ArchiveContainer? {
        if case let .container(container) = route { container } else { nil }
    }

    func container(for operation: FormatOperation) throws -> ArchiveContainer {
        guard case let .container(container) = route else {
            throw unsupported(operation)
        }

        return container
    }

    func payloadCodec(for operation: FormatOperation) throws -> PayloadCodec {
        guard case let .payload(codec) = route else {
            throw unsupported(operation)
        }

        return codec
    }

    private func unsupported(_ operation: FormatOperation) -> StdKitError {
        .unsupportedOperation("\(operation.rawValue) is unsupported for \(rawValue).")
    }
}
