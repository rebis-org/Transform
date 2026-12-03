import Foundation
import StdK

enum StdKitSource: Sendable {
    case empty
    case bytes(Data)
}

enum StdKitParameterSpec: Sendable {
    case scalar(family: UInt16, ordinal: UInt32, value: UInt64, commands: UInt32)
    case bytes(BytesParameters)
    case entry(children: [EntryChild])

    case volume(Data)

    struct BytesParameters: Sendable {
        var family: UInt16
        var ordinal: UInt32
        var data: Data
        var commands: UInt32
        var direction: StdKitDirection
    }

    enum EntryChild: Sendable {
        case scalar(ordinal: UInt32, value: UInt64, commands: UInt32)
        case bytes(ordinal: UInt32, data: Data, commands: UInt32, direction: StdKitDirection)
    }

    mutating func zeroizeSecrets() {
        var secret = takeSecretData()
        secret?.zeroize()
    }

    private mutating func takeSecretData() -> Data? {
        guard case let .bytes(parameters) = self,
              parameters.family == StdKitParameterFamily.crypto
        else {
            return nil
        }

        self = .bytes(.init(
            family: parameters.family,
            ordinal: parameters.ordinal,
            data: Data(),
            commands: parameters.commands,
            direction: parameters.direction,
        ))
        return parameters.data
    }
}

struct StdKitCallPlan: Sendable {
    var operation: StdKitID
    var profile: StdKitID
    var targetCommand: StdKitID?
    var source: StdKitSource
    var capabilities: UInt64 = StdKitResourceCapability.directBuffer
    var params: [StdKitParameterSpec] = []

    var usesCryptoProfile: Bool = false

    var usesPlanningBound: Bool = true
    var resourceLimit: UInt64 = 0

    mutating func zeroizeSecrets() {
        for index in params.indices {
            params[index].zeroizeSecrets()
        }
    }

    mutating func appendEncryption(_ options: StdKitEncryptionOptions?) throws {
        let crypto = try StdKitParameterSpec.encryptionParams(options)
        guard !crypto.isEmpty else { return }

        usesCryptoProfile = true
        params.append(contentsOf: crypto)
    }
}

extension StdKitParameterSpec {
    static let queryWrite = StdKitCommandMask.query | StdKitCommandMask.write

    static func scalarParam(
        family: UInt16,
        ordinal: UInt32,
        value: UInt64,
        commands: UInt32 = StdKitParameterSpec.queryWrite,
    ) -> StdKitParameterSpec {
        .scalar(family: family, ordinal: ordinal, value: value, commands: commands)
    }

    static func scalarParams(
        family: UInt16,
        _ pairs: [(UInt32, UInt64)],
        commands: UInt32 = StdKitParameterSpec.queryWrite,
        excluding: UInt64? = 0,
    ) -> [StdKitParameterSpec] {
        pairs.filter { _, value in excluding.map { value != $0 } ?? true }
            .map { scalarParam(family: family, ordinal: $0.0, value: $0.1, commands: commands) }
    }

    static func dictionaryParam(_ size: UInt64) -> StdKitParameterSpec {
        .scalar(
            family: StdKitParameterFamily.lzma,
            ordinal: StdKitLzmaParameter.dictionary,
            value: size,
            commands: StdKitCommandMask.all,
        )
    }

    static func windowParam(_ size: UInt64) -> StdKitParameterSpec {
        .scalar(
            family: StdKitParameterFamily.zstd,
            ordinal: StdKitZstdParameter.window,
            value: size,
            commands: StdKitCommandMask.all,
        )
    }

    static func seekableFrameSizeParam(_ size: UInt64) -> StdKitParameterSpec? {
        guard size > 0 else { return nil }

        return .scalar(
            family: StdKitParameterFamily.seekable,
            ordinal: StdKitSeekableParameter.frameSize,
            value: size,
            commands: queryWrite,
        )
    }

    static func archiveVolumeSizeParam(_ size: UInt64) -> StdKitParameterSpec {
        .scalar(
            family: StdKitParameterFamily.archive,
            ordinal: StdKitArchiveParameter.archiveVolumeSize,
            value: size,
            commands: queryWrite,
        )
    }

    static func encryptionParams(_ options: StdKitEncryptionOptions?) throws -> [StdKitParameterSpec] {
        guard let options, !options.password.isEmpty else { return [] }
        guard options.password.count <= StdKitEncryptionOptions.maxPasswordLength else {
            throw StdKitError.invalidCall(
                "The password exceeds \(StdKitEncryptionOptions.maxPasswordLength) characters.",
            )
        }

        var params: [StdKitParameterSpec] = [
            .bytes(.init(family: StdKitParameterFamily.crypto, ordinal: StdKitCryptoParameter.password, data: Data(options.password.utf8), commands: StdKitCommandMask.all, direction: .in)),
        ]

        params.append(scalarParam(
            family: StdKitParameterFamily.crypto,
            ordinal: StdKitCryptoParameter.algorithm,
            value: options.algorithm,
            commands: StdKitCommandMask.all,
        ))

        params.append(contentsOf: scalarParams(
            family: StdKitParameterFamily.crypto,
            [
                (StdKitCryptoParameter.kdfRoundsLimit, options.kdfRoundsLimit),
                (StdKitCryptoParameter.passwordLifetime, options.passwordLifetime),
            ],
            commands: StdKitCommandMask.all,
        ))
        return params
    }
}

