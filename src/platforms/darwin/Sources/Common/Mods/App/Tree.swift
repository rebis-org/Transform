public import ModsABI
public import ModsSDK
public import SwiftUI
import Design
import Macros
import Shared
import Substrate

public enum ModsViewIR {
    public static let maxDepth = 8

    public typealias Kind = ModsSDK.Node.Kind

    @MemberwiseInit(access: "internal")
    public struct Node: Sendable, Equatable {
        public var kind: Kind
        public var text: String?
        public var symbol: String?
        public var action: String?
        public var isOn: Bool = false
        public var children: [Self] = []
    }

    public static func decode(_ tree: borrowing ModsJSON, nodeBudget: Int, labelBytes: Int) -> Node? {
        var decoder = TreeDecoder(remaining: nodeBudget, labelBytes: labelBytes)
        return decoder.node(tree, depth: 0)
    }

    private struct TreeDecoder {
        var remaining: Int
        let labelBytes: Int

        mutating func node(_ tree: borrowing ModsJSON, depth: Int) -> Node? {
            guard depth <= maxDepth,
                  remaining > 0,
                  let kindName = tree.text("kind"),
                  let kind = Kind(rawValue: kindName) else {
                return nil
            }

            remaining -= 1
            let text = ModsText.truncated(tree.text("text"), limit: labelBytes)
            let symbol = ModsText.truncated(tree.text("symbol"), limit: labelBytes)
            let action = ModsText.truncated(tree.text("action"), limit: labelBytes)
            let isOn = tree["isOn"]?.boolValue ?? false
            let childTrees = tree.list("children") ?? []

            switch kind {
            case .row, .section:
                var children: [Node] = []
                children.reserveCapacity(childTrees.count)
                for child in childTrees {
                    guard let node = node(child, depth: depth + 1) else { return nil }

                    children.append(node)
                }
                return Node(kind: kind, text: text, symbol: symbol, action: action, isOn: isOn, children: children)

            case .button, .icon, .spacer, .text, .toggle:
                guard childTrees.isEmpty else { return nil }

                return Node(kind: kind, text: text, symbol: symbol, action: action, isOn: isOn, children: [])
            }
        }
    }
}

@MemberwiseInit
public struct ModsNodeView: View {
    public let node: ModsViewIR.Node
    public let onAction: (String, Bool) -> Void

    private var children: some View {
        ForEach(Array(node.children.enumerated()), id: \.offset) { _, child in
            Self(node: child, onAction: onAction)
        }
    }

    public var body: some View {
        switch node.kind {
        case .text:
            Text(verbatim: node.text ?? "")

        case .icon:
            Image(systemName: node.symbol ?? "questionmark.diamond")
                .foregroundStyle(.secondary)
                .accessibilityLabel(Text(verbatim: node.text ?? ""))

        case .spacer:
            Spacer().frame(height: Dimensions.Layout.base)

        case .row:
            HStack(spacing: Dimensions.Layout.base) {
                children
            }

        case .section:
            VStack(alignment: .leading, spacing: Dimensions.Layout.base) {
                if let title = node.text {
                    Text(verbatim: title)
                        .font(.headline)
                }
                children
            }

        case .button:
            Button(node.text ?? "") {
                if let action = node.action {
                    onAction(action, false)
                }
            }
            .buttonStyle(.bordered)

        case .toggle:
            Toggle(node.text ?? "", isOn: Binding(
                get: { node.isOn },
                set: { newValue in
                    if let action = node.action {
                        onAction(action, newValue)
                    }
                },
            ))
            .toggleStyle(.switch)
        }
    }
}

@MemberwiseInit
public struct ModsBrowserPane: View {
    private let registry: ModsRegistry
    @State private var panes: [ModsPane] = []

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
