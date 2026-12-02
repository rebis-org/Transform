import Foundation
import Library
import Macros
import Substrate

public struct CapabilityProbe: Sendable {
    public init() {}

    public func characterizeCurrentBackend() throws -> Capabilities {
        try Self.verifyHealth()

        let catalog: CatalogSurface
        do {
            catalog = try Catalog.fetch()
        } catch {
            Logs.emit(
                "engine.catalog.fetchFailed",
                category: .engine,
                level: .notice,
                message: failure("fetch the StdK catalog during capability characterization"),
                error: error,
            )
            catalog = CatalogSurface(profiles: [])
        }
        return Capabilities(
            formats: Self.matrix.formats,
            catalogProfiles: catalog.profiles,
        )
    }

    static func verifyHealth() throws {
        try Logs.withSpan("engine.healthProbe", category: .engine) { _ in
            let payload = Data("transform".utf8)
            let plan = StdKitCallPlan(
                operation: .write,
                profile: .testEchoProfile,
                targetCommand: nil,
                source: .bytes(payload),
                capabilities: StdKitResourceCapability.directBuffer
                    | StdKitResourceCapability.seek | StdKitResourceCapability.range,
            )

            let buffer = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: payload.count)
            defer { unsafe buffer.deallocate() }

            let outcome = try unsafe Envelope.execute(
                plan: plan,
                sinkBuffer: buffer,
                includeSink: true,
                execution: StdKitExecutionPreferences(),
                context: "health probe",
            )
            _ = try Envelope.check(outcome, context: "health probe")
            guard outcome.responseByteLength == UInt64(payload.count),
                  unsafe payload.elementsEqual(UnsafeBufferPointer(start: buffer.baseAddress, count: payload.count))
            else {
                throw StdKitError.invalidOutput("StdK test_echo round trip returned unexpected bytes.")
            }
        }
    }

    public static let matrix = Capabilities(
        // GENERATED FORMAT MATRIX BEGIN (make generate formats)
        // GENERATED from src/common/pipeline/sources/vocabulary/formats.pkl.
        formats: [
            FormatCapability(
                format: .zip,
                disclosure: .fullWorkflow,
                workflows: [.archive, .browseArchive, .unarchive],
                createConstraint: .utf8TextEntriesOnly,
                notes: [
                    "The kernel parses entry metadata from the central directory; enumeration and entry payload are delegated to StdK ordinals.",
                    "Creation writes an archive comment of up to 65 535 bytes.",
                    "Extraction reads each entry by ordinal into memory and writes it under path-containment checks.",
                    "Passwords are handled by the StdK crypto profile.",
                    "A spanning set is joined by the kernel before any reader opens it; a part opened alone is not an archive.",
                ],
            ),
            FormatCapability(
                format: .tar,
                disclosure: .fullWorkflow,
                workflows: [.archive, .browseArchive, .unarchive],
                createConstraint: .utf8TextEntriesOnly,
                notes: [
                    "Creation carries each entry's Unix permission bits through the entry mode parameter; an absent mode defaults to 0o644.",
                    "A GNU multi-volume set continues members cut at a volume boundary under 'M' headers; reads walk the chain and reassemble each member.",
                    "Listing parses ustar, GNU longname, and pax headers locally; enumeration and entry payload are delegated to StdK.",
                ],
            ),
            FormatCapability(
                format: .tgz,
                disclosure: .fullWorkflow,
                workflows: [.archive, .browseArchive, .unarchive],
                createConstraint: .utf8TextEntriesOnly,
                notes: ["Composes the TAR and gzip profiles."],
            ),
            FormatCapability(
                format: .tbz2,
                disclosure: .fullWorkflow,
                workflows: [.archive, .browseArchive, .unarchive],
                createConstraint: .utf8TextEntriesOnly,
                notes: ["Composes the TAR and bzip2 profiles."],
            ),
            FormatCapability(
                format: .txz,
                disclosure: .fullWorkflow,
                workflows: [.archive, .browseArchive, .unarchive],
                createConstraint: .utf8TextEntriesOnly,
                notes: ["Composes the TAR and xz profiles."],
            ),
            FormatCapability(
                format: .tzst,
                disclosure: .fullWorkflow,
                workflows: [.archive, .browseArchive, .unarchive],
                createConstraint: .utf8TextEntriesOnly,
                notes: ["Composes the TAR and zstd profiles."],
            ),
            FormatCapability(
                format: .gzip,
                disclosure: .fullWorkflow,
                workflows: [.compress, .decompress],
            ),
            FormatCapability(
                format: .zlib,
                disclosure: .fullWorkflow,
                workflows: [.compress, .decompress],
            ),
            FormatCapability(
                format: .xz,
                disclosure: .partialWorkflow,
                workflows: [.compress, .decompress],
                notes: [
                    "Decoding requires a caller-provided dictionary size, capped at 64 MiB.",
                    "Verified delivery is available on this profile. Other formats deliver provisional results.",
                ],
            ),
            FormatCapability(
                format: .zstd,
                disclosure: .partialWorkflow,
                workflows: [.compress, .decompress],
                notes: [
                    "The profile requires a window size; it defaults to 8 MiB.",
                    "Seekable frames write a trailing seek table. Decoding routes on that footer and verifies each frame checksum, and the frame size defaults to 1 MiB.",
                    "Verified delivery is available on this profile. Other formats deliver provisional results.",
                ],
            ),
            FormatCapability(
                format: .lzma,
                disclosure: .partialWorkflow,
                workflows: [.compress, .decompress],
                notes: ["Standalone .lzma files encode and decode through the lzma_file profile."],
            ),
            FormatCapability(
                format: .lzma2,
                disclosure: .partialWorkflow,
                workflows: [.compress, .decompress],
                notes: ["Decoding requires a caller-provided dictionary size."],
            ),
            FormatCapability(
                format: .sevenZip,
                disclosure: .fullWorkflow,
                workflows: [.archive, .browseArchive, .unarchive],
                createConstraint: .utf8TextEntriesOnly,
                notes: [
                    "Creation uses the coded profile; extraction and browsing use the decoded profile.",
                    "The entry method selects the coder or the Delta/BCJ/BCJ2 filter chain per archive.",
                    "Creation accepts an AES-256 password; encrypted entries disable solid packing.",
                    "The kernel parses entry metadata from the archive header and rejects encoded headers, external name streams, and additional streams on read. Metadata carries no modification time, mode, or method.",
                    "A byte-split set is joined by the kernel before any reader opens it; a part opened alone is not an archive.",
                    "Enumeration and entry payload are delegated to StdK.",
                ],
            ),
            FormatCapability(
                format: .rar,
                disclosure: .fullWorkflow,
                workflows: [.archive, .browseArchive, .unarchive],
                createConstraint: .utf8TextEntriesOnly,
                notes: [
                    "RAR5 creation uses the pack50 writer (store or LZ). Directories are implied by file paths, and symbolic links are stored as their target text.",
                    "RAR4 and RAR5 decoding covers PPMd, RARVM filters, and BLAKE2sp-verified entries.",
                    "RAR5 password-protected entries decode through the StdK crypto profile. RAR4 encryption and encrypted headers are unsupported.",
                    "A RAR5 volume set lists and extracts through the volume entry: every part opens on the RAR5 signature, the head part is the source image, and the tail parts ride each engine call as repeated volume parameters in part order. A password-protected set reports unsupported, and a lone part is a single-file archive.",
                    "The kernel parses entry metadata from the block stream; enumeration and entry payload are delegated to StdK ordinals.",
                ],
            ),
            FormatCapability(
                format: .bzip2,
                disclosure: .partialWorkflow,
                workflows: [.compress, .decompress],
                notes: [
                    "Compression supports a configurable block size.",
                    "Decoding covers randomised blocks.",
                ],
            ),
            FormatCapability(
                format: .lz4,
                disclosure: .fullWorkflow,
                workflows: [.compress, .decompress],
                notes: ["Decoding covers legacy frames."],
            ),
            FormatCapability(
                format: .deflate,
                disclosure: .fullWorkflow,
                workflows: [.compress, .decompress],
                notes: ["Raw-deflate decompression also rides the stepped session when that transport is selected."],
            ),
            FormatCapability(
                format: .brotli,
                disclosure: .fullWorkflow,
                workflows: [.compress, .decompress],
                notes: ["Delivery is provisional: verified delivery is not available on this profile."],
            ),
            FormatCapability(
                format: .lzo,
                disclosure: .fullWorkflow,
                workflows: [.compress, .decompress],
                notes: ["Delivery is provisional: verified delivery is not available on this profile."],
            ),
            FormatCapability(
                format: .ppmd,
                disclosure: .fullWorkflow,
                workflows: [.compress, .decompress],
            ),
            FormatCapability(
                format: .delta,
                disclosure: .fullWorkflow,
                workflows: [.compress, .decompress],
            ),
            FormatCapability(
                format: .bcj,
                disclosure: .fullWorkflow,
                workflows: [.compress, .decompress],
            ),
            FormatCapability(
                format: .bcj2,
                disclosure: .fullWorkflow,
                workflows: [.decompress],
            ),
            FormatCapability(
                format: .cpio,
                disclosure: .fullWorkflow,
                workflows: [.archive, .browseArchive, .unarchive],
                createConstraint: .utf8TextEntriesOnly,
                notes: [
                    "Binary, odc, newc, and crc archives list and extract. Entry payloads are stored, so reads stay inside the kernel.",
                    "Creation writes the interop-verified newc, crc, and odc subset.",
                ],
            ),
            FormatCapability(
                format: .xar,
                disclosure: .fullWorkflow,
                workflows: [.archive, .browseArchive, .unarchive],
                createConstraint: .utf8TextEntriesOnly,
            ),
            FormatCapability(
                format: .pkg,
                disclosure: .fullWorkflow,
                workflows: [.archive, .browseArchive, .unarchive],
                createConstraint: .utf8TextEntriesOnly,
                notes: [
                    "A .pkg is a XAR shell whose Payload member holds the package payload. Listing, extraction, and creation address the payload entries directly, never the shell members.",
                    "Creation replays the measured cpio, payload-compression, and XAR-shell pipeline, so the shell blocks are regenerated and never copied.",
                    "Detection rides the file name: the XAR shell magic cannot separate a package from a plain archive.",
                ],
            ),
            FormatCapability(
                format: .xip,
                disclosure: .fullWorkflow,
                workflows: [.archive, .browseArchive, .unarchive],
                createConstraint: .utf8TextEntriesOnly,
                notes: ["A .xip is a XAR shell around a pbzx chunk stream of a cpio payload. Listing, extraction, and creation address the payload entries directly, never the shell blocks."],
            ),
            FormatCapability(
                format: .wim,
                disclosure: .fullWorkflow,
                workflows: [.archive, .browseArchive, .unarchive],
                createConstraint: .utf8TextEntriesOnly,
            ),
            FormatCapability(
                format: .squashfs,
                disclosure: .fullWorkflow,
                workflows: [.archive, .browseArchive, .unarchive],
                createConstraint: .utf8TextEntriesOnly,
            ),
            FormatCapability(
                format: .iso,
                disclosure: .fullWorkflow,
                workflows: [.archive, .browseArchive, .unarchive],
                createConstraint: .utf8TextEntriesOnly,
                notes: [
                    "Plain ISO 9660 directory records list and extract. Rock Ridge and Joliet metadata are out of scope, and multi-extent files fail the open.",
                    "Creation rides the StdK envelope.",
                ],
            ),
            FormatCapability(
                format: .dwarfs,
                disclosure: .fullWorkflow,
                workflows: [.archive, .browseArchive, .unarchive],
                createConstraint: .utf8TextEntriesOnly,
            ),
            FormatCapability(
                format: .apfs,
                disclosure: .fullWorkflow,
                workflows: [.archive, .browseArchive, .unarchive],
                createConstraint: .utf8TextEntriesOnly,
                notes: [
                    "Listing and extraction walk a raw APFS container image; entry metadata rides the engine per ordinal.",
                    "Creation writes a fresh single-volume, mkfs-shaped image: one physical file-system tree and one container object map, with no checkpoint area.",
                ],
            ),
        ],
        // GENERATED FORMAT MATRIX END
    )
}