extension StdKitCallPlan {
    static func write(
        _ profile: StdKitID,
        payload: Data,
        params: [StdKitParameterSpec] = [],
        usesPlanningBound: Bool = true,
        resourceLimit: UInt64 = 0,
    ) -> StdKitCallPlan {
        StdKitCallPlan(
            operation: .write,
            profile: profile,
            targetCommand: nil,
            source: .bytes(payload),
            params: params,
            usesPlanningBound: usesPlanningBound,
            resourceLimit: resourceLimit,
        )
    }

    static func read(
        _ profile: StdKitID,
        payload: Data,
        params: [StdKitParameterSpec] = [],
        resourceLimit: UInt64 = 0,

        usesPlanningBound: Bool = true,
    ) -> StdKitCallPlan {
        StdKitCallPlan(
            operation: .read,
            profile: profile,
            targetCommand: nil,
            source: .bytes(payload),
            params: params,
            usesPlanningBound: usesPlanningBound,
            resourceLimit: resourceLimit,
        )
    }
}

extension StdKitParameterSpec {
    static func gzipMetadataParams(_ options: StdKitGzipMetadataOptions) -> [StdKitParameterSpec] {
        var params = Self.scalarParams(family: StdKitParameterFamily.gzip, [
            (StdKitGzipParameter.modificationTime, options.modificationTime),
            (StdKitGzipParameter.extraFlags, options.extraFlags),
            (StdKitGzipParameter.text, options.text),
            (StdKitGzipParameter.headerCRC, options.headerCRC),
        ])
        if options.operatingSystem != 255 {
            params.append(Self.scalarParam(
                family: StdKitParameterFamily.gzip,
                ordinal: StdKitGzipParameter.operatingSystem,
                value: options.operatingSystem,
            ))
        }
        if !options.extra.isEmpty {
            params.append(.bytes(.init(family: StdKitParameterFamily.gzip, ordinal: StdKitGzipParameter.extra, data: options.extra, commands: Self.queryWrite, direction: .in)))
        }
        if !options.name.isEmpty {
            params.append(.bytes(.init(family: StdKitParameterFamily.gzip, ordinal: StdKitGzipParameter.name, data: Data(options.name.utf8), commands: Self.queryWrite, direction: .in)))
        }
        if !options.comment.isEmpty {
            params.append(.bytes(.init(family: StdKitParameterFamily.gzip, ordinal: StdKitGzipParameter.comment, data: Data(options.comment.utf8), commands: Self.queryWrite, direction: .in)))
        }
        return params
    }

    static func zstdParams(_ options: StdKitZstdCompressionOptions) -> [StdKitParameterSpec] {
        var params = Self.scalarParams(family: StdKitParameterFamily.zstd, [
            (StdKitZstdParameter.hashBits, options.hashBits),
            (StdKitZstdParameter.maxChain, options.maxChain),
            (StdKitZstdParameter.niceLen, options.niceLen),
            (StdKitZstdParameter.searchWindow, options.searchWindow),
            (StdKitZstdParameter.lazy, options.lazy),
            (StdKitZstdParameter.skipInteriorInsert, options.skipInteriorInsert),
            (StdKitZstdParameter.doubleHash, options.doubleHash),
            (StdKitZstdParameter.rowMatch, options.rowMatch),
        ])
        if let strategy = options.strategy {
            params.append(Self.scalarParam(
                family: StdKitParameterFamily.zstd,
                ordinal: StdKitZstdParameter.strategy,
                value: strategy.rawValue,
            ))
        }
        if let entropy = options.entropy {
            params.append(Self.scalarParam(
                family: StdKitParameterFamily.zstd,
                ordinal: StdKitZstdParameter.entropy,
                value: entropy ? 1 : 0,
            ))
        }

        if !options.dictionary.isEmpty {
            params.insert(
                .bytes(.init(
                    family: StdKitParameterFamily.zstd,
                    ordinal: StdKitZstdParameter.dictionary,
                    data: options.dictionary,
                    commands: Self.queryWrite,
                    direction: .in,
                )),
                at: 0,
            )
        }
        return params
    }

    static func lzmaCompressionParams(_ options: StdKitLzmaCompressionOptions) -> [StdKitParameterSpec] {
        scalarParams(family: StdKitParameterFamily.lzma, [
            (StdKitLzmaParameter.matchFinderDepth, options.matchFinderDepth),
            (StdKitLzmaParameter.lazy, options.lazy),
            (StdKitLzmaParameter.niceLen, options.niceLen),
            (StdKitLzmaParameter.matchFinder, options.matchFinder),
        ])
    }

