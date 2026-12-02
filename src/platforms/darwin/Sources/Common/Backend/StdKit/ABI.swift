import Library
import Macros

@MemberwiseInit
package struct StdKitID: Equatable, Hashable, Sendable {
    var low: UInt64
    var high: UInt64
}

// GENERATED VOCABULARY BEGIN (make generate vocabulary)
extension StdKitID {
    init(lowSuffix: UInt16, highSuffix: UInt16) {
        self.init(
            low: 0x6E6B_82F0_8D91_0000 | UInt64(lowSuffix),
            high: 0xA7A3_5105_3D6D_0000 | UInt64(highSuffix),
        )
    }
}

extension StdKitID {
    static let query = StdKitID(lowSuffix: 0x0101, highSuffix: 0x1001)
    static let read = StdKitID(lowSuffix: 0x0102, highSuffix: 0x1002)
    static let write = StdKitID(lowSuffix: 0x0103, highSuffix: 0x1003)

    static let source = StdKitID(lowSuffix: 0x0210, highSuffix: 0x2010)
    static let sink = StdKitID(lowSuffix: 0x0211, highSuffix: 0x2011)
    static let profile = StdKitID(lowSuffix: 0x0212, highSuffix: 0x2012)
    static let targetCommand = StdKitID(lowSuffix: 0x0218, highSuffix: 0x2018)
    static let planningBound = StdKitID(lowSuffix: 0x0219, highSuffix: 0x2019)
    static let cryptoProfileParam = StdKitID(lowSuffix: 0x0236, highSuffix: 0x2036)
    static let parameter = StdKitID(lowSuffix: 0x0240, highSuffix: 0x2040)
    static let testEchoProfile = StdKitID(lowSuffix: 0x0401, highSuffix: 0x4001)
    static let deflateProfile = StdKitID(lowSuffix: 0x0403, highSuffix: 0x4003)
    static let gzipProfile = StdKitID(lowSuffix: 0x0404, highSuffix: 0x4004)
    static let tarProfile = StdKitID(lowSuffix: 0x0405, highSuffix: 0x4005)
    static let zipProfile = StdKitID(lowSuffix: 0x0406, highSuffix: 0x4006)
    static let zstdProfile = StdKitID(lowSuffix: 0x0407, highSuffix: 0x4007)
    static let sevenZipProfile = StdKitID(lowSuffix: 0x0408, highSuffix: 0x4008)
    static let bzip2Profile = StdKitID(lowSuffix: 0x0409, highSuffix: 0x4009)
    static let lzmaProfile = StdKitID(lowSuffix: 0x040A, highSuffix: 0x400A)
    static let lzmaFileProfile = StdKitID(lowSuffix: 0x040B, highSuffix: 0x400B)
    static let lzma2Profile = StdKitID(lowSuffix: 0x040C, highSuffix: 0x400C)
    static let xzProfile = StdKitID(lowSuffix: 0x040D, highSuffix: 0x400D)
    static let rarProfile = StdKitID(lowSuffix: 0x040F, highSuffix: 0x400F)
    static let cryptoProfile = StdKitID(lowSuffix: 0x0410, highSuffix: 0x4010)
    static let zlibProfile = StdKitID(lowSuffix: 0x0414, highSuffix: 0x4014)
    static let lz4Profile = StdKitID(lowSuffix: 0x0415, highSuffix: 0x4015)
    static let zstdSeekableProfile = StdKitID(lowSuffix: 0x0416, highSuffix: 0x4016)
    static let zdictProfile = StdKitID(lowSuffix: 0x0417, highSuffix: 0x4017)
    static let bcj2Profile = StdKitID(lowSuffix: 0x0418, highSuffix: 0x4018)
    static let ppmdProfile = StdKitID(lowSuffix: 0x0411, highSuffix: 0x4011)
    static let deltaProfile = StdKitID(lowSuffix: 0x0412, highSuffix: 0x4012)
    static let bcjProfile = StdKitID(lowSuffix: 0x0413, highSuffix: 0x4013)
    static let brotliProfile = StdKitID(low: 0x6D7C_E846_8DE1_7C2A, high: 0x922E_2115_545E_6023)
    static let lzoProfile = StdKitID(low: 0x6E6B_82F0_921B_0901, high: 0xA7A3_5105_3E70_B901)
    static let cpioProfile = StdKitID(low: 0x6E6B_82F0_8DE1_7C2B, high: 0xA7A3_5105_3E6E_5006)
    static let xarProfile = StdKitID(low: 0x6E6B_82F0_8DE1_7C2C, high: 0xA7A3_5105_3E6E_5007)
    static let xipProfile = StdKitID(low: 0x6E6B_82F0_8DE1_7C2E, high: 0xA7A3_5105_3E6E_5009)
    static let wimProfile = StdKitID(low: 0x6E6B_82F0_8DE1_7C2D, high: 0xA7A3_5105_3E6E_5008)
    static let squashfsProfile = StdKitID(low: 0x6E6B_82F0_9218_0601, high: 0xA7A3_5105_3E70_8601)
    static let isoProfile = StdKitID(low: 0x6E6B_82F0_9219_0701, high: 0xA7A3_5105_3E70_9701)
    static let dwarfsProfile = StdKitID(low: 0x6E6B_82F0_921A_0801, high: 0xA7A3_5105_3E70_A801)
    static let apfsProfile = StdKitID(low: 0x6636_364E_3F70_0E86, high: 0x5A9F_D7A6_347B_51D3)
    static let pkgProfile = StdKitID(low: 0x6E6B_82F0_8DE1_7C2F, high: 0xA7A3_5105_3E6E_500A)
    static let crc32Profile = StdKitID(lowSuffix: 0x0419, highSuffix: 0x4019)
    static let xxh64Profile = StdKitID(lowSuffix: 0x041C, highSuffix: 0x401C)
    static let sha256Profile = StdKitID(lowSuffix: 0x041E, highSuffix: 0x401E)
    static let hmacSha256Profile = StdKitID(lowSuffix: 0x0420, highSuffix: 0x4020)

