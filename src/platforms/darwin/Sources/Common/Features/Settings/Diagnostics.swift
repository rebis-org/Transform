public import Backend
public import SwiftUI
import Design
import Foundation
import Macros
import Shared
import Substrate

@MemberwiseInit(access: "package")
package struct DiagnosticsSettingsPane: View {
    @Bindable private var model: SettingsModel
    @State private var isPresentingDiagnosticPassword: Bool = false
    @State private var diagnosticPassword: String = ""
    @State private var pendingGrantRemoval: Grant?

    package var body: some View {
        SettingsPaneView {
            Form {
                Section {
                    SettingsToggleRow(titleKey: "settings.diagnostics.collectCrashReports", isOn: collectionBinding(\.collectCrashReports), forcedKey: DiagnosticsPreferences.Key.collectCrashReportsName, domain: .shared, identifier: "settings.diagnostics.reporting.crashReports")

                    SettingsToggleRow(titleKey: "settings.diagnostics.includeLogs", isOn: $model.settings.diagnostics.includeLogsInExport, forcedKey: DiagnosticsPreferences.Key.includeLogsInExportName, domain: .shared, identifier: "settings.diagnostics.reporting.includeLogs")

                    ActionRow(note: #localized("settings.crashReportingOptionalStaysDeviceUntil")) {
                        HStack(spacing: Dimensions.Layout.base) {
                            Button(#localized("settings.sendSupport")) {
                                model.sendSupportReport()
                            }
                            .accessibilityIdentifier("settings.diagnostics.support.send")

                            Button(#localized("settings.exportDiagnosticBundle")) {
                                diagnosticPassword = ""
                                isPresentingDiagnosticPassword = true
                            }
                            .accessibilityIdentifier("settings.diagnostics.support.exportBundle")
                        }
                    }
                } header: {
                    SettingsSectionHeader(DiagnosticsSections.reporting)
                }

                Section {
                    Picker(#localized("settings.minimumLogLevel"), selection: $model.settings.log.minimumLevel) {
                        Text(#localized("settings.trace")).tag(Level.trace)
                        Text(#localized("settings.debug")).tag(Level.debug)
                        Text(#localized("common.info")).tag(Level.info)
                        Text(#localized("settings.notice")).tag(Level.notice)
                        Text(#localized("settings.warning")).tag(Level.warning)
                        Text(#localized("settings.error")).tag(Level.error)
                        Text(#localized("settings.fault")).tag(Level.fault)
                    }
                    .disabledIfForced(LogPreferences.Key.minimumLevelName)
                    .accessibilityIdentifier("settings.diagnostics.logging.minimumLevel")

                    if model.settings.showsAllSettings {
                        StepperValueRow(#localized("settings.logExportWindow"), value: $model.settings.diagnostics.logExportWindowHours, in: DiagnosticsPreferences.logExportWindowHoursRange, step: StepperStep.duration(in: DiagnosticsPreferences.logExportWindowHoursRange)) { hours in
                            Text(verbatim: Formatting.quantity(hours, #localized("settings.unit.hours")))
                        }
                        .disabledIfForced(DiagnosticsPreferences.Key.logExportWindowHoursName)
                        .accessibilityIdentifier("settings.diagnostics.logging.range")

                        SettingsByteCountRow(#localized("settings.maximumLogExportSize"), bytes: $model.settings.diagnostics.logExportMaxSizeBytes, isForced: model.settings.isForced(DiagnosticsPreferences.Key.logExportMaxSizeBytesName))
                            .accessibilityIdentifier("settings.diagnostics.logging.sizeLimit")
                    }
                } header: {
                    SettingsSectionHeader(DiagnosticsSections.logging)
                }

                if model.settings.showsAllSettings {
                    Section {
                        if model.directoryGrants.isEmpty {
                            Text(#localized("settings.accessPermissions.empty"))
                                .foregroundStyle(.secondary)
                                .accessibilityIdentifier("settings.diagnostics.accessPermissions.empty")
                        } else {
                            ForEach(model.directoryGrants) { grant in
                                grantRow(grant)
                            }
                        }

                        if model.fileGrantCount > 0 {
                            Text(#localized("settings.accessPermissions.filesSummary", model.fileGrantCount))
                                .foregroundStyle(.secondary)
                                .accessibilityIdentifier("settings.diagnostics.accessPermissions.filesSummary")
                        }
                    } header: {
                        SettingsSectionHeader(DiagnosticsSections.accessPermissions)
                    } footer: {
                        Text(#localized("settings.accessPermissions.footer"))
                    }
                    .task { model.refreshBookmarkGrants() }
                }

                if model.settings.showsAllSettings {
                    Section {
                        LabeledContent(#localized("settings.debug.abiHandshake"), value: abiHandshakeText)
                            .accessibilityIdentifier("settings.diagnostics.debug.abiHandshake")

                        LabeledContent(#localized("settings.debug.catalogProfiles"), value: catalogProfilesText)
                            .accessibilityIdentifier("settings.diagnostics.debug.catalogProfiles")

                        if let profiles = model.capabilities?.catalogProfiles, !profiles.isEmpty {
                            Grid(
                                alignment: .leading,
                                horizontalSpacing: Dimensions.Layout.spacious,
                                verticalSpacing: Dimensions.Layout.compact,
                            ) {
                                GridRow {
                                    Text(verbatim: "")
                                    Text(#localized("capabilities.verbs"))
                                    Text(#localized("capabilities.mask"))
                                    Text(#localized("capabilities.sizing"))
                                    Text(#localized("capabilities.commit"))
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)

                                ForEach(profiles, id: \.name) { profile in
                                    GridRow {
                                        Text(verbatim: profile.name)
                                        Text(verbatim: hex(profile.commandMask))
                                            .font(.system(.body, design: .monospaced))
                                        Text(verbatim: hex(profile.capabilityMask))
                                            .font(.system(.body, design: .monospaced))
                                        Text(verbatim: profile.sizing)
                                        Text(verbatim: profile.commit)
                                    }
                                }
                            }
                        }
                    } header: {
                        SettingsSectionHeader(DiagnosticsSections.debug)
                    }
                }
            }
            .groupedForm()
            .alert(
                #localized("settings.accessPermissions.remove.title"),
                isPresented: Binding(
                    get: { pendingGrantRemoval != nil },
                    set: { if !$0 { pendingGrantRemoval = nil } },
                ),
                presenting: pendingGrantRemoval,
            ) { grant in
                Button(#localized("settings.accessPermissions.remove"), role: .destructive) {
                    model.removeBookmarkGrant(grant)
                    pendingGrantRemoval = nil
                }
                .accessibilityIdentifier("settings.diagnostics.accessPermissions.remove.confirm")

                Button(#localized("common.cancel"), role: .cancel) {
                    pendingGrantRemoval = nil
                }
            } message: { grant in
                Text(#localized("settings.accessPermissions.remove.message", grant.url.lastPathComponent))
            }
        }
        .sheet(isPresented: $isPresentingDiagnosticPassword) {
            DiagnosticPasswordSheet(password: $diagnosticPassword) { password in
                isPresentingDiagnosticPassword = false
                model.exportDiagnosticBundle(password: password)
            } onCancel: {
                isPresentingDiagnosticPassword = false
            }
            .equatable()
        }
        .onChange(of: model.supportReport) { _, report in
            if let report {
                SupportReportPresentation.send(report) {
                    model.dismissSupportReport()
                }
            }
        }
    }

    private func collectionBinding(
        _ keyPath: ReferenceWritableKeyPath<DiagnosticsPreferences.Projection, Bool>,
    ) -> Binding<Bool> {
        Binding(
            get: { model.settings.diagnostics[keyPath: keyPath] },
            set: { enabled in model.updateDiagnostics { $0[keyPath: keyPath] = enabled } },
        )
    }

    private func grantRow(_ grant: Grant) -> some View {
        ValueRow {
            Text(verbatim: grant.url.lastPathComponent)
        } caption: {
            Text(verbatim: grant.url.fileSystemPath)
                .lineLimit(1)
                .truncationMode(.middle)
        } trailing: {
            Button {
                pendingGrantRemoval = grant
            } label: {
                Image(systemName: "minus.circle.fill")
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                #localized("settings.accessPermissions.removeNamed", grant.url.lastPathComponent),
            )
            .accessibilityIdentifier("settings.diagnostics.accessPermissions.folder.\(grant.token).remove")
        }
        .accessibilityIdentifier("settings.diagnostics.accessPermissions.folder.\(grant.token)")
    }

    private var abiHandshakeText: String {
        switch model.abiHandshake {
        case .ok:
            #localized("settings.debug.passed")

        case .sessionBoundaryMissing, .structureHandshakeFailed:
            #localized("settings.debug.failed")

        case nil:
            #localized("settings.debug.notRun")
        }
    }

    private var catalogProfilesText: String {
        guard let count = model.capabilities?.catalogProfiles.count, count > 0 else {
            return #localized("settings.debug.unavailable")
        }

        return String(count)
    }

    private func hex(_ value: UInt32) -> String {
        "0x" + String(value, radix: 16)
    }
}

enum DiagnosticsSections {
    static let reporting = SettingsSection(
        pane: .diagnostics,
        key: "settings.diagnostics.title",
        optionKeys: [
            "settings.diagnostics.collectCrashReports",
            "settings.diagnostics.includeLogs",
            "settings.sendSupport",
            "settings.exportDiagnosticBundle",
        ],
        keywords: ["report", "crash", "metrickit", "export", "bundle"],
        keyNames: [
            DiagnosticsPreferences.Key.collectCrashReportsName,
            DiagnosticsPreferences.Key.includeLogsInExportName,
        ],
        domain: .shared,
    )

    static let logging = SettingsSection(
        pane: .diagnostics,
        key: "settings.logging",

        optionKeys: ["settings.minimumLogLevel"],
        standardOptionKeys: [
            "settings.logExportWindow",
            "settings.maximumLogExportSize",
        ],
        keywords: ["level", "export", "window", "size"],
        keyNames: [
            LogPreferences.Key.minimumLevelName,
            DiagnosticsPreferences.Key.logExportWindowHoursName,
            DiagnosticsPreferences.Key.logExportMaxSizeBytesName,
        ],
        domain: .shared,
    )

    static let accessPermissions = SettingsSection(
        pane: .diagnostics,
        key: "settings.accessPermissions",
        optionKeys: [
            "settings.accessPermissions.empty",
            "settings.accessPermissions.filesSummary",
            "settings.accessPermissions.footer",
        ],
        keywords: ["access", "permission", "bookmark", "folder", "grant", "sandbox"],
        scope: .standard,
        domain: .shared,
    )

    static let debug = SettingsSection(
        pane: .diagnostics,
        key: "settings.debug",
        optionKeys: [
            "settings.debug.abiHandshake",
            "settings.debug.catalogProfiles",
            "capabilities.verbs",
            "capabilities.mask",
            "capabilities.sizing",
            "capabilities.commit",
        ],
        keywords: ["abi", "handshake", "catalog", "profiles", "engine"],
        scope: .standard,
        domain: .shared,
    )

    static let all: [SettingsSection] = [
        reporting,
        logging,
        accessPermissions,
        debug,
    ]
}
