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
                    SettingsToggleRow(DiagnosticsSections.reportingCrashReports, isOn: collectionBinding(\.collectCrashReports), forcedKey: DiagnosticsPreferences.Key.collectCrashReportsName, domain: .shared)

                    SettingsToggleRow(DiagnosticsSections.reportingIncludeLogs, isOn: $model.settings.diagnostics.includeLogsInExport, forcedKey: DiagnosticsPreferences.Key.includeLogsInExportName, domain: .shared)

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
                    Picker(#localized(DiagnosticsSections.loggingMinimumLevel.key), selection: $model.settings.log.minimumLevel) {
                        Text(#localized("settings.trace")).tag(Level.trace)
                        Text(#localized("settings.debug")).tag(Level.debug)
                        Text(#localized("common.info")).tag(Level.info)
                        Text(#localized("settings.notice")).tag(Level.notice)
                        Text(#localized("settings.warning")).tag(Level.warning)
                        Text(#localized("settings.error")).tag(Level.error)
                        Text(#localized("settings.fault")).tag(Level.fault)
                    }
                    .disabledIfForced(LogPreferences.Key.minimumLevelName)
                    .settingsRow(DiagnosticsSections.loggingMinimumLevel)

                    if model.settings.showsAllSettings {
                        StepperValueRow(#localized(DiagnosticsSections.loggingExportWindow.key), value: $model.settings.diagnostics.logExportWindowHours, in: DiagnosticsPreferences.logExportWindowHoursRange, step: StepperStep.duration(in: DiagnosticsPreferences.logExportWindowHoursRange)) { hours in
                            Text(verbatim: Formatting.quantity(hours, #localized("settings.unit.hours")))
                        }
                        .disabledIfForced(DiagnosticsPreferences.Key.logExportWindowHoursName)
                        .settingsRow(DiagnosticsSections.loggingExportWindow)

                        SettingsByteCountRow(#localized(DiagnosticsSections.loggingMaximumSize.key), bytes: $model.settings.diagnostics.logExportMaxSizeBytes, isForced: model.settings.isForced(DiagnosticsPreferences.Key.logExportMaxSizeBytesName))
                            .settingsRow(DiagnosticsSections.loggingMaximumSize)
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
                        LabeledContent(#localized(DiagnosticsSections.debugHandshake.key), value: abiHandshakeText)
                            .settingsRow(DiagnosticsSections.debugHandshake)

                        LabeledContent(#localized(DiagnosticsSections.debugCatalogProfiles.key), value: catalogProfilesText)
                            .settingsRow(DiagnosticsSections.debugCatalogProfiles)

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
    static let reportingCrashReports = SettingsRow(
        "settings.diagnostics.collectCrashReports",
        id: "settings.diagnostics.reporting.crashReports",
    )
    static let reportingIncludeLogs = SettingsRow(
        "settings.diagnostics.includeLogs",
        id: "settings.diagnostics.reporting.includeLogs",
    )

    static let reporting = SettingsSection(
        pane: .diagnostics,
        key: "settings.diagnostics.title",
        rows: [reportingCrashReports, reportingIncludeLogs],
        terms: ["settings.sendSupport", "settings.exportDiagnosticBundle"],
        keywords: ["report", "crash", "metrickit", "export", "bundle"],
        keyNames: [
            DiagnosticsPreferences.Key.collectCrashReportsName,
            DiagnosticsPreferences.Key.includeLogsInExportName,
        ],
        domain: .shared,
    )

    static let loggingMinimumLevel = SettingsRow(
        "settings.minimumLogLevel",
        id: "settings.diagnostics.logging.minimumLevel",
    )
    static let loggingExportWindow = SettingsRow(
        "settings.logExportWindow",
        id: "settings.diagnostics.logging.range",
        scope: .standard,
    )
    static let loggingMaximumSize = SettingsRow(
        "settings.maximumLogExportSize",
        id: "settings.diagnostics.logging.sizeLimit",
        scope: .standard,
    )

    static let logging = SettingsSection(
        pane: .diagnostics,
        key: "settings.logging",
        rows: [loggingMinimumLevel, loggingExportWindow, loggingMaximumSize],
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
        terms: [
            "settings.accessPermissions.empty",
            "settings.accessPermissions.filesSummary",
            "settings.accessPermissions.footer",
        ],
        keywords: ["access", "permission", "bookmark", "folder", "grant", "sandbox"],
        scope: .standard,
        domain: .shared,
    )

    static let debugHandshake = SettingsRow(
        "settings.debug.abiHandshake",
        id: "settings.diagnostics.debug.abiHandshake",
        scope: .standard,
    )
    static let debugCatalogProfiles = SettingsRow(
        "settings.debug.catalogProfiles",
        id: "settings.diagnostics.debug.catalogProfiles",
        scope: .standard,
    )

    static let debug = SettingsSection(
        pane: .diagnostics,
        key: "settings.debug",
        rows: [debugHandshake, debugCatalogProfiles],
        terms: ["capabilities.verbs", "capabilities.mask", "capabilities.sizing", "capabilities.commit"],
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

#if canImport(AppKit)
    import AppKit
#elseif canImport(UIKit)
    import UIKit
    #if canImport(MessageUI)
        import MessageUI
    #endif
#endif

enum SupportReportPresentation {
    @MainActor
    static func send(_ report: SupportReport, onHandoff: () -> Void) {
        #if canImport(AppKit)
            sendAppKit(report, onHandoff: onHandoff)
        #elseif canImport(UIKit)
            sendUIKit(report, onHandoff: onHandoff)
        #endif
    }

    #if canImport(AppKit)
        @MainActor
        private static func sendAppKit(_ report: SupportReport, onHandoff: () -> Void) {
            let items = [report.url]

            if let service = NSSharingService(named: .composeEmail), service.canPerform(withItems: items) {
                service.recipients = report.recipients
                service.subject = report.subject
                service.perform(withItems: items)

                onHandoff()
                return
            }
            guard let view = NSApp.keyWindow?.contentView ?? NSApp.mainWindow?.contentView else {
                NSWorkspace.shared.activateFileViewerSelecting([report.url])
                onHandoff()
                return
            }

            NSSharingServicePicker(items: items).show(
                relativeTo: view.bounds,
                of: view,
                preferredEdge: .minY,
            )
            onHandoff()
        }
    #elseif canImport(UIKit)
        @MainActor
        private static func sendUIKit(_ report: SupportReport, onHandoff: () -> Void) {
            guard let root = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .flatMap(\.windows)
                .first(where: \.isKeyWindow)?
                .rootViewController
            else {
                onHandoff()
                return
            }

            #if canImport(MessageUI)
                if MFMailComposeViewController.canSendMail() {
                    let composer = MFMailComposeViewController()
                    composer.setToRecipients(report.recipients)
                    composer.setSubject(report.subject)
                    composer.setMessageBody(report.body, isHTML: false)
                    if let data = try? Data(contentsOf: report.url) {
                        composer.addAttachmentData(data, mimeType: "text/html", fileName: report.url.lastPathComponent)
                    }
                    composer.mailComposeDelegate = MailComposeDelegate.shared
                    root.present(composer, animated: true)
                    onHandoff()
                    return
                }
            #endif

            root.present(UIActivityViewController(activityItems: [report.url], applicationActivities: nil), animated: true)
            onHandoff()
        }
    #endif
}

@MemberwiseEquatable
struct DiagnosticPasswordSheet: View, Equatable {
    @Binding var password: String
    @EqualityExcluded let onExport: (String) -> Void
    @EqualityExcluded let onCancel: () -> Void
    @State private var sheetHeight: CGFloat = 220

    private var trimmedPassword: String {
        password.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canExport: Bool {
        trimmedPassword.isEmpty || trimmedPassword.count >= DiagnosticBundle.minimumPasswordLength
    }

    var body: some View {
        VStack(spacing: 0) {
            Text(#localized("settings.diagnosticBundlePassword"))
                .font(.headline)
                .padding()

            Text(#localized("settings.leavePasswordBlankCreateUnencryptedBundle"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.horizontal)

            Form {
                SecureField(#localized("common.password"), text: $password)
                    .accessibilityIdentifier("settings.diagnostics.export.password")

                if !trimmedPassword.isEmpty, !canExport {
                    Text(#localized("settings.diagnosticPasswordMinimum", DiagnosticBundle.minimumPasswordLength))
                        .font(.caption)
                        .foregroundStyle(Palette.destructive)
                }
            }
            .groupedForm()
            .padding()

            HStack(spacing: Dimensions.Layout.spacious) {
                Spacer()

                Button(#localized("common.cancel"), role: .cancel) {
                    onCancel()
                }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("settings.diagnostics.export.cancel")

                Button(#localized("settings.export")) {
                    onExport(trimmedPassword)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canExport)
                .accessibilityIdentifier("settings.diagnostics.export.confirm")
            }
            .padding()
        }
        .adaptiveSheetWidth(minWidth: Dimensions.EditorSheet.minWidth)
        .adaptiveSheetHeight($sheetHeight, minHeight: Dimensions.EditorSheet.minHeight)
    }
}

#if canImport(UIKit) && canImport(MessageUI)
    @MainActor
    private final class MailComposeDelegate: NSObject, MFMailComposeViewControllerDelegate {
        static let shared = MailComposeDelegate()

        func mailComposeController(
            _ controller: MFMailComposeViewController,
            didFinishWith _: MFMailComposeResult,
            error _: any Error?,
        ) {
            controller.dismiss(animated: true)
        }
    }
#endif