    static let diagnosticRequiredCapacity = StdKitID(lowSuffix: 0x0200, highSuffix: 0x2000)
    static let diagnosticAvailableCapacity = StdKitID(lowSuffix: 0x0201, highSuffix: 0x2001)
    static let diagnosticDownstreamStatus = StdKitID(lowSuffix: 0x0202, highSuffix: 0x2002)
    static let diagnosticSubject = StdKitID(lowSuffix: 0x0203, highSuffix: 0x2003)
    static let diagnosticCryptoWrongPassword = StdKitID(lowSuffix: 0x0509, highSuffix: 0x5009)
    static let diagnosticWorkspaceRequiredCapacity = StdKitID(lowSuffix: 0x050D, highSuffix: 0x500D)
    static let diagnosticWorkspaceAvailableCapacity = StdKitID(lowSuffix: 0x050E, highSuffix: 0x500E)
    static let diagnosticCryptoKDFLimit = StdKitID(lowSuffix: 0x050A, highSuffix: 0x500A)
    static let diagnosticCryptoPasswordLifetime = StdKitID(lowSuffix: 0x050B, highSuffix: 0x500B)
    static let diagnosticCryptoUnsupportedAlgorithm = StdKitID(lowSuffix: 0x050C, highSuffix: 0x500C)

    static let all: [Self] = [
        query,
        read,
        write,
        source,
        sink,
        profile,
        targetCommand,
        planningBound,
        cryptoProfileParam,
        parameter,
        testEchoProfile,
        deflateProfile,
        gzipProfile,
        tarProfile,
        zipProfile,
        zstdProfile,
        sevenZipProfile,
        bzip2Profile,
        lzmaProfile,
        lzmaFileProfile,
        lzma2Profile,
        xzProfile,
        rarProfile,
        cryptoProfile,
        zlibProfile,
        lz4Profile,
        zstdSeekableProfile,
        zdictProfile,
        bcj2Profile,
        ppmdProfile,
        deltaProfile,
        bcjProfile,
        brotliProfile,
        lzoProfile,
        cpioProfile,
        xarProfile,
        xipProfile,
        wimProfile,
        squashfsProfile,
        isoProfile,
        dwarfsProfile,
        apfsProfile,
        pkgProfile,
        crc32Profile,
        xxh64Profile,
        sha256Profile,
        hmacSha256Profile,
        diagnosticRequiredCapacity,
        diagnosticAvailableCapacity,
        diagnosticDownstreamStatus,
        diagnosticSubject,
        diagnosticCryptoWrongPassword,
        diagnosticWorkspaceRequiredCapacity,
        diagnosticWorkspaceAvailableCapacity,
        diagnosticCryptoKDFLimit,
        diagnosticCryptoPasswordLifetime,
        diagnosticCryptoUnsupportedAlgorithm,
    ]

    var supportsVerifiedDelivery: Bool {
        self == .xzProfile || self == .zstdProfile || self == .cryptoProfile
    }

