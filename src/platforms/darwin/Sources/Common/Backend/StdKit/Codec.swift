public import Foundation
import Library
import Macros

extension StdKitFlateContainer {
    var decodeProfile: StdKitID {
        switch self {
        case .gzip:
            .gzipProfile

        case .zlib:
            .zlibProfile

        default:
            .deflateProfile
        }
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

    var plansEncodeOutput: Bool {
        switch self {
        case .bcj, .delta, .ppmd:
            false

        default:
            true
        }
    }

    var plansDecodeOutput: Bool {
        switch self {
        case .bcj, .bcj2, .delta:
            false

        default:
            true
        }
    }
}

extension StdKitClient {
    private static let seekableFooterSuffix = Data([0xB1, 0xEA, 0x92, 0x8F])

    static func isSeekableStream(_ payload: Data) -> Bool {
        payload.count > seekableFooterSuffix.count && payload.suffix(4) == seekableFooterSuffix
    }

    static let codecWindowMinimum: UInt64 = 1 << 10
    static let codecDictionaryMinimum: UInt64 = 1 << 12
    static let codecWindowMaximum: UInt64 = 1 << 30
    static let naturalWindowBytes: UInt64 = 8_388_608

    static func clampedCodecWindow(_ value: UInt64, floor: UInt64 = codecWindowMinimum) -> UInt64 {
        min(max(value, floor), codecWindowMaximum)
    }

    static func effectiveSize(_ requested: UInt64, payloadByteCount: UInt64, floor: UInt64) -> UInt64 {
        let natural = min(max(payloadByteCount, floor), naturalWindowBytes)
        return requested == 0 ? natural : min(max(requested, floor), natural)
    }

    static func effectiveDictionary(_ requested: UInt64, payload: Data) -> UInt64 {
        effectiveSize(requested, payloadByteCount: UInt64(payload.count), floor: codecDictionaryMinimum)
    }

    static func effectiveWindow(_ requested: UInt64, payload: Data) -> UInt64 {
        effectiveSize(requested, payloadByteCount: UInt64(payload.count), floor: codecWindowMinimum)
    }

    private struct EncodeInputs {
        var payload: Data
        var flate: StdKitFlateCompressionOptions
        var zstd: StdKitZstdCompressionOptions
        var lzma: StdKitLzmaCompressionOptions
        var xz: StdKitXZCompressionOptions
        var bzip2: StdKitBzip2CompressionOptions
        var lz4: StdKitLz4CompressionOptions
        var brotli: StdKitBrotliCompressionOptions
        var ppmd: StdKitPpmdCompressionOptions
        var bcj: StdKitBcjCompressionOptions
        var delta: StdKitDeltaCompressionOptions
        var usesPlanningBound: Bool
    }

    public func encode(
        payload: Data,
        codec: StdKitCompressionCodec,
        flate: StdKitFlateCompressionOptions = .init(),
        zstd: StdKitZstdCompressionOptions = .init(),
        lzma: StdKitLzmaCompressionOptions = .init(),
        xz: StdKitXZCompressionOptions = .init(),
        bzip2: StdKitBzip2CompressionOptions = .init(),
        lz4: StdKitLz4CompressionOptions = .init(),
        brotli: StdKitBrotliCompressionOptions = .init(),
        ppmd: StdKitPpmdCompressionOptions = .init(),
        bcj: StdKitBcjCompressionOptions = .init(),
        delta: StdKitDeltaCompressionOptions = .init(),
        usesPlanningBound: Bool = true,
        resourceLimit: UInt64 = 0,
        execution: StdKitExecutionPreferences,
    ) throws -> Data {
        let inputs = EncodeInputs(
            payload: payload,
            flate: flate,
            zstd: zstd,
            lzma: lzma,
            xz: xz,
            bzip2: bzip2,
            lz4: lz4,
            brotli: brotli,
            ppmd: ppmd,
            bcj: bcj,
            delta: delta,
            usesPlanningBound: usesPlanningBound,
        )
        let call = try Self.encodeCall(codec, inputs)
        let plan = StdKitCallPlan.write(
            call.profile,
            payload: payload,
            params: call.params,
            usesPlanningBound: inputs.usesPlanningBound && codec.plansEncodeOutput,
            resourceLimit: resourceLimit,
        )
        return try Envelope.runOutput(
            plan: plan,
            context: "\(codec.rawValue) encode",
            execution: execution,
        )
    }

