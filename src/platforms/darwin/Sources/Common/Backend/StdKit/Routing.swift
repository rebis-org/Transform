public import Foundation
internal import kernel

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

extension ArchiveContainer {
    static let zip = Self(
        name: "zip",
        profile: .zipProfile,
        kernelFormat: KERNEL_FORMAT_ZIP,
        wrapping: nil,
        readsThroughKernel: false,
        forwardsListing: false,
        splitCreation: true,
        editable: true,
    )

    static let tar = Self(
        name: "tar",
        profile: .tarProfile,
        kernelFormat: KERNEL_FORMAT_TAR,
        wrapping: nil,
        readsThroughKernel: false,
        forwardsListing: false,
        splitCreation: true,
        editable: true,
    )

    static let tgz = Self(
        name: "tar",
        profile: .tarProfile,
        kernelFormat: KERNEL_FORMAT_TAR,
        wrapping: .flate(.gzip),
        readsThroughKernel: false,
        forwardsListing: false,
        splitCreation: false,
        editable: false,
    )

    static let tbz2 = Self(
        name: "tar",
        profile: .tarProfile,
        kernelFormat: KERNEL_FORMAT_TAR,
        wrapping: .codec(.bzip2),
        readsThroughKernel: false,
        forwardsListing: false,
        splitCreation: false,
        editable: false,
    )

    static let txz = Self(
        name: "tar",
        profile: .tarProfile,
        kernelFormat: KERNEL_FORMAT_TAR,
        wrapping: .codec(.xz),
        readsThroughKernel: false,
        forwardsListing: false,
        splitCreation: false,
        editable: false,
    )

    static let tzst = Self(
        name: "tar",
        profile: .tarProfile,
        kernelFormat: KERNEL_FORMAT_TAR,
        wrapping: .codec(.zstd),
        readsThroughKernel: false,
        forwardsListing: false,
        splitCreation: false,
        editable: false,
    )

    static let sevenZip = Self(
        name: "7z",
        profile: .sevenZipProfile,
        kernelFormat: KERNEL_FORMAT_SEVENZIP,
        wrapping: nil,
        readsThroughKernel: false,
        forwardsListing: false,
        splitCreation: true,
        editable: false,
    )

    static let rar = Self(
        name: "rar",
        profile: .rarProfile,
        kernelFormat: KERNEL_FORMAT_RAR,
        wrapping: nil,
        readsThroughKernel: false,
        forwardsListing: false,
        splitCreation: true,
        editable: false,
    )

    static let cpio = Self(
        name: "cpio",
        profile: .cpioProfile,
        kernelFormat: KERNEL_FORMAT_CPIO,
        wrapping: nil,
        readsThroughKernel: false,
        forwardsListing: false,
        splitCreation: false,
        editable: false,
    )

    static let xar = Self(
        name: "xar",
        profile: .xarProfile,
        kernelFormat: KERNEL_FORMAT_XAR,
        wrapping: nil,
        readsThroughKernel: false,
        forwardsListing: true,
        splitCreation: false,
        editable: false,
    )

    static let pkg = Self(
        name: "pkg",
        profile: .pkgProfile,
        kernelFormat: KERNEL_FORMAT_PKG,
        wrapping: nil,
        readsThroughKernel: false,
        forwardsListing: true,
        splitCreation: false,
        editable: false,
    )

    static let xip = Self(
        name: "xip",
        profile: .xipProfile,
        kernelFormat: KERNEL_FORMAT_XIP,
        wrapping: nil,
        readsThroughKernel: false,
        forwardsListing: true,
        splitCreation: false,
        editable: false,
    )

    static let wim = Self(
        name: "wim",
        profile: .wimProfile,
        kernelFormat: KERNEL_FORMAT_WIM,
        wrapping: nil,
        readsThroughKernel: false,
        forwardsListing: true,
        splitCreation: true,
        editable: false,
    )

    static let squashfs = Self(
        name: "squashfs",
        profile: .squashfsProfile,
        kernelFormat: KERNEL_FORMAT_SQUASHFS,
        wrapping: nil,
        readsThroughKernel: false,
        forwardsListing: true,
        splitCreation: false,
        editable: false,
    )

    static let iso = Self(
        name: "iso",
        profile: .isoProfile,
        kernelFormat: KERNEL_FORMAT_ISO,
        wrapping: nil,
        readsThroughKernel: true,
        forwardsListing: false,
        splitCreation: false,
        editable: false,
    )

    static let dwarfs = Self(
        name: "dwarfs",
        profile: .dwarfsProfile,
        kernelFormat: KERNEL_FORMAT_DWARFS,
        wrapping: nil,
        readsThroughKernel: false,
        forwardsListing: true,
        splitCreation: false,
        editable: false,
    )

    static let apfs = Self(
        name: "apfs",
        profile: .apfsProfile,
        kernelFormat: KERNEL_FORMAT_APFS,
        wrapping: nil,
        readsThroughKernel: false,
        forwardsListing: true,
        splitCreation: false,
        editable: false,
    )
}

