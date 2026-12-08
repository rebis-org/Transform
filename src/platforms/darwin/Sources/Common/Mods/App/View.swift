public import SwiftUI
import Design
import Macros
import ModsSDK
import Shared

@MemberwiseInit
public struct ModsNodeView: View {
    public let node: ModsViewIR.Node
    public let onAction: (String, Bool) -> Void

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
                ForEach(Array(node.children.enumerated()), id: \.offset) { _, child in
                    Self(node: child, onAction: onAction)
                }
            }

        case .section:
            VStack(alignment: .leading, spacing: Dimensions.Layout.base) {
                if let title = node.text {
                    Text(verbatim: title)
                        .font(.headline)
                }
                ForEach(Array(node.children.enumerated()), id: \.offset) { _, child in
                    Self(node: child, onAction: onAction)
                }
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