    private static func encodeCall(
        _ codec: StdKitCompressionCodec,
        _ inputs: EncodeInputs,
    ) throws -> (profile: StdKitID, params: [StdKitParameterSpec]) {
        let payload = inputs.payload
        switch codec {
        case .bcj:
            return (.bcjProfile, StdKitParameterSpec.bcjParams(inputs.bcj))

        case .bcj2:
            throw StdKitError.unsupportedOperation("The bcj2 profile decodes only; encode has no verb.")

        case .brotli:
            return (.brotliProfile, StdKitParameterSpec.brotliParams(inputs.brotli))

        case .bzip2:
            return (
                .bzip2Profile,
                StdKitParameterSpec.scalarParams(
                    family: StdKitParameterFamily.bzip2,
                    [(StdKitBzip2Parameter.blockSize, inputs.bzip2.blockSize)],
                    excluding: nil,
                ),
            )

        case .delta:
            return (.deltaProfile, [StdKitParameterSpec.deltaDistanceParam(inputs.delta.distance)])

        case .flate:
            return (.deflateProfile, StdKitParameterSpec.deflateParams(inputs.flate))

        case .lz4:
            return (
                .lz4Profile,
                StdKitParameterSpec.scalarParams(
                    family: StdKitParameterFamily.lz4,
                    [
                        (StdKitLz4Parameter.blockSize, inputs.lz4.blockSize),
                        (StdKitLz4Parameter.blockChecksum, inputs.lz4.blockChecksum ? 1 : 0),
                        (StdKitLz4Parameter.contentChecksum, inputs.lz4.contentChecksum ? 1 : 0),
                        (StdKitLz4Parameter.acceleration, inputs.lz4.acceleration),
                        (StdKitLz4Parameter.searchDepth, inputs.lz4.searchDepth),
                    ],
                    excluding: nil,
                ),
            )

        case .lzma:
            return (
                .lzmaFileProfile,
                [StdKitParameterSpec.dictionaryParam(effectiveDictionary(inputs.lzma.dictionary, payload: payload))]
                    + StdKitParameterSpec.lzmaCompressionParams(inputs.lzma),
            )

        case .lzma2:
            return (
                .lzma2Profile,
                [StdKitParameterSpec.dictionaryParam(effectiveDictionary(inputs.lzma.dictionary, payload: payload))]
                    + StdKitParameterSpec.lzmaCompressionParams(inputs.lzma),
            )

        case .lzo:
            return (.lzoProfile, [])

        case .ppmd:
            return (.ppmdProfile, StdKitParameterSpec.ppmdParams(inputs.ppmd))

        case .xz:
            return (
                .xzProfile,
                [StdKitParameterSpec.dictionaryParam(effectiveDictionary(inputs.lzma.dictionary, payload: payload))]
                    + StdKitParameterSpec.xzParams(inputs.xz)
                    + StdKitParameterSpec.lzmaCompressionParams(inputs.lzma),
            )

        case .zlib:
            return (.zlibProfile, [])

        case .zstd:
            if let frameSize = inputs.zstd.seekableFrameSize {
                return (.zstdSeekableProfile, StdKitParameterSpec.seekableFrameSizeParam(frameSize).map { [$0] } ?? [])
            }
            return (
                .zstdProfile,
                [StdKitParameterSpec.windowParam(effectiveWindow(inputs.zstd.window, payload: payload))]
                    + StdKitParameterSpec.zstdParams(inputs.zstd),
            )
        }
    }

    public func decode(
        payload: Data,
        codec: StdKitCompressionCodec,
        container: String? = nil,
        options: StdKitDecompressionOptions = .init(),
        resourceLimit: UInt64 = 0,
        execution: StdKitExecutionPreferences,
    ) throws -> Data {
        try Envelope.runOutput(
            plan: Self.decodePlan(
                codec, payload: payload, container: container, options: options,
                resourceLimit: resourceLimit,
            ),
            context: "\(codec.rawValue) decode",
            execution: execution,
        )
    }

    private static func decodePlan(
        _ codec: StdKitCompressionCodec,
        payload: Data,
        container: String?,
        options: StdKitDecompressionOptions,
        resourceLimit: UInt64,
    ) -> StdKitCallPlan {
        if codec == .zstd, isSeekableStream(payload) {
            return StdKitCallPlan.read(.zstdSeekableProfile, payload: payload, resourceLimit: resourceLimit)
        }
        return StdKitCallPlan.read(
            decodeProfile(codec, container: container),
            payload: payload,
            params: decodeParams(codec.decodeSurface, options),
            resourceLimit: resourceLimit,
            usesPlanningBound: codec.plansDecodeOutput,
        )
    }