    private static let profileDisplayNames: [Self: String] = [
        .testEchoProfile: "test_echo",
        .deflateProfile: "deflate",
        .gzipProfile: "gzip",
        .tarProfile: "tar",
        .zipProfile: "zip",
        .zstdProfile: "zstd",
        .sevenZipProfile: "seven_zip",
        .bzip2Profile: "bzip2",
        .lzmaProfile: "lzma",
        .lzmaFileProfile: "lzma_file",
        .lzma2Profile: "lzma2",
        .xzProfile: "xz",
        .rarProfile: "rar",
        .cryptoProfile: "crypto",
        .zlibProfile: "zlib",
        .lz4Profile: "lz4",
        .zstdSeekableProfile: "zstd_seekable",
        .zdictProfile: "zdict",
        .bcj2Profile: "bcj2",
        .ppmdProfile: "ppmd",
        .deltaProfile: "delta",
        .bcjProfile: "bcj",
        .brotliProfile: "brotli",
        .lzoProfile: "lzo",
        .cpioProfile: "cpio",
        .xarProfile: "xar",
        .xipProfile: "xip",
        .wimProfile: "wim",
        .squashfsProfile: "squashfs",
        .isoProfile: "iso",
        .dwarfsProfile: "dwarfs",
        .apfsProfile: "apfs",
        .pkgProfile: "pkg",
        .crc32Profile: "crc32",
        .xxh64Profile: "xxh64",
        .sha256Profile: "sha256",
        .hmacSha256Profile: "hmac_sha256",
    ]

    var profileDisplayName: String {
        Self.profileDisplayNames[self] ?? "profile_\(String(low & 0xFFFF, radix: 16))_\(String(high & 0xFFFF, radix: 16))"
    }
}

package enum StdKitStatusCode: UInt32 {
    case ok = 0
    case invalidCall = 1
    case unsupported = 2
    case insufficientCapacity = 3
    case invalidData = 4
    case integrityFailure = 5
    case ioFailure = 6
    case resourceLimit = 7
    case internalFailure = 8
    case cancelled = 9
    case conflict = 10
}

package enum StdKitParameterFamily {
    static let `protocol`: UInt16 = 0
    static let crypto: UInt16 = 1
    static let archive: UInt16 = 2
    static let gzip: UInt16 = 3
    static let zstd: UInt16 = 4
    static let bzip2: UInt16 = 5
    static let lzma: UInt16 = 6
    static let xz: UInt16 = 7
    static let deflate: UInt16 = 8
    static let delta: UInt16 = 10
    static let ppmd: UInt16 = 11
    static let lz4: UInt16 = 12
    static let seekable: UInt16 = 13
    static let sevenZip: UInt16 = 14
    static let rar: UInt16 = 15
}

package enum StdKitProtocolParameter {
    static let resourceLimit: UInt32 = 2
    static let resourceCapabilities: UInt32 = 3
    static let planningMode: UInt32 = 4
    static let deliveryMode: UInt32 = 5
    static let provider: UInt32 = 6
}

package enum StdKitArchiveParameter {
    static let ordinal: UInt32 = 1
    static let entryCount: UInt32 = 2
    static let entryName: UInt32 = 3
    static let entrySize: UInt32 = 4
    static let entry: UInt32 = 5
    static let entryData: UInt32 = 6
    static let entryMethod: UInt32 = 7
    static let comment: UInt32 = 8
    static let entryTypeflag: UInt32 = 9
    static let entryLinkName: UInt32 = 10
    static let entryUid: UInt32 = 11
    static let entryMtime: UInt32 = 12
    static let entryFilter: UInt32 = 13
    static let archiveVolumes: UInt32 = 14
    static let archiveVolumeSize: UInt32 = 15
    static let entryMode: UInt32 = 16
    static let entryEncrypted: UInt32 = 17
}

package enum StdKitZipParameter {
    static let dataDescriptor: UInt32 = 5
}

package enum StdKitCryptoParameter {
    static let password: UInt32 = 1
    static let algorithm: UInt32 = 2
    static let kdfRoundsLimit: UInt32 = 3
    static let passwordLifetime: UInt32 = 4
}

package enum StdKitGzipParameter {
    static let modificationTime: UInt32 = 1
    static let extraFlags: UInt32 = 2
    static let operatingSystem: UInt32 = 3
    static let text: UInt32 = 4
    static let headerCRC: UInt32 = 5
    static let extra: UInt32 = 6
    static let name: UInt32 = 7
    static let comment: UInt32 = 8
}

