public import Backend
public import SwiftUI
import Design
import Foundation
import Macros
import Shared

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
    // periphery:ignore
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
