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

extension ArchiveEncryption {
    var isEncrypted: Bool {
        if case .encrypted = self { true } else { false }
    }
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

    enum Secondary: Sendable {
        case savePreset
        case absent
    }

    enum Presets: Sendable, Equatable {
        case archive
        case compress
        case extract
        case absent
    }

    struct Destination: Sendable {
        enum Base: Sendable {
            case sourceStem
            case sourceFileName
        }

        enum ExtensionPolicy: Sendable {
            case formatPreferred(fallback: String)
            case asIs
        }

        let titleKey: String
        let base: Base?
        let stylesName: Bool
        let fallbackKey: String?
        let extensionPolicy: ExtensionPolicy
    }

    let source: Source
    let format: FormatRow
    let destination: Destination
    let options: Options
    let secondary: Secondary
    let presets: Presets
    let progressTitleKey: String
    let width: CGFloat
    let showsCapacityGauge: Bool
    let showsPresetChooser: Bool
    let probesEncryption: Bool
    let reportsCapacity: Bool
    let producedDirectoryHint: Bool
    let showsPlanningBound: Bool
}

extension OperationForm {
    static let rows: [OperationKind: OperationForm] = [
        .archive: OperationForm(
            source: .multiple,
            format: .picker(titleKey: "common.format"),
            destination: Destination(
                titleKey: "sheet.destination",
                base: .sourceStem,
                stylesName: true,
                fallbackKey: "sheet.archive",
                extensionPolicy: .formatPreferred(fallback: "archive"),
            ),
            options: .compression,
            secondary: .savePreset,
            presets: .archive,
            progressTitleKey: "operation.archiving",
            width: Dimensions.OperationSheet.archiveWidth,
            showsCapacityGauge: false,
            showsPresetChooser: false,
            probesEncryption: false,
            reportsCapacity: false,
            producedDirectoryHint: false,
            showsPlanningBound: false,
        ),
        .compress: OperationForm(
            source: .single(titleKey: "sheet.sourceFile", emptyKey: "sheet.sourceFile.empty"),
            format: .picker(titleKey: "sheet.codec"),
            destination: Destination(
                titleKey: "sheet.destination",
                base: .sourceFileName,
                stylesName: true,
                fallbackKey: "sheet.archive",
                extensionPolicy: .formatPreferred(fallback: "archive"),
            ),
            options: .compression,
            secondary: .savePreset,
            presets: .compress,
            progressTitleKey: "operation.compressing",
            width: Dimensions.OperationSheet.width,
            showsCapacityGauge: false,
            showsPresetChooser: false,
            probesEncryption: false,
            reportsCapacity: false,
            producedDirectoryHint: false,
            showsPlanningBound: true,
        ),
        .unarchive: OperationForm(
            source: .archive,
            format: .detected(labelKey: "common.format"),
            destination: Destination(
                titleKey: "sheet.unarchiveTo",
                base: nil,
                stylesName: false,
                fallbackKey: nil,
                extensionPolicy: .asIs,
            ),
            options: .extraction,
            secondary: .savePreset,
            presets: .extract,
            progressTitleKey: "operation.unarchiving",
            width: Dimensions.OperationSheet.width,
            showsCapacityGauge: true,
            showsPresetChooser: true,
            probesEncryption: true,
            reportsCapacity: true,
            producedDirectoryHint: true,
            showsPlanningBound: false,
        ),
        .decompress: OperationForm(
            source: .single(titleKey: "sheet.sourceFile", emptyKey: "sheet.sourceFile.empty"),
            format: .detected(labelKey: "sheet.detectedCodec"),
            destination: Destination(
                titleKey: "sheet.destination",
                base: .sourceStem,
                stylesName: false,
                fallbackKey: "operation.decompress.destinationPlaceholder",
                extensionPolicy: .asIs,
            ),
            options: .decompression,
            secondary: .absent,
            presets: .absent,
            progressTitleKey: "operation.decompressing",
            width: Dimensions.OperationSheet.width,
            showsCapacityGauge: false,
            showsPresetChooser: false,
            probesEncryption: false,
            reportsCapacity: false,
            producedDirectoryHint: true,
            showsPlanningBound: false,
        ),
    ]
}

extension OperationKind {
    var form: OperationForm {
        guard let form = OperationForm.rows[self] else {
            preconditionFailure("every operation kind states one form row")
        }

        return form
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