    private static func decodeProfile(_ codec: StdKitCompressionCodec, container: String?) -> StdKitID {
        switch codec {
        case .bcj:
            .bcjProfile

        case .bcj2:
            .bcj2Profile

        case .brotli:
            .brotliProfile

        case .bzip2:
            .bzip2Profile

        case .delta:
            .deltaProfile

        case .flate:
            (StdKitFlateContainer(rawValue: container ?? "") ?? .raw).decodeProfile

        case .lz4:
            .lz4Profile

        case .lzma:
            .lzmaFileProfile

        case .lzma2:
            .lzma2Profile

        case .lzo:
            .lzoProfile

        case .ppmd:
            .ppmdProfile

        case .xz:
            .xzProfile

        case .zlib:
            .zlibProfile

        case .zstd:
            .zstdProfile
        }
    }

    static func decodeParams(
        _ surface: StdKitDecodeSurface,
        _ options: StdKitDecompressionOptions,
    ) -> [StdKitParameterSpec] {
        var params: [StdKitParameterSpec] = []
        if surface.contains(.window) {
            params.append(surface.contains(.zstdDictionary)
                ? StdKitParameterSpec.windowParam(options.windowSize)
                : StdKitParameterSpec.dictionaryParam(options.windowSize))
        }

        if surface.contains(.zstdDictionary), !options.zstdDictionary.isEmpty {
            params.append(.bytes(.init(
                family: StdKitParameterFamily.zstd,
                ordinal: StdKitZstdParameter.dictionary,
                data: options.zstdDictionary,
                commands: StdKitCommandMask.all,
                direction: .in,
            )))
        }

        if surface.contains(.ppmdUnpackSize), let size = options.ppmdUnpackSize, size > 0 {
            params.append(StdKitParameterSpec.ppmdUnpackSizeParam(size))
        }

        if surface.contains(.deltaDistance), let distance = options.deltaDistance, distance > 0 {
            params.append(StdKitParameterSpec.deltaDistanceParam(distance))
        }
        if surface.contains(.bcjKind) {
            var bcj = StdKitBcjCompressionOptions()
            if let kind = options.bcjKind {
                bcj.kind = kind
            }
            if let start = options.bcjStartOffset {
                bcj.startOffset = start
            }
            params.append(contentsOf: StdKitParameterSpec.bcjParams(bcj))
        }
        if surface.contains(.bcj2Streams), let bcj2 = options.bcj2 {
            params.append(contentsOf: StdKitParameterSpec.bcj2DecodeParams(bcj2))
        }
        return params
    }

    public func trainDictionary(
        corpus: Data,
        sampleSize: UInt64,
        dictionarySize: UInt64,
        resourceLimit: UInt64 = 0,
        execution: StdKitExecutionPreferences,
    ) throws -> Data {
        guard sampleSize > 0, sampleSize <= UInt64(corpus.count), !corpus.isEmpty else {
            throw StdKitError.invalidCall(
                "The training corpus must divide into equal chunks of \(sampleSize) bytes.",
            )
        }

        let sampleCount = Int(sampleSize)
        guard corpus.count.isMultiple(of: sampleCount) else {
            throw StdKitError.invalidCall(
                "The training corpus must divide into equal chunks of \(sampleSize) bytes.",
            )
        }
        guard corpus.count / sampleCount <= 1 << 20 else {
            throw StdKitError.invalidCall("The training corpus exceeds 2^20 samples.")
        }

        var params: [StdKitParameterSpec] = [
            StdKitParameterSpec.scalarParam(
                family: StdKitParameterFamily.seekable,
                ordinal: StdKitZdictParameter.sampleSize,
                value: sampleSize,
                commands: StdKitParameterSpec.queryWrite,
            ),
        ]
        if dictionarySize > 0 {
            params.append(StdKitParameterSpec.scalarParam(
                family: StdKitParameterFamily.seekable,
                ordinal: StdKitZdictParameter.dictionarySize,
                value: dictionarySize,
                commands: StdKitParameterSpec.queryWrite,
            ))
        }
        return try Envelope.runOutput(
            plan: StdKitCallPlan.write(
                .zdictProfile,
                payload: corpus,
                params: params,
                resourceLimit: resourceLimit,
            ),
            context: "zdict train",
            execution: execution,
        )
    }

