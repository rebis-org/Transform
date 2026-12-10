#if canImport(AppKit)
    package import SwiftUI
    import AppKit
    import Design
    import QuickLookThumbnailing
    import QuickLookUI
    import Shared

    package struct EntryPreviewPane: View {
        @Bindable package var model: BrowserModel
        @State private var poster: NSImage?

        package var body: some View {
            VStack(spacing: 0) {
                canvas
                if let entry = model.state.selectedEntry {
                    Divider()
                        .padding(.top, Dimensions.Layout.base)
                    footer(entry)
                }
            }
            .frame(width: model.preferences.previewPaneWidth)
            .accessibilityIdentifier("browser.preview")
        }

        private var canvas: some View {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .animation(.default, value: model.state.preview)
                .task(id: stagedURL) {
                    guard let url = stagedURL else {
                        poster = nil
                        return
                    }

                    let data = await EntryPreviewPoster.data(for: url)
                    guard stagedURL == url else { return }

                    poster = data.flatMap(NSImage.init(data:))
                }
        }

        @ContentBuilder private var content: some View {
            if let url = stagedURL {
                ZStack {
                    if let poster {
                        Image(nsImage: poster)
                            .resizable()
                            .scaledToFit()
                            .padding(Dimensions.Layout.base)
                            .accessibilityHidden(true)
                    }

                    QuickLookPreview(url: url)
                }
                .transition(.opacity)
            } else if case let .unavailable(reason) = model.state.preview {
                ContentUnavailableView(
                    #localized(reason.messageKey),
                    systemImage: reason.symbolName,
                )
                .transition(.opacity)
            } else if case .loading = model.state.preview {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel(#localized("browser.preview.loading"))
                    .transition(.opacity)
            } else {
                ContentUnavailableView(
                    #localized("browser.preview.noSelection"),
                    systemImage: "doc.text.magnifyingglass",
                )
                .transition(.opacity)
            }
        }

        private var stagedURL: URL? {
            switch model.state.preview {
            case let .ready(_, url):
                url

            case .loading:
                model.stagedPreview?.url

            case .hidden,
                 .unavailable:
                nil
            }
        }

        private func footer(_ entry: Entry) -> some View {
            VStack(alignment: .leading, spacing: Dimensions.Layout.hairline) {
                Text(entry.displayTitle)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(Localization.listJoin([entry.localizedKindLabel, entry.formattedSize]))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Dimensions.Layout.spacious)
        }
    }

    private struct QuickLookPreview: NSViewRepresentable {
        let url: URL

        func makeNSView(context _: Context) -> NSView {
            guard let view = QLPreviewView(
                frame: NSRect(x: 0, y: 0, width: 320, height: 480),
                style: .compact,
            ) else {
                return NSView()
            }

            view.autostarts = true
            view.shouldCloseWithWindow = false
            view.previewItem = url as NSURL
            return view
        }

        func updateNSView(_ view: NSView, context _: Context) {
            guard let preview = view as? QLPreviewView,
                  (preview.previewItem as? URL) != url
            else { return }

            preview.previewItem = url as NSURL
        }

        static func dismantleNSView(_ view: NSView, coordinator _: ()) {
            (view as? QLPreviewView)?.close()
        }
    }

    private enum EntryPreviewPoster {
        private static let size = CGSize(width: 512, height: 512)

        static func data(for url: URL) async -> Data? {
            await withCheckedContinuation { continuation in
                let request = QLThumbnailGenerator.Request(
                    fileAt: url,
                    size: size,
                    scale: 2,
                    representationTypes: .thumbnail,
                )

                QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { thumbnail, _ in
                    guard let image = thumbnail?.nsImage else {
                        continuation.resume(returning: nil)
                        return
                    }

                    continuation.resume(returning: image.tiffRepresentation)
                }
            }
        }
    }
#endif
