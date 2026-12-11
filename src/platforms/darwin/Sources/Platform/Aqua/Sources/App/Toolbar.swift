public import AppKit
public import Shared
import Macros

@MainActor
@MemberwiseInit(access: "internal")
public struct ToolbarLayout: Equatable {
    public enum Item: Hashable {
        case command(WorkbenchCommand)
        case space
        case flexibleSpace
    }

    private enum Token {
        static let space = "space"
        static let flexibleSpace = "flexibleSpace"
        static let summaryLimit = 48
    }

    public private(set) var items: [Item]

    public init(stored: [String]) {
        var items: [Item] = []
        var commands: Set<WorkbenchCommand> = []
        for token in stored {
            switch token {
            case Token.space:
                items.append(.space)

            case Token.flexibleSpace:
                items.append(.flexibleSpace)

            default:
                guard let command = WorkbenchCommand(rawValue: token),
                      command.isToolbarItem,
                      commands.insert(command).inserted
                else { continue }

                items.append(.command(command))
            }
        }
        self.items = items
    }

    public init(identifiers: [NSToolbarItem.Identifier]) {
        self.init(items: identifiers.compactMap { identifier in
            switch identifier {
            case .space:
                .space

            case .flexibleSpace:
                .flexibleSpace

            default:
                WorkbenchCommand(rawValue: identifier.rawValue).map(Item.command)
            }
        })
    }

    public static let standard = Self(items: [
        .command(.archive),
        .command(.unarchive),
        .command(.compress),
        .command(.decompress),
        .flexibleSpace,
        .command(.browseArchive),
    ])

    public static let allowedIdentifiers: [NSToolbarItem.Identifier] =
        WorkbenchCommand.toolbarItems.map(\.toolbarIdentifier) + [.space, .flexibleSpace]

    public var isEmpty: Bool {
        items.isEmpty
    }

    public var spacerCount: Int {
        items.filter { item in
            switch item {
            case .flexibleSpace, .space:
                true

            case .command:
                false
            }
        }.count
    }

    public var identifiers: [NSToolbarItem.Identifier] {
        items.map { item in
            switch item {
            case let .command(command):
                command.toolbarIdentifier

            case .space:
                .space

            case .flexibleSpace:
                .flexibleSpace
            }
        }
    }

    public var stored: [String] {
        items.map { item in
            switch item {
            case let .command(command):
                command.rawValue

            case .space:
                Token.space

            case .flexibleSpace:
                Token.flexibleSpace
            }
        }
    }

    public var summary: String {
        let tokens = stored
        guard tokens.count > Token.summaryLimit else { return tokens.joined(separator: ",") }

        return tokens.prefix(Token.summaryLimit).joined(separator: ",") + ",+\(tokens.count - Token.summaryLimit)"
    }

    public func change(to other: borrowing Self) -> Change {
        var remaining: [Item: Int] = [:]
        for item in items {
            remaining[item, default: 0] += 1
        }
        var added = 0
        for item in other.items {
            if let count = remaining[item], count > 0 {
                remaining[item] = count - 1
            } else {
                added += 1
            }
        }
        let removed = remaining.values.reduce(0, +)
        return Change(
            added: added,
            removed: removed,
            reordered: added == 0 && removed == 0 && items != other.items,
        )
    }

    @MemberwiseInit(access: "internal")
    public struct Change: Equatable, Sendable {
        public var added: Int
        public var removed: Int
        public var reordered: Bool
    }
}
