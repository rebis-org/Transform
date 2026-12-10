#if canImport(AppKit)
    package import SwiftUI
    import AppKit
    import Backend
    import Design
    import Macros
    import Shared

    @MemberwiseInit
    package struct ChecksumSheet: View {
        @Bindable package var model: ChecksumModel
        let onDismiss: () -> Void

        package var body: some View {
            SheetFrame(
                title: #localized("checksum.title"),
                subject: model.fileURL?.lastPathComponent,
                primaryTitle: #localized("checksum.compute"),
                isPrimaryEnabled: model.canRun,
                onPrimary: { model.run() },
                onCancel: {
                    model.dismiss()
                    onDismiss()
                },
            ) {
                EmptyView()
            } content: {
                fileSection
                digestSection
                keySection
                referenceSection
            }
            .modifier(Sizing(width: Dimensions.OperationSheet.width))
            .accessibilityIdentifier("checksum.root")
        }

        private var fileSection: some View {
            Section {
                ValueRow {
                    Text(verbatim: model.fileURL?.lastPathComponent ?? #localized("checksum.file"))
                        .lineLimit(1)
                        .truncationMode(.middle)
                } caption: {
                    if let path = model.fileURL?.path {
                        Text(verbatim: path)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                } trailing: {
                    Button(#localized("checksum.chooseFile")) {
                        model.chooseFile()
                    }
                    .accessibilityIdentifier("checksum.file.choose")
                }
                .accessibilityIdentifier("checksum.file")
            }
        }

        private var digestSection: some View {
            Section {
                ForEach(model.algorithms) { algorithm in
                    LabeledContent(algorithm.displayName) {
                        digestValue(algorithm)
                    }
                    .accessibilityIdentifier("checksum.digest.\(algorithm.rawValue)")
                }
            }
        }

        private func digestValue(_ algorithm: StdKitDigestAlgorithm) -> some View {
            HStack(spacing: Dimensions.Layout.base) {
                Text(verbatim: model.results[algorithm] ?? "—")
                    .font(.system(.body, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)

                Button {
                    copy(model.results[algorithm] ?? "")
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .disabled(model.results[algorithm] == nil)
                .accessibilityLabel(#localized("command.copy"))
                .accessibilityIdentifier("checksum.copy.\(algorithm.rawValue)")
            }
        }

        private var keySection: some View {
            Section {
                SecureField(#localized("checksum.hmacKey"), text: $model.key)
                    .accessibilityIdentifier("checksum.hmacKey")

                if model.showsKeyError {
                    Text(#localized("checksum.keyTooLong", StdKitEncryptionOptions.maxPasswordLength))
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("checksum.keyError")
                }
            } footer: {
                Text(#localized("checksum.hmacKeyHint"))
            }
        }

        private var referenceSection: some View {
            Section {
                TextField(#localized("checksum.reference"), text: $model.reference)
                    .accessibilityIdentifier("checksum.reference")

                if model.hasInvalidReference {
                    Text(#localized("checksum.referenceInvalid"))
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("checksum.referenceInvalid")
                }

                if let verdict = model.referenceVerdict {
                    Text(
                        verdict.matches
                            ? #localized("checksum.match", verdict.algorithm.displayName)
                            : #localized("checksum.mismatch", verdict.algorithm.displayName),
                    )
                    .accessibilityIdentifier("checksum.verdict")
                }

                if let failure = model.failure {
                    Text(failure.message)
                        .foregroundStyle(Palette.destructive)
                        .accessibilityIdentifier("checksum.error")
                }
            } footer: {
                Text(#localized("checksum.referenceHint"))
            }
        }

        private func copy(_ value: String) {
            guard !value.isEmpty else { return }

            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(value, forType: .string)
        }
    }
#endif
