public import Backend
public import Foundation
public import Shared
import Macros

public enum OperationRequest: Sendable, Equatable {
    case run(TaskRecord)
    case suspend(TaskID)
    case cancel(TaskID)
}

public enum OperationOutcome: Sendable, Equatable {
    case completed
    case failed
    case suspended
}

public enum ArchiveEncryption: Equatable, Sendable {
    case clear
    case encrypted(readableEntries: Bool)
}

struct OperationForm: Sendable {
    enum Source: Sendable {
        case multiple
        case single(titleKey: String, emptyKey: String)
        case archive
    }

    enum FormatRow: Sendable {
        case picker(titleKey: String)
        case detected(labelKey: String)
    }

    enum Options: Sendable {
        case compression
        case extraction
        case decompression
    }

    enum Naming: Sendable {
        case archive
        case compress
        case decompress
        case directory
    }

    enum Presets: Sendable, Equatable {
        case archive
        case compress
        case extract
        case absent
    }

    let source: Source
    let format: FormatRow
    let destinationTitleKey: String
    let options: Options
    let naming: Naming
    let presets: Presets
    let progressTitleKey: String
    let width: CGFloat
    let showsCapacityGauge: Bool
    let showsPresetChooser: Bool
    let showsSavePreset: Bool
}

extension OperationKind {
    var form: OperationForm {
        switch self {
        case .archive:
            OperationForm(
                source: .multiple,
                format: .picker(titleKey: "common.format"),
                destinationTitleKey: "sheet.destination",
                options: .compression,
                naming: .archive,
                presets: .archive,
                progressTitleKey: "operation.archiving",
                width: Dimensions.OperationSheet.archiveWidth,
                showsCapacityGauge: false,
                showsPresetChooser: false,
                showsSavePreset: true,
            )

        case .compress:
            OperationForm(
                source: .single(titleKey: "sheet.sourceFile", emptyKey: "sheet.sourceFile.empty"),
                format: .picker(titleKey: "sheet.codec"),
                destinationTitleKey: "sheet.destination",
                options: .compression,
                naming: .compress,
                presets: .compress,
                progressTitleKey: "operation.compressing",
                width: Dimensions.OperationSheet.width,
                showsCapacityGauge: false,
                showsPresetChooser: false,
                showsSavePreset: true,
            )

        case .unarchive:
            OperationForm(
                source: .archive,
                format: .detected(labelKey: "common.format"),
                destinationTitleKey: "sheet.unarchiveTo",
                options: .extraction,
                naming: .directory,
                presets: .extract,
                progressTitleKey: "operation.unarchiving",
                width: Dimensions.OperationSheet.width,
                showsCapacityGauge: true,
                showsPresetChooser: true,
                showsSavePreset: true,
            )

        case .decompress:
            OperationForm(
                source: .single(titleKey: "sheet.sourceFile", emptyKey: "sheet.sourceFile.empty"),
                format: .detected(labelKey: "sheet.detectedCodec"),
                destinationTitleKey: "sheet.destination",
                options: .decompression,
                naming: .decompress,
                presets: .absent,
                progressTitleKey: "operation.decompressing",
                width: Dimensions.OperationSheet.width,
                showsCapacityGauge: false,
                showsPresetChooser: false,
                showsSavePreset: false,
            )
        }
    }
}

public enum OperationFormatting {
    public static func descriptor(for kind: OperationKind) -> OperationKind.Descriptor {
        let prefix = "operation.\(kind.rawValue)"
        return OperationKind.Descriptor(
            verb: #localized(prefix),
            progressTitle: #localized(kind.form.progressTitleKey),
            missingSourceNotice: #localized("\(prefix).missingSource"),
            unavailableNotice: #localized("\(prefix).unavailable"),
            directoryRejectedNotice: kind.acceptsDirectories ? "" : #localized("\(prefix).directoryRejected"),
            success: OperationKind.Success(
                defaultMessage: #localized("\(prefix).success.default"),
                formatKey: "\(prefix).success",
            ),
        )
    }

    public static func successMessage(for kind: OperationKind, output: String?) -> String {
        let success = descriptor(for: kind).success
        guard let output else { return success.defaultMessage }

        let name = URL(filePath: output, directoryHint: .notDirectory).lastPathComponent
        return Localization.resolve(success.formatKey, name)
    }

    static func byteCount(_ measurement: Measurement<UnitInformationStorage>) -> String {
        let value = measurement.converted(to: .bytes).value
        guard value.isFinite else { return Formatting.byteCount(0) }

        return Formatting.byteCount(UInt64(min(max(0, value.rounded()), Double(UInt64.max).nextDown)))
    }
}

public enum OperationNotice: Equatable, Sendable {
    case gateUnavailable(OperationKind)
    case singleFileFormat(Workflow)
    case capabilityNote(String)
    case directoryRejected(OperationKind)
    case missingSource(OperationKind)
    case canceled
    case completed(OperationKind, output: String?)

    public var message: String {
        switch self {
        case let .gateUnavailable(kind):
            OperationFormatting.descriptor(for: kind).unavailableNotice

        case let .singleFileFormat(workflow):
            switch workflow {
            case .compress:
                #localized("operation.formatArchived")

            case .decompress:
                #localized("operation.formatUnarchived")

            case .archive, .browseArchive, .unarchive:
                #localized("operation.formatDecompressed")
            }

        case let .capabilityNote(note):
            note

        case let .directoryRejected(kind):
            OperationFormatting.descriptor(for: kind).directoryRejectedNotice

        case let .missingSource(kind):
            OperationFormatting.descriptor(for: kind).missingSourceNotice

        case .canceled:
            #localized("operation.canceled")

        case let .completed(kind, output):
            OperationFormatting.successMessage(for: kind, output: output)
        }
    }
}
