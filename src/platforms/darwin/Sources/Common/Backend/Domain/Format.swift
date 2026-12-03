public import Foundation

// GENERATED from src/common/pipeline/sources/vocabulary/formats.pkl.
// Do not edit by hand.

public enum Format: String, CaseIterable, Codable, Hashable, Sendable {
    case zip = "zip"
    case tar = "tar"
    case tgz = "tgz"
    case tbz2 = "tbz2"
    case txz = "txz"
    case tzst = "tzst"
    case gzip = "gzip"
    case zlib = "zlib"
    case xz = "xz"
    case zstd = "zstd"
    case lzma = "lzma"
    case lzma2 = "lzma2"
    case sevenZip = "sevenZip"
    case rar = "rar"
    case bzip2 = "bzip2"
    case lz4 = "lz4"
    case deflate = "deflate"
    case brotli = "brotli"
    case lzo = "lzo"
    case ppmd = "ppmd"
    case delta = "delta"
    case bcj = "bcj"
    case bcj2 = "bcj2"
    case cpio = "cpio"
    case xar = "xar"
    case pkg = "pkg"
    case xip = "xip"
    case wim = "wim"
    case squashfs = "squashfs"
    case iso = "iso"
    case dwarfs = "dwarfs"
    case apfs = "apfs"

    public init?(pathExtension: String) {
        guard let format = Self.detected(name: "." + pathExtension) else { return nil }

        self = format
    }

    public init?(url: URL) {
        guard let format = Self.detected(name: url.lastPathComponent) else { return nil }

        self = format
    }

    public var preferredExtension: String {
        metadata.preferredExtension
    }

    public var isContainer: Bool {
        metadata.isContainer
    }

    public var supportsPassword: Bool {
        [.zip, .sevenZip, .rar].contains(self)
    }

