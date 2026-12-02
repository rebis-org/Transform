public import Foundation
import Macros
import Substrate

public enum StdKitArchiveEntryKind: String, Equatable, Sendable {
    case file = "file"
    case directory = "directory"
    case symlink = "symlink"
    case hardlink = "hardlink"
}

@MemberwiseInit
public struct StdKitArchiveEntry: Equatable, Sendable {
    public var path: String
    public var kind: StdKitArchiveEntryKind
    public var content: Data?
    public var linkName: String?
    public var modificationTime: UInt64?

    public var mode: UInt64?
}

@MemberwiseInit
public struct StdKitListedEntry: Equatable, Sendable {
    public var name: String
    public var kind: StdKitArchiveEntryKind?

    public var size: UInt64?
    public var compressedSize: UInt64?
    public var compressionMethod: String?
    public var isDirectory: Bool?
    public var linkName: String?
    public var modificationTime: UInt64?
    public var isEncrypted: Bool = false
}

public enum StdKitFlateContainer: String, CaseIterable, Sendable {
    case raw = "raw"
    case gzip = "gzip"
    case zlib = "zlib"
}

public enum StdKitDeflateStrategy: UInt64, CaseIterable, Codable, Sendable {
    case stored = 1
    case fixed = 2
    case huffmanOnly = 3
    case rle = 4
}

public enum StdKitZstdStrategy: UInt64, CaseIterable, Codable, Sendable {
    case greedy = 1
    case lazy2 = 2
    case optimal = 3
}

public enum StdKitXZFilter: UInt64, CaseIterable, Codable, Sendable {
    case delta = 1
    case x86 = 2
    case ppc = 3
    case ia64 = 4
    case arm = 5
    case armt = 6
    case sparc = 7
    case arm64 = 8
    case riscv = 9
}

@MemberwiseInit
public struct StdKitFlateCompressionOptions: Equatable, Sendable, Codable {
    public var good: UInt64 = 8
    public var nice: UInt64 = 32
    public var lazy: UInt64 = 4
    public var chain: UInt64 = 32
    public var optimal: UInt64 = 0
    public var strategy: StdKitDeflateStrategy?
}

@MemberwiseInit
public struct StdKitZIPExtractionOptions: Equatable, Sendable, Codable {
    public var allowBackslashes: Bool = false
    public var stripComponents: UInt64 = 0
    public var password: String?
}

@MemberwiseInit
public struct StdKitTARExtractionOptions: Equatable, Sendable, Codable {
    public var stripComponents: UInt64 = 0
    public var excludeEmptyDirectories: Bool = false
    public var ignoreModes: Bool = false
}

@MemberwiseInit
public struct StdKitDecompressionOptions: Equatable, Sendable, Codable {
    public var windowLength: UInt64 = 8_388_608
    public var zstdDictionary: Data = .init()

    public var ppmdUnpackSize: UInt64?

    public var deltaDistance: UInt64?
    public var bcjKind: UInt64?
    public var bcjStartOffset: UInt64?

    public var bcj2: StdKitBcj2DecodingOptions?

    var windowSize: UInt64 {
        StdKitClient.clampedCodecWindow(windowLength)
    }
}

@MemberwiseInit
public struct StdKitBcj2DecodingOptions: Equatable, Sendable, Codable {
    public var callStream: Data = .init()
    public var jumpStream: Data = .init()
    public var rcStream: Data = .init()
    public var unpackedSize: UInt64 = 0
}

public enum StdKitCompressionCodec: String, Sendable {
    case flate = "flate"
    case xz = "xz"
    case zstd = "zstd"
    case lzma = "lzma"
    case lzma2 = "lzma2"
    case bzip2 = "bzip2"
    case zlib = "zlib"
    case lz4 = "lz4"
    case brotli = "brotli"
    case lzo = "lzo"
    case ppmd = "ppmd"
    case delta = "delta"
    case bcj = "bcj"

    case bcj2 = "bcj2"
}

@MemberwiseInit
public struct StdKitEncryptionOptions: Equatable, Sendable, Codable {
    public static let maxPasswordLength = 1_024
    public var password: String = ""
    public var algorithm: UInt64 = 0
    public var kdfRoundsLimit: UInt64 = 0
    public var passwordLifetime: UInt64 = 0
}

@MemberwiseInit
public struct StdKitLz4CompressionOptions: Equatable, Sendable, Codable {
    public static let blockSizes: [UInt64] = [65_536, 262_144, 1_048_576, 4_194_304]

    public var blockSize: UInt64 = 4_194_304
    public var blockChecksum: Bool = false
    public var contentChecksum: Bool = true
    public var acceleration: UInt64 = 1
    public var searchDepth: UInt64 = 0
}

@MemberwiseInit
public struct StdKitBzip2CompressionOptions: Equatable, Sendable, Codable {
    public var blockSize: UInt64 = 900_000
}

