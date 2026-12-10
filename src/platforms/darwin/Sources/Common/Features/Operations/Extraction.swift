import Backend
import Design
import Shared
import SwiftUI
import UniformTypeIdentifiers

struct ExtractionOptionsEditor: View {
    @Binding var options: ArchiveOperationOptions
    var format: Format?
    var locksStoredParameters = false
    var requiresPassword = false
    var offersSubset = false
    var showsPassword = true
    var inheritedRuleCount: Int

    private var stripComponents: Binding<UInt64> {
        Binding(
            get: { max(options.zipExtraction.stripComponents, options.tarExtraction.stripComponents) },
            set: { count in
                options.zipExtraction.stripComponents = count
                options.tarExtraction.stripComponents = count
            },
        )
    }

    private var skipsUnreadableEntries: Binding<Bool> {
        Binding(
            get: { options.skipsUnreadableEntries ?? false },
            set: { options.skipsUnreadableEntries = $0 },
        )
    }

    var body: some View {
        Section {
            Toggle(
                #localized("settings.archives.allowBackslashes"),
                isOn: $options.zipExtraction.allowBackslashes,
            )
            .disabled(locksStoredParameters)

            StepperField(
                title: #localized("options.stripComponents"),
                value: stripComponents,
                range: 0 ... 64,
                step: 1,
            )
            .disabled(locksStoredParameters)
            .accessibilityIdentifier("operation.extract.stripComponents")

            Toggle(
                #localized("options.excludeEmptyTARDirectories"),
                isOn: $options.tarExtraction.excludeEmptyDirectories,
            )
            .disabled(locksStoredParameters)

            Toggle(
                #localized("options.ignoreTARModes"),
                isOn: $options.tarExtraction.ignoreModes,
            )
            .disabled(locksStoredParameters)

            Toggle(
                #localized("common.inheritQuarantineAttribute"),
                isOn: $options.inheritsQuarantine,
            )

            SafetyLimitPicker(resourceLimit: $options.resourceLimit)
        } header: {
            Text(#localized(parameterHeaderKey))
        }

        if let surface = format?.decodeSurface, !surface.isEmpty {
            Section {
                DecodeParameterRows(
                    options: $options.decompression,
                    surface: surface,
                    identifierPrefix: nil,
                )
            } header: {
                Text(#localized("options.decodeParameters"))
            }
        }

        if showsPassword {
            Section {
                PasswordSecureField(
                    password: $options.zipExtraction.password,
                    warning: requiresPassword ? #localized("error.cryptoPasswordRequired") : nil,
                )
                if offersSubset {
                    Toggle(
                        #localized("options.skipEncryptedEntries"),
                        isOn: skipsUnreadableEntries,
                    )
                    .accessibilityIdentifier("operation.extract.skipEncryptedEntries")
                }
            } header: {
                Text(#localized("options.passwordParameters"))
            }
        }

        ExclusionOptionsEditor(options: $options, inheritedRuleCount: inheritedRuleCount)
    }

    private var parameterHeaderKey: String {
        let hasDecode = format?.decodeSurface.isEmpty == false
        return hasDecode || showsPassword ? "options.generalParameters" : "sheet.parameters"
    }
}

struct ExclusionOptionsEditor: View {
    @Binding var options: ArchiveOperationOptions
    var inheritedRuleCount: Int

    var body: some View {
        ExclusionRuleSheetHost(
            addTitleKey: "options.addExclusionRule",
            editTitleKey: "options.editExclusionRule",
            allowsFileType: false,
            rules: $options.additionalExclusions,
        ) { sheet in
            ExclusionOptionsEditorContent(
                options: $options,
                inheritedRuleCount: inheritedRuleCount,
                sheet: sheet,
            )
        }
    }
}

struct ExclusionOptionsEditorContent: View {
    @Binding var options: ArchiveOperationOptions
    var inheritedRuleCount: Int
    let sheet: ExclusionRuleSheetState

    var body: some View {
        Section {
            LabeledContent(#localized("options.inheritedFromSettings")) {
                Text(#localized("common.rulesCount", inheritedRuleCount))
                    .foregroundStyle(.secondary)
            }

            Section {
                HStack {
                    Text(#localized("options.additionalExclusionsForThisRun"))
                    Spacer()
                    Button(#localized("settings.exclusions.add")) {
                        sheet.draftRule = Exclusions.Rule(name: "", pattern: "")
                        sheet.editingIndex = nil
                        sheet.isAddingRule = true
                    }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("options.additionalExclusions.add")
                }

                ForEach($options.additionalExclusions) { $rule in
                    ExclusionRuleRow(
                        presentation: ExclusionRuleRowPresentation(rule: rule),
                        isEnabled: $rule.isEnabled,
                        handler: .edit {
                            var draft = rule
                            draft.target = .exclusion
                            sheet.draftRule = draft
                            sheet.editingIndex = options.additionalExclusions.firstIndex { $0.id == rule.id }
                            sheet.isAddingRule = true
                        },
                    )
                }
                .onDelete { indexSet in
                    options.additionalExclusions.remove(atOffsets: indexSet)
                }
            }
        } header: {
            Text(#localized("options.exclusions"))
        }
    }
}