    private var metadata: Metadata {
        switch self {
        case .zip:
            Metadata(preferredExtension: "zip", isContainer: true, hasVolumeScheme: true, volumeHeadSuffix: ".001", volumeHeadKeepsExtension: true)

        case .tar:
            Metadata(preferredExtension: "tar", isContainer: true, hasVolumeScheme: true, volumeHeadSuffix: ".part1", volumeHeadKeepsExtension: true)

        case .tgz:
            Metadata(preferredExtension: "tgz", isContainer: true, hasVolumeScheme: false, volumeHeadSuffix: nil, volumeHeadKeepsExtension: false)

        case .tbz2:
            Metadata(preferredExtension: "tbz2", isContainer: true, hasVolumeScheme: false, volumeHeadSuffix: nil, volumeHeadKeepsExtension: false)

        case .txz:
            Metadata(preferredExtension: "txz", isContainer: true, hasVolumeScheme: false, volumeHeadSuffix: nil, volumeHeadKeepsExtension: false)

        case .tzst:
            Metadata(preferredExtension: "tzst", isContainer: true, hasVolumeScheme: false, volumeHeadSuffix: nil, volumeHeadKeepsExtension: false)

        case .gzip:
            Metadata(preferredExtension: "gz", isContainer: false, hasVolumeScheme: false, volumeHeadSuffix: nil, volumeHeadKeepsExtension: false)

        case .zlib:
            Metadata(preferredExtension: "zlib", isContainer: false, hasVolumeScheme: false, volumeHeadSuffix: nil, volumeHeadKeepsExtension: false)

        case .xz:
            Metadata(preferredExtension: "xz", isContainer: false, hasVolumeScheme: false, volumeHeadSuffix: nil, volumeHeadKeepsExtension: false)

        case .zstd:
            Metadata(preferredExtension: "zst", isContainer: false, hasVolumeScheme: false, volumeHeadSuffix: nil, volumeHeadKeepsExtension: false)

        case .lzma:
            Metadata(preferredExtension: "lzma", isContainer: false, hasVolumeScheme: false, volumeHeadSuffix: nil, volumeHeadKeepsExtension: false)

        case .lzma2:
            Metadata(preferredExtension: "lzma2", isContainer: false, hasVolumeScheme: false, volumeHeadSuffix: nil, volumeHeadKeepsExtension: false)

        case .sevenZip:
            Metadata(preferredExtension: "7z", isContainer: true, hasVolumeScheme: true, volumeHeadSuffix: ".001", volumeHeadKeepsExtension: true)

        case .rar:
            Metadata(preferredExtension: "rar", isContainer: true, hasVolumeScheme: true, volumeHeadSuffix: ".part1.rar", volumeHeadKeepsExtension: false)

        case .bzip2:
            Metadata(preferredExtension: "bz2", isContainer: false, hasVolumeScheme: false, volumeHeadSuffix: nil, volumeHeadKeepsExtension: false)

        case .lz4:
            Metadata(preferredExtension: "lz4", isContainer: false, hasVolumeScheme: false, volumeHeadSuffix: nil, volumeHeadKeepsExtension: false)

        case .deflate:
            Metadata(preferredExtension: "deflate", isContainer: false, hasVolumeScheme: false, volumeHeadSuffix: nil, volumeHeadKeepsExtension: false)

        case .brotli:
            Metadata(preferredExtension: "br", isContainer: false, hasVolumeScheme: false, volumeHeadSuffix: nil, volumeHeadKeepsExtension: false)

        case .lzo:
            Metadata(preferredExtension: "lzo", isContainer: false, hasVolumeScheme: false, volumeHeadSuffix: nil, volumeHeadKeepsExtension: false)

        case .ppmd:
            Metadata(preferredExtension: "ppmd", isContainer: false, hasVolumeScheme: false, volumeHeadSuffix: nil, volumeHeadKeepsExtension: false)

        case .delta:
            Metadata(preferredExtension: "delta", isContainer: false, hasVolumeScheme: false, volumeHeadSuffix: nil, volumeHeadKeepsExtension: false)

        case .bcj:
            Metadata(preferredExtension: "bcj", isContainer: false, hasVolumeScheme: false, volumeHeadSuffix: nil, volumeHeadKeepsExtension: false)

        case .bcj2:
            Metadata(preferredExtension: "bcj2", isContainer: false, hasVolumeScheme: false, volumeHeadSuffix: nil, volumeHeadKeepsExtension: false)

        case .cpio:
            Metadata(preferredExtension: "cpio", isContainer: true, hasVolumeScheme: false, volumeHeadSuffix: nil, volumeHeadKeepsExtension: false)

        case .xar:
            Metadata(preferredExtension: "xar", isContainer: true, hasVolumeScheme: false, volumeHeadSuffix: nil, volumeHeadKeepsExtension: false)

        case .pkg:
            Metadata(preferredExtension: "pkg", isContainer: true, hasVolumeScheme: false, volumeHeadSuffix: nil, volumeHeadKeepsExtension: false)

        case .xip:
            Metadata(preferredExtension: "xip", isContainer: true, hasVolumeScheme: false, volumeHeadSuffix: nil, volumeHeadKeepsExtension: false)

        case .wim:
            Metadata(preferredExtension: "wim", isContainer: true, hasVolumeScheme: true, volumeHeadSuffix: nil, volumeHeadKeepsExtension: false)

        case .squashfs:
            Metadata(preferredExtension: "squashfs", isContainer: true, hasVolumeScheme: false, volumeHeadSuffix: nil, volumeHeadKeepsExtension: false)

        case .iso:
            Metadata(preferredExtension: "iso", isContainer: true, hasVolumeScheme: false, volumeHeadSuffix: nil, volumeHeadKeepsExtension: false)

        case .dwarfs:
            Metadata(preferredExtension: "dwarfs", isContainer: true, hasVolumeScheme: false, volumeHeadSuffix: nil, volumeHeadKeepsExtension: false)

        case .apfs:
            Metadata(preferredExtension: "apfs", isContainer: true, hasVolumeScheme: false, volumeHeadSuffix: nil, volumeHeadKeepsExtension: false)
        }
    }

    private struct Metadata {
        let preferredExtension: String
        let isContainer: Bool
        let hasVolumeScheme: Bool
        let volumeHeadSuffix: String?
        let volumeHeadKeepsExtension: Bool
    }

    public var hasVolumeScheme: Bool {
        metadata.hasVolumeScheme
    }

    public var volumeHeadSuffix: String? {
        metadata.volumeHeadSuffix
    }

    public var volumeHeadKeepsExtension: Bool {
        metadata.volumeHeadKeepsExtension
    }
}
