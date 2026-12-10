#if canImport(AppKit)
    package import SwiftUI
    import AppKit
    import Backend
    import Design
    import Foundation
    import ImageIO
    import Macros
    import Shared
    import UniformTypeIdentifiers

    package struct AppIconSettingsSection: View {
        @State private var controller = AppIconController.shared
        @State private var isChoosingImage = false
        @State private var pendingRemoval: UUID?
        @State private var confirmsRemoveAll = false
        @State private var isShowingIconError = false
        @State private var iconError: AppIconError?
        @State private var pickedImageURL: URL?

        package var body: some View {
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Dimensions.Layout.panel) {
                        AppIconCell(
                            choice: .standard,
                            isSelected: controller.current == .standard,
                            customImage: nil,
                        ) {
                            controller.select(.standard)
                        }

                        ForEach(controller.customIconIDs, id: \.self) { id in
                            AppIconCell(
                                choice: .custom,
                                isSelected: controller.selectedCustomIconID == id,
                                customImage: controller.image(for: id),
                            ) {
                                controller.selectCustom(id: id)
                            }
                            .overlay(alignment: .topTrailing) {
                                Button {
                                    pendingRemoval = id
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 16, weight: .semibold))
                                        .accessibilityHidden(true)
                                        .foregroundStyle(.secondary)
                                        .padding(Dimensions.Layout.compact)
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("settings.general.appIcon.remove.\(id.uuidString)")
                            }
                        }
                    }
                    .padding(.vertical, Dimensions.Layout.small)
                }

                if controller.selectedCustomIconID != nil, controller.showsLowResolutionWarning {
                    HStack(spacing: Dimensions.Layout.base) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Palette.warning)
                            .accessibilityHidden(true)
                        Text(#localized("settings.appIcon.warning.lowResolution"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("settings.general.appIcon.warning")
                }

                ActionRow {
                    Button(#localized("settings.appIcon.chooseImage")) {
                        isChoosingImage = true
                    }
                    .accessibilityIdentifier("settings.general.appIcon.chooseImage")
                } trailing: {
                    Button(#localized("settings.appIcon.removeAllCustom"), role: .destructive) {
                        confirmsRemoveAll = true
                    }
                    .fixedSize()
                    .disabled(controller.customIconIDs.isEmpty)
                    .accessibilityIdentifier("settings.general.appIcon.removeAllCustom")
                }

                if controller.current == .custom {
                    Text(#localized("settings.appIcon.macNote"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .transition(.opacity)
                }
            } header: {
                SettingsSectionHeader(GeneralSections.appIcon)
            }
            .onSharedDefaultsDrift {
                controller = AppIconController()
            }
            .fileImporter(
                isPresented: $isChoosingImage,

                allowedContentTypes: [.png, .jpeg, .tiff, .heic, .webP, .bmp],
            ) { result in
                guard case let .success(url) = result else { return }

                pickedImageURL = url
            }
            .task(id: pickedImageURL) {
                guard let url = pickedImageURL else { return }

                let contents = await ChosenFileReader.shared.data(at: url)
                guard pickedImageURL == url else { return }
                guard let contents, let image = iconSourceImage(from: contents) else {
                    iconError = .decodeFailed
                    isShowingIconError = true
                    return
                }

                do {
                    _ = try controller.addCustom(image, sourceURL: url)
                } catch let error as AppIconError {
                    iconError = error
                    isShowingIconError = true
                } catch {
                    iconError = .decodeFailed
                    isShowingIconError = true
                }
            }
            .alert(
                #localized("settings.appIcon.error.title"),
                isPresented: $isShowingIconError,
                presenting: iconError,
            ) { _ in
                Button(#localized("common.ok"), role: .cancel) {}
            } message: { error in
                Text(iconErrorMessage(for: error))
            }
            .confirmationDialog(
                "settings.appIcon.removeCustom",
                isPresented: Binding(
                    get: { pendingRemoval != nil },
                    set: { if !$0 { pendingRemoval = nil } },
                ),
            ) {
                Button(#localized("settings.appIcon.removeCustom"), role: .destructive) {
                    if let id = pendingRemoval {
                        controller.removeCustom(id: id)
                    }
                    pendingRemoval = nil
                }
                Button(#localized("common.cancel"), role: .cancel) {
                    pendingRemoval = nil
                }
            }
            .confirmationDialog(
                "settings.appIcon.removeAllCustom",
                isPresented: $confirmsRemoveAll,
            ) {
                Button(#localized("settings.appIcon.removeAllCustom"), role: .destructive) {
                    controller.removeAllCustoms()
                    confirmsRemoveAll = false
                }
                Button(#localized("common.cancel"), role: .cancel) {
                    confirmsRemoveAll = false
                }
            }
        }

        private func iconErrorMessage(for error: AppIconError) -> String {
            switch error {
            case .invalidFormat:
                #localized("settings.appIcon.error.invalidFormat")

            case .notSquare:
                #localized("settings.appIcon.error.notSquare")

            case let .tooSmall(minimum):
                #localized("settings.appIcon.error.tooSmall", minimum)

            case .decodeFailed:
                #localized("settings.appIcon.error.decodeFailed")
            }
        }
    }

    extension GeneralSections {
        static let appIcon = SettingsSection(
            pane: .general,
            key: "settings.appIcon.title",
            optionKeys: [
                "settings.appIcon.standard",
                "settings.appIcon.custom",
                "settings.appIcon.chooseImage",
                "settings.appIcon.removeAllCustom",
            ],
            keywords: ["app", "icon", "dock", "image", "custom"],
            keyNames: [AppSettingsModel.Key.appIconChoice.name],
        )
    }

    private struct AppIconCell: View {
        let choice: AppIconChoice
        let isSelected: Bool
        let customImage: PlatformIcon?
        let onSelect: () -> Void

        var body: some View {
            Button(action: onSelect) {
                VStack(spacing: Dimensions.Layout.small) {
                    icon
                        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .strokeBorder(
                                    isSelected ? Color.accentColor : Color.secondary.opacity(0.25),
                                    lineWidth: isSelected ? 2.5 : 1,
                                )
                        }
                        .overlay {
                            if choice == .custom, customImage != nil {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(Color.secondary.opacity(0.35), lineWidth: 1)
                                    .padding(Dimensions.Layout.small)
                            }
                        }
                        .shadow(color: .black.opacity(0.12), radius: 5, y: 2)
                    Text(#localized(titleKey))
                        .font(.caption)
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                }
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityIdentifier("settings.general.appIcon.\(choice.id)")
        }

        private var icon: some View {
            let artwork: PlatformIcon? = switch choice {
            case .standard:
                NSApplication.shared.applicationIconImage ?? NSImage(named: NSImage.applicationIconName)

            case .custom:
                customImage
            }
            let fallback = switch choice {
            case .standard:
                "app.fill"

            case .custom:
                "questionmark.app.dashed"
            }

            return Group {
                if let artwork {
                    Image(nsImage: artwork)
                        .resizable()
                        .scaledToFit()
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: fallback)
                        .resizable()
                        .scaledToFit()
                        .accessibilityHidden(true)
                }
            }
            .frame(width: 60, height: 60)
        }

        private var titleKey: String {
            switch choice {
            case .standard:
                "settings.appIcon.standard"

            case .custom:
                "settings.appIcon.custom"
            }
        }
    }

    private func iconSourceImage(from data: Data) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 1_024,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }

        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }
#endif
