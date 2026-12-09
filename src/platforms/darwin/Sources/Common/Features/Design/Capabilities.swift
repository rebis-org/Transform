public import Backend
package import SwiftUI
import Macros
import Shared

extension Workflow {
    fileprivate var labelKey: String {
        switch self {
        case .archive:
            "operation.archive"

        case .browseArchive:
            "browser.title"

        case .unarchive:
            "operation.unarchive"

        case .compress:
            "operation.compress"

        case .decompress:
            "operation.decompress"
        }
    }
}

extension Disclosure {
    fileprivate var labelKey: String {
        switch self {
        case .fullWorkflow:
            "disclosure.standard"

        case .partialWorkflow:
            "disclosure.partial"

        case .decodeOnly:
            "design.decodeOnly"

        case .unsupported:
            "disclosure.unsupported"
        }
    }
}

extension Constraint {
    fileprivate var labelKey: String {
        switch self {
        case .utf8TextEntriesOnly:
            "constraint.utf8TextEntries"
        }
    }
}

@MemberwiseInit
package struct SupportedFormatsRows: View {
    let capabilities: Capabilities?

    package var body: some View {
        if let capabilities {
            ForEach(capabilities.formats, id: \.format) { capability in
                FormatCapabilityRow(model: CapabilityRowModel(capability))
                    .accessibilityIdentifier("settings.archives.formats.\(capability.format.rawValue)")
            }
        } else {
            LoadingView(#localized("design.loadingSupportedFormats"))
        }
    }
}

private struct CapabilityRowModel {
    let formatIdentifier: String
    let formatName: String
    let disclosure: String
    let workflows: [String]
    let constraint: String?
    let notes: [String]

    init(_ capability: FormatCapability) {
        formatIdentifier = capability.format.rawValue
        formatName = formatIdentifier.uppercased()
        disclosure = #localized(capability.disclosure.labelKey)
        workflows = capability.workflows
            .sorted(using: KeyPathComparator(\.rawValue))
            .map { #localized($0.labelKey) }
        constraint = capability.createConstraint.map { #localized($0.labelKey) }
        notes = capability.notes
    }
}

@MemberwiseInit(access: "fileprivate")
private struct FormatCapabilityRow: View {
    let model: CapabilityRowModel

    var body: some View {
        VStack(alignment: .leading, spacing: Dimensions.Layout.compact) {
            HStack {
                Text(verbatim: model.formatName)
                    .font(.body)
                Spacer()
                Text(verbatim: model.disclosure)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            if !model.workflows.isEmpty {
                FlowLayout(badges: model.workflows)
            }

            if let constraint = model.constraint {
                Label(constraint, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !model.notes.isEmpty {
                Text(#localized("capabilities.notes"))
                    .font(.caption.weight(.semibold))

                ForEach(Array(model.notes.enumerated()), id: \.offset) { index, note in
                    Text(verbatim: "* \(note)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("capabilities.note.\(model.formatIdentifier).\(index)")
                }
            }
        }
    }
}

private struct FlowLayout: View {
    let badges: [String]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Dimensions.Layout.small) { badgeViews }
            VStack(alignment: .leading, spacing: Dimensions.Layout.compact) { badgeViews }
        }
    }

    private var badgeViews: some View {
        ForEach(Array(badges.enumerated()), id: \.offset) { _, badge in
            Text(verbatim: badge)
                .font(.caption)
                .padding(.horizontal, Dimensions.Layout.base)
                .padding(.vertical, Dimensions.Layout.hairline)
                .background(.secondary.opacity(0.15), in: Capsule())
        }
    }
}