extension Format {
    private static let routes: [Self: FormatRoute] = [
        .apfs: .container(.apfs),
        .bcj: .payload(PayloadCodec(codec: .bcj)),
        .bcj2: .payload(PayloadCodec(codec: .bcj2)),
        .brotli: .payload(PayloadCodec(codec: .brotli)),
        .bzip2: .payload(PayloadCodec(codec: .bzip2)),
        .cpio: .container(.cpio),
        .deflate: .payload(PayloadCodec(codec: .flate)),
        .delta: .payload(PayloadCodec(codec: .delta)),
        .dwarfs: .container(.dwarfs),
        .gzip: .payload(PayloadCodec(codec: .flate, container: .gzip)),
        .iso: .container(.iso),
        .lz4: .payload(PayloadCodec(codec: .lz4)),
        .lzma: .payload(PayloadCodec(codec: .lzma)),
        .lzma2: .payload(PayloadCodec(codec: .lzma2)),
        .lzo: .payload(PayloadCodec(codec: .lzo)),
        .pkg: .container(.pkg),
        .ppmd: .payload(PayloadCodec(codec: .ppmd)),
        .rar: .container(.rar),
        .sevenZip: .container(.sevenZip),
        .squashfs: .container(.squashfs),
        .tar: .container(.tar),
        .tbz2: .container(.tbz2),
        .tgz: .container(.tgz),
        .txz: .container(.txz),
        .tzst: .container(.tzst),
        .wim: .container(.wim),
        .xar: .container(.xar),
        .xip: .container(.xip),
        .xz: .payload(PayloadCodec(codec: .xz)),
        .zip: .container(.zip),
        .zlib: .payload(PayloadCodec(codec: .zlib)),
        .zstd: .payload(PayloadCodec(codec: .zstd)),
    ]

    var route: FormatRoute {
        guard let route = Self.routes[self] else {
            preconditionFailure("A format without a route is a projection defect.")
        }

        return route
    }
}

public enum Signature {
    public static func format(from data: Data) -> Format? {
        let view = data.span.extracting(first: window)
        return MagicSignature.table.first { $0.matches(view) }?.format
    }

    public static let window = MagicSignature.table.map(\.reach).max() ?? 0
}

private struct MagicSignature {
    let offset: Int
    let magic: [UInt8]
    let format: Format

    var reach: Int {
        offset + magic.count
    }

    static let table: [Self] = [
        Self(offset: 0, magic: [0x50, 0x4B, 0x03, 0x04], format: .zip),
        Self(offset: 0, magic: [0x50, 0x4B, 0x05, 0x06], format: .zip),
        Self(offset: 0, magic: [0x50, 0x4B, 0x07, 0x08], format: .zip),
        Self(offset: 0, magic: [0x1F, 0x8B], format: .gzip),
        Self(offset: 257, magic: [0x75, 0x73, 0x74, 0x61, 0x72], format: .tar),
        Self(offset: 0, magic: [0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00], format: .xz),
        Self(offset: 0, magic: [0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C], format: .sevenZip),
        Self(offset: 0, magic: [0x28, 0xB5, 0x2F, 0xFD], format: .zstd),
        Self(offset: 0, magic: [0x5D, 0x00, 0x00], format: .lzma),
        Self(offset: 0, magic: [0x78, 0x01], format: .zlib),
        Self(offset: 0, magic: [0x78, 0x9C], format: .zlib),
        Self(offset: 0, magic: [0x78, 0xDA], format: .zlib),
        Self(offset: 0, magic: [0x52, 0x61, 0x72, 0x21], format: .rar),
        Self(offset: 0, magic: [0x30, 0x37, 0x30, 0x37, 0x30, 0x31], format: .cpio),
        Self(offset: 0, magic: [0x30, 0x37, 0x30, 0x37, 0x30, 0x32], format: .cpio),
        Self(offset: 0, magic: [0x30, 0x37, 0x30, 0x37, 0x30, 0x37], format: .cpio),
        Self(offset: 0, magic: [0xC7, 0x71], format: .cpio),
        Self(offset: 0, magic: [0x71, 0xC7], format: .cpio),
        Self(offset: 32_768, magic: [0x01, 0x43, 0x44, 0x30, 0x30, 0x31], format: .iso),
        Self(offset: 0, magic: [0x4D, 0x53, 0x57, 0x49, 0x4D, 0x00, 0x00, 0x00], format: .wim),
        Self(offset: 0, magic: [0x68, 0x73, 0x71, 0x73], format: .squashfs),
        Self(offset: 0, magic: [0x44, 0x57, 0x41, 0x52, 0x46, 0x53], format: .dwarfs),
        Self(offset: 0, magic: [0x4E, 0x58, 0x53, 0x42], format: .apfs),
        Self(offset: 0, magic: [0x42, 0x5A, 0x68], format: .bzip2),
        Self(offset: 0, magic: [0x04, 0x22, 0x4D, 0x18], format: .lz4),
    ]

    func matches(_ bytes: Span<UInt8>) -> Bool {
        guard bytes.count >= reach else { return false }

        for index in magic.indices where bytes[offset + index] != magic[index] {
            return false
        }
        return true
    }
}