@MemberwiseInit
public struct CatalogProfile: Codable, Equatable, Sendable {
    public var name: String

    public var commandMask: UInt32
    public var capabilityMask: UInt32
    public var sizing: String
    public var commit: String

    enum CodingKeys: String, CodingKey {
        case name = "name"
        case commandMask = "command_mask"
        case capabilityMask = "capability_mask"
        case sizing = "sizing"
        case commit = "commit"
    }
}

@MemberwiseInit
public struct CatalogSurface: Codable, Equatable, Sendable {
    public var profiles: [CatalogProfile]

    enum CodingKeys: String, CodingKey {
        case profiles = "descriptors"
    }
}

public enum Catalog: Sendable {
    public static func fetch() throws -> CatalogSurface {
        try Logs.withSpan("engine.catalog", category: .engine) { _ in
            try JSONDecoder().decode(CatalogSurface.self, from: Envelope.runCatalog())
        }
    }
}

public enum StdKitABIValidator {
    public enum Outcome: Sendable, Equatable {
        case ok

        case structureHandshakeFailed(UInt32)

        case sessionBoundaryMissing
    }

    private static let proof: Locked<Outcome?> = Locked(nil)

    @discardableResult
    public static func validate() -> Outcome {
        provenOutcome()
    }

    static func ensure() throws {
        if let error = error(for: provenOutcome()) {
            throw error
        }
    }

