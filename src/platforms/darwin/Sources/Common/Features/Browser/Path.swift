import Backend
import Design
import Foundation
import Macros
import Shared
import SwiftUI

private func archiveRootTitle(_ archiveName: String?) -> String {
    archiveName ?? #localized("sheet.archive")
}

private func archivePathValue(archiveName: String?, pathComponents: [String]) -> String {
    ([archiveRootTitle(archiveName)] + pathComponents).joined(separator: " / ")
}

#if canImport(AppKit)
    import AppKit

    struct BrowserPathControl: NSViewRepresentable {
        let pathComponents: [String]
        let archiveName: String?
        let onNavigate: ([String]) -> Void

        func makeNSView(context: Context) -> NSPathControl {
            let control = NSPathControl()
            control.pathStyle = .standard
            control.backgroundColor = .clear
            control.isEditable = false
            control.target = context.coordinator
            control.action = #selector(Coordinator.pathControlClicked(_:))
            updatePath(control)
            return control
        }

        func updateNSView(_ control: NSPathControl, context _: Context) {
            updatePath(control)
        }

        func makeCoordinator() -> Coordinator {
            Coordinator(onNavigate: onNavigate)
        }

        private func updatePath(_ control: NSPathControl) {
            var items: [NSPathControlItem] = []

            let root = NSPathControlItem()
            root.title = archiveRootTitle(archiveName)
            items.append(root)

            for component in pathComponents {
                let item = NSPathControlItem()
                item.title = component
                items.append(item)
            }

            control.pathItems = items
            control.setAccessibilityLabel(#localized("browser.path"))
            control.setAccessibilityValue(
                archivePathValue(archiveName: archiveName, pathComponents: pathComponents),
            )
        }

        @MainActor
        @MemberwiseInit
        final class Coordinator: NSObject {
            let onNavigate: ([String]) -> Void

            @objc
            func pathControlClicked(_ sender: NSPathControl) {
                guard let clickedItem = sender.clickedPathItem,
                      let index = sender.pathItems.firstIndex(where: { $0 === clickedItem })
                else { return }

                if index == 0 {
                    onNavigate([])
                } else {
                    onNavigate(Array(sender.pathItems.prefix(index + 1)).dropFirst().map(\.title))
                }
            }
        }
    }
#else
    struct BrowserPathControl: View {
        let pathComponents: [String]
        let archiveName: String?
        let onNavigate: ([String]) -> Void

        var body: some View {
            ScrollView(.horizontal) {
                HStack(spacing: Dimensions.Layout.compact) {
                    pathButton(title: archiveRootTitle(archiveName), components: [])
                    ForEach(Array(pathComponents.enumerated()), id: \.offset) { index, component in
                        Image(systemName: "chevron.compact.right")
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        pathButton(
                            title: component,
                            components: Array(pathComponents.prefix(index + 1)),
                        )
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(#localized("browser.path"))
            .accessibilityValue(
                archivePathValue(archiveName: archiveName, pathComponents: pathComponents),
            )
        }

        private func pathButton(title: String, components: [String]) -> some View {
            Button(title) { onNavigate(components) }
                .buttonStyle(.plain)
                .lineLimit(1)
        }
    }
#endif
