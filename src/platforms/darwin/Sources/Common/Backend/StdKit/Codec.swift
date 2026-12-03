public import Foundation
import StdK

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
        var resourceLimit: UInt64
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
            resourceLimit: resourceLimit,
        )
        return try Envelope.runOutput(
            plan: Self.encodePlan(codec, inputs),
            context: "\(codec.rawValue) encode",
            execution: execution,
        )
    }

    private static func encodePlan(
        _ codec: StdKitCompressionCodec,
        _ inputs: EncodeInputs,
    ) throws -> StdKitCallPlan {
        let payload = inputs.payload
        let limit = inputs.resourceLimit
        let bound = inputs.usesPlanningBound
        switch codec {
        case .flate:
            return StdKitCallPlan.write(
                .deflateProfile, payload: payload, params: StdKitParameterSpec.deflateParams(inputs.flate),
                usesPlanningBound: bound, resourceLimit: limit,
            )

        case .xz:
            var params = [StdKitParameterSpec.dictionaryParam(effectiveDictionary(inputs.lzma.dictionary, payload: payload))]
            params.append(contentsOf: StdKitParameterSpec.xzParams(inputs.xz))
            params.append(contentsOf: StdKitParameterSpec.lzmaCompressionParams(inputs.lzma))
            return StdKitCallPlan.write(
                .xzProfile, payload: payload, params: params,
                usesPlanningBound: bound, resourceLimit: limit,
            )

        case .zstd:
            if let frameSize = inputs.zstd.seekableFrameSize {
                return StdKitCallPlan.write(
                    .zstdSeekableProfile, payload: payload,
                    params: StdKitParameterSpec.seekableFrameSizeParam(frameSize).map { [$0] } ?? [],
                    usesPlanningBound: bound, resourceLimit: limit,
                )
            }
            var params = [StdKitParameterSpec.windowParam(effectiveWindow(inputs.zstd.window, payload: payload))]
            params.append(contentsOf: StdKitParameterSpec.zstdParams(inputs.zstd))
            return StdKitCallPlan.write(
                .zstdProfile, payload: payload, params: params,
                usesPlanningBound: bound, resourceLimit: limit,
            )

        case .lzma2:
            var params = [StdKitParameterSpec.dictionaryParam(effectiveDictionary(inputs.lzma.dictionary, payload: payload))]
            params.append(contentsOf: StdKitParameterSpec.lzmaCompressionParams(inputs.lzma))
            return StdKitCallPlan.write(
                .lzma2Profile, payload: payload, params: params,
                usesPlanningBound: bound, resourceLimit: limit,
            )

        case .lzma:
            var params = [StdKitParameterSpec.dictionaryParam(effectiveDictionary(inputs.lzma.dictionary, payload: payload))]
            params.append(contentsOf: StdKitParameterSpec.lzmaCompressionParams(inputs.lzma))
            return StdKitCallPlan.write(
                .lzmaFileProfile, payload: payload, params: params,
                usesPlanningBound: bound, resourceLimit: limit,
            )

        case .bzip2:
            return StdKitCallPlan.write(
                .bzip2Profile, payload: payload,
                params: StdKitParameterSpec.scalarParams(
                    family: StdKitParameterFamily.bzip2,
                    [(StdKitBzip2Parameter.blockSize, inputs.bzip2.blockSize)],
                    excluding: nil,
                ),
                usesPlanningBound: bound, resourceLimit: limit,
            )

        case .zlib:
            return StdKitCallPlan.write(
                .zlibProfile, payload: payload, usesPlanningBound: bound, resourceLimit: limit,
            )

        case .lz4:
            return StdKitCallPlan.write(
                .lz4Profile, payload: payload,
                params: StdKitParameterSpec.scalarParams(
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
                usesPlanningBound: bound, resourceLimit: limit,
            )

        case .brotli:
            return StdKitCallPlan.write(
                .brotliProfile, payload: payload, params: StdKitParameterSpec.brotliParams(inputs.brotli),
                usesPlanningBound: bound, resourceLimit: limit,
            )

        case .ppmd:
            return StdKitCallPlan.write(
                .ppmdProfile, payload: payload, params: StdKitParameterSpec.ppmdParams(inputs.ppmd),
                usesPlanningBound: false, resourceLimit: limit,
            )

        case .delta:
            return StdKitCallPlan.write(
                .deltaProfile, payload: payload, params: [StdKitParameterSpec.deltaDistanceParam(inputs.delta.distance)],
                usesPlanningBound: false, resourceLimit: limit,
            )

        case .bcj:
            return StdKitCallPlan.write(
                .bcjProfile, payload: payload, params: StdKitParameterSpec.bcjParams(inputs.bcj),
                usesPlanningBound: false, resourceLimit: limit,
            )

        case .lzo:
            return StdKitCallPlan.write(
                .lzoProfile, payload: payload, usesPlanningBound: bound, resourceLimit: limit,
            )

        case .bcj2:
            throw StdKitError.unsupportedOperation("The bcj2 profile decodes only; encode has no verb.")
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
        let params = decodeParams(codec.decodeSurface, options)
        switch codec {
        case .flate:
            let matched = StdKitFlateContainer(rawValue: container ?? "") ?? .raw
            return StdKitCallPlan.read(
                matched.decodeProfile, payload: payload, params: params, resourceLimit: resourceLimit,
            )

        case .zstd:
            if isSeekableStream(payload) {
                return StdKitCallPlan.read(
                    .zstdSeekableProfile, payload: payload, resourceLimit: resourceLimit,
                )
            }
            return StdKitCallPlan.read(
                .zstdProfile, payload: payload, params: params, resourceLimit: resourceLimit,
            )

        case .lzma:
            return StdKitCallPlan.read(
                .lzmaFileProfile, payload: payload, params: params, resourceLimit: resourceLimit,
            )

        case .xz:
            return StdKitCallPlan.read(
                .xzProfile, payload: payload, params: params, resourceLimit: resourceLimit,
            )

        case .lzma2:
            return StdKitCallPlan.read(
                .lzma2Profile, payload: payload, params: params, resourceLimit: resourceLimit,
            )

        case .bzip2:
            return StdKitCallPlan.read(
                .bzip2Profile, payload: payload, params: params, resourceLimit: resourceLimit,
            )

        case .zlib:
            return StdKitCallPlan.read(
                .zlibProfile, payload: payload, params: params, resourceLimit: resourceLimit,
            )

        case .lz4:
            return StdKitCallPlan.read(
                .lz4Profile, payload: payload, params: params, resourceLimit: resourceLimit,
            )

        case .brotli:
            return StdKitCallPlan.read(
                .brotliProfile, payload: payload, params: params, resourceLimit: resourceLimit,
            )

        case .lzo:
            return StdKitCallPlan.read(
                .lzoProfile, payload: payload, params: params, resourceLimit: resourceLimit,
            )

        case .ppmd:
            return StdKitCallPlan.read(
                .ppmdProfile, payload: payload, params: params, resourceLimit: resourceLimit,
            )

        case .delta:
            return StdKitCallPlan.read(
                .deltaProfile, payload: payload, params: params, resourceLimit: resourceLimit,
                usesPlanningBound: false,
            )

        case .bcj:
            return StdKitCallPlan.read(
                .bcjProfile, payload: payload, params: params, resourceLimit: resourceLimit,
                usesPlanningBound: false,
            )

        case .bcj2:
            return StdKitCallPlan.read(
                .bcj2Profile, payload: payload, params: params, resourceLimit: resourceLimit,
                usesPlanningBound: false,
            )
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