    static func error(for outcome: Outcome) -> StdKitError? {
        switch outcome {
        case .ok:
            nil

        case let .structureHandshakeFailed(status):
            StdKitError.internalFailure(
                "StdK rejected a deliberately malformed envelope with status \(status); the loaded library does not enforce structure_size, so the binary artifacts are mismatched.",
            )

        case .sessionBoundaryMissing:
            StdKitError.unsupportedOperation(
                "The loaded StdK reports no gzip decode session; the session boundary is absent, so the binary artifacts are mismatched.",
            )
        }
    }

    private static func provenOutcome() -> Outcome {
        let (outcome, fresh) = proof.withLock { current -> (Outcome, Bool) in
            if let current {
                return (current, false)
            }
            let fresh = unsafe probe()
            current = fresh
            return (fresh, true)
        }
        if fresh {
            emit(for: outcome)
        }
        return outcome
    }

    private static func emit(for outcome: Outcome) {
        let error = error(for: outcome)
        switch outcome {
        case .ok:
            unsafe Logs.emit(
                "engine.handshake.ok",
                category: .engine,
                level: .debug,
                message: "StdK ABI handshake succeeded",
                fields: [
                    "nodeBytes": .integer(Int64(MemoryLayout<stdk_node>.size)),
                    "envelopeBytes": .integer(Int64(MemoryLayout<stdk_call_envelope>.size)),
                    "completionBytes": .integer(Int64(MemoryLayout<stdk_completion>.size)),
                ],
            )

        case let .structureHandshakeFailed(status):
            Logs.emit(
                "engine.handshake.structureFailed",
                category: .engine,
                level: .error,
                message: failure("validate StdK ABI handshake"),
                fields: ["status": .integer(Int64(status))],
                error: error,
            )

        case .sessionBoundaryMissing:
            Logs.emit(
                "engine.handshake.sessionBoundaryMissing",
                category: .engine,
                level: .error,
                message: failure("validate StdK session boundary"),
                error: error,
            )
        }
    }

    @unsafe
    private static func probe() -> Outcome {
        var envelope = unsafe stdk_call_envelope()
        unsafe envelope.structure_size = 0
        let status = unsafe stdk_call(&envelope)
        guard status == StdKitStatusCode.invalidCall.rawValue || status == StdKitStatusCode.unsupported.rawValue else {
            return .structureHandshakeFailed(status)
        }
        guard unsafe stdk_session_storage("gzip", "decode") > 0,
              unsafe stdk_session_storage("deflate", "decode") > 0
        else {
            return .sessionBoundaryMissing
        }

        return .ok
    }
}