@MemberwiseInit
public struct StdKitSevenZipCompressionOptions: Equatable, Sendable, Codable {
    public var method: Int?

    public var headerEncode: UInt64?
}

@MemberwiseInit
public struct StdKitGzipMetadataOptions: Equatable, Sendable, Codable {
    public var modificationTime: UInt64 = 0
    public var extraFlags: UInt64 = 0
    public var operatingSystem: UInt64 = 255
    public var text: UInt64 = 0
    public var headerCRC: UInt64 = 0
    public var extra: Data = .init()
    public var name: String = ""
    public var comment: String = ""
}

@MemberwiseInit
public struct StdKitZstdCompressionOptions: Equatable, Sendable, Codable {
    public var window: UInt64 = 0
    public var hashBits: UInt64 = 0
    public var maxChain: UInt64 = 0
    public var niceLen: UInt64 = 0
    public var searchWindow: UInt64 = 0
    public var lazy: UInt64 = 0
    public var skipInteriorInsert: UInt64 = 0
    public var doubleHash: UInt64 = 0
    public var rowMatch: UInt64 = 0
    public var strategy: StdKitZstdStrategy?

    public var entropy: Bool?
    public var dictionary: Data = .init()

    public var seekableFrameSize: UInt64?
}

@MemberwiseInit
public struct StdKitLzmaCompressionOptions: Equatable, Sendable, Codable {
    public var dictionary: UInt64 = 0
    public var matchFinderDepth: UInt64 = 0
    public var lazy: UInt64 = 0
    public var niceLen: UInt64 = 0
    public var matchFinder: UInt64 = 0
}

@MemberwiseInit
public struct StdKitXZCompressionOptions: Equatable, Sendable, Codable {
    public var check: UInt64 = 0
    public var filters: UInt64 = 0

    public var blockSize: UInt64?
    public var deltaDistance: UInt64?
}

@MemberwiseInit
public struct StdKitBrotliCompressionOptions: Equatable, Sendable, Codable {
    public var quality: UInt64 = 5
}

@MemberwiseInit
public struct StdKitRARCompressionOptions: Equatable, Sendable, Codable {
    public static let storeMethod: UInt64 = 0
    public static let maxRecoveryPercent: UInt64 = 1_000

    public var method: UInt64 = 3

    public var encryptHeaders: Bool = false

    public var recoveryPercent: UInt64 = 0
}

@MemberwiseInit
public struct StdKitPpmdCompressionOptions: Equatable, Sendable, Codable {
    public static let orderRange = 2 ... 64 as ClosedRange<UInt64>

    public var order: UInt64 = 6

    public var memory: UInt64 = 1 << 24
}

@MemberwiseInit
public struct StdKitBcjCompressionOptions: Equatable, Sendable, Codable {
    public static let kindRange = 0x04 ... 0x0B as ClosedRange<UInt64>

    public var kind: UInt64 = Self.kindRange.lowerBound
    public var startOffset: UInt64 = 0
}

@MemberwiseInit
public struct StdKitDeltaCompressionOptions: Equatable, Sendable, Codable {
    public var distance: UInt64 = 1
}

@MemberwiseInit
public struct StdKitExtractionOutcome: Sendable, Equatable {
    public var destination: URL
    public var writtenURLs: [URL]

    public var nameConflicts: [NameConflict] = []

    public var skippedUnreadablePaths: [String] = []
    public var skippedUnreadableCount: Int = 0
}

@MemberwiseInit
public struct NameConflict: Sendable, Equatable {
    public let entryPath: String
    public let writtenAsPath: String
}

@CaseIdentifiable
public enum StdKitDigestAlgorithm: String, CaseIterable, Identifiable, Sendable {
    case crc32 = "crc32"
    case xxh64 = "xxh64"
    case sha256 = "sha256"
    case hmacSha256 = "hmacSha256"

    private struct Descriptor {
        var displayName: String
        var profile: StdKitID
        var digestByteCount: Int
    }

    private var descriptor: Descriptor {
        switch self {
        case .crc32:
            Descriptor(displayName: "CRC32", profile: .crc32Profile, digestByteCount: 4)

        case .xxh64:
            Descriptor(displayName: "XXH64", profile: .xxh64Profile, digestByteCount: 8)

        case .sha256:
            Descriptor(displayName: "SHA-256", profile: .sha256Profile, digestByteCount: 32)

        case .hmacSha256:
            Descriptor(displayName: "HMAC-SHA-256", profile: .hmacSha256Profile, digestByteCount: 32)
        }
    }

    public var displayName: String { descriptor.displayName }

    var profile: StdKitID { descriptor.profile }

    public var digestByteCount: Int { descriptor.digestByteCount }

    public var requiresKey: Bool { self == .hmacSha256 }
}