    public func dictionaryContent(
        of dictionary: Data,
        resourceLimit: UInt64 = 0,
        execution: StdKitExecutionPreferences,
    ) throws -> Data {
        try Envelope.runOutput(
            plan: StdKitCallPlan.read(
                .zdictProfile,
                payload: dictionary,
                resourceLimit: resourceLimit,
            ),
            context: "zdict decode",
            execution: execution,
        )
    }

    public func compressFile(
        _ format: Format,
        sourceURL: URL,
        flate: StdKitFlateCompressionOptions,
        gzipMetadata: StdKitGzipMetadataOptions = .init(),
        zstd: StdKitZstdCompressionOptions = .init(),
        lzma: StdKitLzmaCompressionOptions = .init(),
        xz: StdKitXZCompressionOptions = .init(),
        bzip2: StdKitBzip2CompressionOptions = .init(),
        lz4: StdKitLz4CompressionOptions = .init(),
        brotli: StdKitBrotliCompressionOptions = .init(),
        ppmd: StdKitPpmdCompressionOptions = .init(),
        bcj: StdKitBcjCompressionOptions = .init(),
        delta: StdKitDeltaCompressionOptions = .init(),
        usesPlanningBound: Bool = true,
        resourceLimit: UInt64 = 0,
        execution: StdKitExecutionPreferences,
    ) throws -> Data {
        let payload = try sourceURL.archiveInputData(execution: execution)
        let codec = try format.payloadCodec(for: .compress)
        if let container = codec.container {
            return try encodeFlate(
                payload: payload,
                container: container,
                options: flate,
                gzipMetadata: gzipMetadata,
                usesPlanningBound: usesPlanningBound,
                resourceLimit: resourceLimit,
                execution: execution,
            )
        }

        return try encode(
            payload: payload,
            codec: codec.codec,
            flate: flate,
            zstd: zstd,
            lzma: lzma,
            xz: xz,
            bzip2: bzip2,
            lz4: lz4,
            brotli: brotli,
            ppmd: ppmd,
            bcj: bcj,
            delta: delta,
            usesPlanningBound: usesPlanningBound,
            resourceLimit: resourceLimit,
            execution: execution,
        )
    }

    public func decompressFile(
        _ format: Format,
        sourceURL: URL,
        decompression: StdKitDecompressionOptions,
        resourceLimit: UInt64 = 0,
        execution: StdKitExecutionPreferences,
    ) throws -> Data {
        let payload = try sourceURL.archiveInputData(execution: execution)
        let codec = try format.payloadCodec(for: .decompress)
        return try decode(
            payload: payload,
            codec: codec.codec,
            container: codec.container?.rawValue,
            options: decompression,
            resourceLimit: resourceLimit,
            execution: execution,
        )
    }
}

extension StdKitClient {
    public func digest(
        _ algorithm: StdKitDigestAlgorithm,
        of payload: Data,
        key: String? = nil,
        execution: StdKitExecutionPreferences,
    ) throws -> Data {
        let secret = key ?? ""
        guard !algorithm.requiresKey || !secret.isEmpty else {
            throw StdKitError.invalidCall("The HMAC-SHA-256 digest needs a key.")
        }
        guard secret.count <= StdKitEncryptionOptions.maxPasswordLength else {
            throw StdKitError.invalidCall(
                "The key exceeds \(StdKitEncryptionOptions.maxPasswordLength) characters.",
            )
        }

        var plan = StdKitCallPlan(
            operation: .write,
            profile: algorithm.profile,
            targetCommand: nil,
            source: .bytes(payload),
            params: [],
            usesPlanningBound: false,
        )
        defer { plan.zeroizeSecrets() }

        if algorithm.requiresKey {
            plan.params = [
                .bytes(.init(
                    family: StdKitParameterFamily.crypto,
                    ordinal: StdKitCryptoParameter.password,
                    data: Data(secret.utf8),
                    commands: StdKitCommandMask.all,
                    direction: .in,
                )),
            ]
        }

        return try unsafe Envelope.runDigest(
            plan: plan,
            digestByteCount: algorithm.digestByteCount,
            context: "\(algorithm.rawValue) digest",
            execution: execution,
        )
    }
}