package enum StdKitZstdParameter {
    static let window: UInt32 = 1
    static let dictionary: UInt32 = 2
    static let hashBits: UInt32 = 3
    static let maxChain: UInt32 = 4
    static let niceLen: UInt32 = 5
    static let searchWindow: UInt32 = 6
    static let lazy: UInt32 = 7
    static let skipInteriorInsert: UInt32 = 8
    static let doubleHash: UInt32 = 9
    static let rowMatch: UInt32 = 10
    static let strategy: UInt32 = 11
    static let entropy: UInt32 = 12
}

package enum StdKitBrotliParameter {
    static let quality: UInt32 = 1
}

package enum StdKitBzip2Parameter {
    static let blockSize: UInt32 = 1
}

package enum StdKitLzmaParameter {
    static let dictionary: UInt32 = 1
    static let matchFinderDepth: UInt32 = 2
    static let lazy: UInt32 = 3
    static let niceLen: UInt32 = 4
    static let matchFinder: UInt32 = 5
}

package enum StdKitLzmaFileParameter {
    static let properties: UInt32 = 6
}

package enum StdKitXzParameter {
    static let check: UInt32 = 1
    static let filters: UInt32 = 2
    static let blockSize: UInt32 = 3
}

package enum StdKitDeflateParameter {
    static let good: UInt32 = 1
    static let nice: UInt32 = 2
    static let lazy: UInt32 = 3
    static let chain: UInt32 = 4
    static let optimal: UInt32 = 5
    static let strategy: UInt32 = 6
}

package enum StdKitLz4Parameter {
    static let blockSize: UInt32 = 1
    static let blockChecksum: UInt32 = 2
    static let contentChecksum: UInt32 = 3
    static let acceleration: UInt32 = 4
    static let searchDepth: UInt32 = 5
}

package enum StdKitDeltaParameter {
    static let distance: UInt32 = 1
}

package enum StdKitBcjParameter {
    static let kind: UInt32 = 2
    static let startOffset: UInt32 = 3
}

package enum StdKitBcj2Parameter {
    static let callStream: UInt32 = 4
    static let jumpStream: UInt32 = 5
    static let rcStream: UInt32 = 6
    static let unpackedSize: UInt32 = 7
}

package enum StdKitPpmdParameter {
    static let order: UInt32 = 1
    static let memory: UInt32 = 2
    static let unpackSize: UInt32 = 3
}

package enum StdKitSeekableParameter {
    static let frameSize: UInt32 = 1
}

package enum StdKitZdictParameter {
    static let sampleSize: UInt32 = 2
    static let dictionarySize: UInt32 = 3
}

package enum StdKitSevenZipParameter {
    static let headerEncode: UInt32 = 1
}

package enum StdKitRarParameter {
    static let headerEncode: UInt32 = 1
    static let recoveryPercent: UInt32 = 2
}

package enum StdKitCommandMask {
    static let query: UInt32 = 1 << 0
    static let read: UInt32 = 1 << 1
    static let write: UInt32 = 1 << 2
    static let all: UInt32 = query | read | write
}

package enum StdKitResourceCapability {
    static let read: UInt64 = 1 << 0
    static let write: UInt64 = 1 << 1
    static let size: UInt64 = 1 << 2
    static let replay: UInt64 = 1 << 3
    static let seek: UInt64 = 1 << 4
    static let range: UInt64 = 1 << 5
    static let directBuffer: UInt64 = read | write | size | replay
}

enum StdKitRepresentation: UInt64 {
    case noRepresentation = 0
    case scalarWords = 1
    case bytes = 2
    case nodeChain = 3
}

enum StdKitCardinality: UInt64 {
    case singleton = 0
    case repeated = 1
}

enum StdKitDirection: UInt64 {
    case neither = 0
    case `in` = 1
    case out = 2
    case inOut = 3
}

struct StdKitEncoding: Sendable {
    var representation: StdKitRepresentation
    var cardinality: StdKitCardinality
    var direction: StdKitDirection
}

func stdkSelector(
    family: UInt16,
    ordinal: UInt32,
    encoding: StdKitEncoding,
    commandMask: UInt32,
) -> UInt64 {
    let attributes = encoding.representation.rawValue | (encoding.cardinality.rawValue << 2) | (encoding.direction.rawValue << 4)
    return (UInt64(family) << 48) | (UInt64(ordinal) << 16) | (attributes << 8)
        | UInt64(commandMask & StdKitCommandMask.all)
}

// GENERATED VOCABULARY END

typealias StdKitNodeRef = UnsafeMutablePointer<stdk_node>
