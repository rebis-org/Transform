public import ModsABI
public import ModsSDK
import Macros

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
