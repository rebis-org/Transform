public import SwiftUI
import Design
import Shared
import Substrate

public struct ModsBrowserPane: View {
    private let registry: ModsRegistry
    @State private var panes: [ModsPane] = []

    public init(registry: ModsRegistry) {
        self.registry = registry
    }

    public var body: some View {
        Group {
            if !panes.isEmpty {
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: Dimensions.Layout.spacious) {
                        ForEach(panes) { pane in
                            ModsPaneRow(registry: registry, pane: pane)
                        }
                    }
                    .padding(Dimensions.Layout.spacious)
                }
                .frame(width: 280)
            }
        }
        .task(id: registry.revision) {
            panes = await registry.panes()
        }
    }
}

struct ModsPaneRow: View {
    private let registry: ModsRegistry
    let pane: ModsPane
    @State private var tree: ModsViewIR.Node?
    @State private var message: String?

    init(registry: ModsRegistry, pane: ModsPane) {
        self.registry = registry
        self.pane = pane
        tree = pane.tree
        message = pane.message
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Dimensions.Layout.base) {
            Text(verbatim: pane.name)
                .font(.headline)
            if let tree {
                ModsNodeView(node: tree) { action, isOn in
                    FireAndForget.run(priority: .userInitiated) {
                        await activate(action, isOn)
                    }
                }
            }
            if let message {
                Text(verbatim: message)
                    .rowNote()
                    .foregroundStyle(Palette.destructive)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: pane) { _, current in
            tree = current.tree
            message = current.message
        }
    }

    private func activate(_ action: String, _ isOn: Bool) async {
        guard let updated = await registry.uiEvent(pane.id, action: action, isOn: isOn) else {
            tree = nil
            message = "The mod did not answer with a valid tree."
            return
        }

        tree = updated
        message = nil
    }
}