    static func deflateParams(_ options: StdKitFlateCompressionOptions) -> [StdKitParameterSpec] {
        var params = Self.scalarParams(family: StdKitParameterFamily.deflate, [
            (StdKitDeflateParameter.good, options.good),
            (StdKitDeflateParameter.nice, options.nice),
            (StdKitDeflateParameter.lazy, options.lazy),
            (StdKitDeflateParameter.chain, options.chain),
        ])

        if options.optimal != 0 {
            params.append(Self.scalarParam(
                family: StdKitParameterFamily.deflate,
                ordinal: StdKitDeflateParameter.optimal,
                value: options.optimal,
            ))
        } else if let strategy = options.strategy {
            params.append(Self.scalarParam(
                family: StdKitParameterFamily.deflate,
                ordinal: StdKitDeflateParameter.strategy,
                value: strategy.rawValue,
            ))
        }
        return params
    }

    static func xzParams(_ options: StdKitXZCompressionOptions) -> [StdKitParameterSpec] {
        var params = Self.scalarParams(family: StdKitParameterFamily.xz, [
            (StdKitXzParameter.check, options.check),
            (StdKitXzParameter.filters, options.filters),
        ])
        if let blockSize = options.blockSize {
            params.append(Self.scalarParam(
                family: StdKitParameterFamily.xz,
                ordinal: StdKitXzParameter.blockSize,
                value: blockSize,
            ))
        }

        if options.filters == StdKitXZFilter.delta.rawValue, let distance = options.deltaDistance {
            params.append(Self.scalarParam(
                family: StdKitParameterFamily.delta,
                ordinal: StdKitDeltaParameter.distance,
                value: distance,
            ))
        }
        return params
    }

    static func brotliParams(_ options: StdKitBrotliCompressionOptions) -> [StdKitParameterSpec] {
        [
            scalarParam(
                family: StdKitParameterFamily.zstd,
                ordinal: StdKitBrotliParameter.quality,
                value: options.quality,
            ),
        ]
    }

    static func ppmdParams(_ options: StdKitPpmdCompressionOptions) -> [StdKitParameterSpec] {
        scalarParams(family: StdKitParameterFamily.ppmd, [
            (StdKitPpmdParameter.order, options.order),
            (StdKitPpmdParameter.memory, options.memory),
        ], excluding: nil)
    }

    static func ppmdUnpackSizeParam(_ size: UInt64) -> StdKitParameterSpec {
        scalarParam(
            family: StdKitParameterFamily.ppmd,
            ordinal: StdKitPpmdParameter.unpackSize,
            value: size,
            commands: StdKitCommandMask.all,
        )
    }

    static func bcjParams(_ options: StdKitBcjCompressionOptions) -> [StdKitParameterSpec] {
        scalarParams(
            family: StdKitParameterFamily.delta,
            [
                (StdKitBcjParameter.kind, options.kind),
                (StdKitBcjParameter.startOffset, options.startOffset),
            ],
            commands: StdKitCommandMask.all,
            excluding: nil,
        )
    }

    static func deltaDistanceParam(_ distance: UInt64) -> StdKitParameterSpec {
        scalarParam(
            family: StdKitParameterFamily.delta,
            ordinal: StdKitDeltaParameter.distance,
            value: distance,
            commands: StdKitCommandMask.all,
        )
    }

    static func bcj2DecodeParams(_ options: StdKitBcj2DecodingOptions) -> [StdKitParameterSpec] {
        var params: [StdKitParameterSpec] = []
        for (ordinal, stream) in [
            (StdKitBcj2Parameter.callStream, options.callStream),
            (StdKitBcj2Parameter.jumpStream, options.jumpStream),
            (StdKitBcj2Parameter.rcStream, options.rcStream),
        ] where !stream.isEmpty {
            params.append(.bytes(.init(
                family: StdKitParameterFamily.delta,
                ordinal: ordinal,
                data: stream,
                commands: StdKitCommandMask.all,
                direction: .in,
            )))
        }
        if options.unpackedSize > 0 {
            params.append(Self.scalarParam(
                family: StdKitParameterFamily.delta,
                ordinal: StdKitBcj2Parameter.unpackedSize,
                value: options.unpackedSize,
                commands: StdKitCommandMask.all,
            ))
        }
        return params
    }

    static func rarRecoveryParam(_ percent: UInt64) -> StdKitParameterSpec {
        scalarParam(
            family: StdKitParameterFamily.rar,
            ordinal: StdKitRarParameter.recoveryPercent,
            value: percent,
        )
    }

    static func sevenZipHeaderParam(_ encode: UInt64) -> StdKitParameterSpec {
        scalarParam(
            family: StdKitParameterFamily.sevenZip,
            ordinal: StdKitSevenZipParameter.headerEncode,
            value: encode,
            commands: StdKitCommandMask.all,
        )
    }

    static func rarHeaderParam(_ options: StdKitRARCompressionOptions) -> StdKitParameterSpec {
        scalarParam(
            family: StdKitParameterFamily.rar,
            ordinal: StdKitRarParameter.headerEncode,
            value: options.encryptHeaders ? 2 : 0,
            commands: StdKitCommandMask.all,
        )
    }
}
