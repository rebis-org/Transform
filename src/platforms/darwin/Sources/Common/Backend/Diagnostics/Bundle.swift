public import Foundation
import AppleArchive
import Compression
import Dx
import Macros
import Substrate
import System

@MemberwiseInit
public struct DiagnosticBundleOptions: Sendable {
    public var includeLogs: Bool = true
    public var password: String?
}

public enum DiagnosticBundleError: Error, DescribedError, ErrorChain {
    case couldNotCreateArchiveStream
    case couldNotCreateCompressionStream
    case couldNotCreateEncryptionStream
    case noDiagnosticContent
    case passwordTooShort(minimum: Int)
}

public enum DiagnosticBundle {
    public static let minimumPasswordLength = 20

    static let textEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()

            try container.encode(
                date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)),
            )
        }
        return encoder
    }()

    private static let draftPrefix = "Diagnostics-"
    private static let draftLifetime: TimeInterval = 24 * 60 * 60

    public static func exportBundle(to url: URL, options: DiagnosticBundleOptions) async throws {
        Logs.emit(
            "diagnostics.bundle.started",
            category: .diagnostics,
            fields: [
                "includeLogs": .flag(options.includeLogs),
                "encrypted": .flag(options.password?.isEmpty == false),
            ],
        )
        do {
            try await writeBundle(to: url, options: options)
            let size = FileTree.byteCount(ofFile: url)
            Logs.emit(
                "diagnostics.bundle.completed",
                category: .diagnostics,
                fields: ["bytes": .integer(Int64(size))],
            )
        } catch {
            Logs.emit(
                "diagnostics.bundle.failed",
                category: .diagnostics,
                level: .error,
                message: failure("export diagnostic bundle"),
                error: error,
            )
            throw error
        }
    }

    private static func writeBundle(to url: URL, options: DiagnosticBundleOptions) async throws {
        if let password = options.password, !password.isEmpty, password.count < minimumPasswordLength {
            throw DiagnosticBundleError.passwordTooShort(minimum: minimumPasswordLength)
        }

        let prepared = try await prepareBundleDirectory(includeLogs: options.includeLogs)
        defer { FileTree.remove(prepared.directory) }

        guard prepared.includedReports || options.includeLogs else {
            throw DiagnosticBundleError.noDiagnosticContent
        }

        try DiagnosticsContainer.ensure(url.deletingLastPathComponent())

        let stagedURL = Emission.stagingURL(near: url)
        do {
            let destinationPath = FilePath(stagedURL.path)
            try ArchiveByteStream.withFileStream(
                path: destinationPath,
                mode: .writeOnly,
                options: [.create, .truncate],
                permissions: .ownerReadWrite,
            ) { fileStream in
                let protection: BundleProtection =
                    if let password = options.password, !password.isEmpty {
                        .password(password)
                    } else {
                        .unprotected
                    }
                try writeArchive(from: prepared.directory, to: fileStream, protection: protection)
            }
            try Emission.commit(stagedURL, to: url)
        } catch {
            try? Emission.discard(stagedURL)
            throw error
        }
    }

    private struct PreparedBundle {
        var directory: URL
        var includedReports: Bool
    }

    private static func prepareBundleDirectory(includeLogs: Bool) async throws -> PreparedBundle {
        StaleFiles.remove(
            in: Temporary.directory(),
            matchingPrefix: draftPrefix,
            olderThan: Date(timeIntervalSinceNow: -draftLifetime),
            directoriesOnly: true,
        )

        let temporaryDirectory = Temporary.directory()
            .folder("\(draftPrefix)\(UUID().uuidString)")
        try DiagnosticsContainer.ensure(temporaryDirectory)

        var includedReports = false
        let reports = ReportCatalog.all()
        if !reports.isEmpty {
            let directory = temporaryDirectory.folder("reports")
            try DiagnosticsContainer.ensure(directory)
            for report in reports {
                try FileManager.default.copyItem(
                    at: report.directory,
                    to: directory.folder(report.id),
                )
            }
            includedReports = true
        }

        if includeLogs {
            let logsURL = temporaryDirectory.file("logs.ndjson")
            try await LogPersistence.export(to: logsURL)

            let sessionURL = temporaryDirectory.file("session.ndjson")
            try LogExport.exportSession(to: sessionURL)
        }

        let metadataURL = temporaryDirectory.file("metadata.json")
        try DiagnosticBundleMetadata.current().write(to: metadataURL)

        let statisticsURL = temporaryDirectory.file("stats.json")
        let statistics = try textEncoder.encode(Log.shared.statistics())
        try statistics.write(to: statisticsURL, options: .atomic)

        return PreparedBundle(directory: temporaryDirectory, includedReports: includedReports)
    }

    private enum BundleProtection {
        case unprotected
        case password(String)

        func wrap(_ stream: ArchiveByteStream) throws -> ArchiveByteStream {
            switch self {
            case .unprotected:
                guard let compressionStream = ArchiveByteStream.compressionStream(
                    using: .lzfse,
                    writingTo: stream,
                ) else {
                    throw DiagnosticBundleError.couldNotCreateCompressionStream
                }

                return compressionStream

            case let .password(password):
                let context = ArchiveEncryptionContext(
                    profile: .hkdf_sha256_aesctr_hmac__scrypt__none,
                    compressionAlgorithm: .lzfse,
                )
                try context.setPassword(password)
                guard let encryptionStream = ArchiveByteStream.encryptionStream(
                    writingTo: stream,
                    encryptionContext: context,
                ) else {
                    throw DiagnosticBundleError.couldNotCreateEncryptionStream
                }

                return encryptionStream
            }
        }
    }

    private static func writeArchive(
        from directory: URL,
        to fileStream: ArchiveByteStream,
        protection: BundleProtection,
    ) throws {
        let wrapped = try protection.wrap(fileStream)
        defer { try? wrapped.close() }

        guard let archiveStream = ArchiveStream.encodeStream(writingTo: wrapped) else {
            throw DiagnosticBundleError.couldNotCreateArchiveStream
        }

        defer { try? archiveStream.close() }

        try archiveStream.writeDirectoryContents(
            archiveFrom: FilePath(directory.fileSystemPath),
            path: nil,
            keySet: .defaultForArchive,
        )
    }
}

private struct DiagnosticBundleMetadata: Codable, Sendable {
    let exportedAt: Date
    let appVersion: String
    let buildVersion: String
    let osVersion: String
    let bundleIdentifier: String

    static func current() -> Self {
        let process = ProcessIdentity.current
        return Self(
            exportedAt: Date(),
            appVersion: process.version,
            buildVersion: process.buildVersion,
            osVersion: process.osVersion,
            bundleIdentifier: process.bundleID,
        )
    }

    func write(to url: URL) throws {
        try DiagnosticBundle.textEncoder.encode(self).write(to: url, options: .atomic)
    }
}
