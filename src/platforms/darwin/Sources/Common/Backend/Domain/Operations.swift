import Macros

@MemberwiseInit
public struct OperationSpec: Hashable, Sendable {
    public let action: ActionRequest
    public let menuLabelKey: String?
    public let tooltipKey: String?
    public let symbol: String

    public var label: String {
        "operation.\(action.rawValue)"
    }
}

public enum OperationTable {
    public static let rows: [OperationSpec] = [
        OperationSpec(
            action: .decompress,
            menuLabelKey: nil,
            tooltipKey: "command.decompressSingleCompressedFile",
            symbol: "square.and.arrow.up",
        ),
        OperationSpec(
            action: .unarchive,
            menuLabelKey: nil,
            tooltipKey: "command.unarchiveDestinationFolder",
            symbol: "tray.and.arrow.up",
        ),
        OperationSpec(
            action: .compress,
            menuLabelKey: "common.compress",
            tooltipKey: "command.compressSingleFile",
            symbol: "square.and.arrow.down",
        ),
        OperationSpec(
            action: .archive,
            menuLabelKey: "common.archive",
            tooltipKey: "command.createArchiveSelectedSources",
            symbol: "tray.and.arrow.down",
        ),
    ]

    public static func spec(for action: ActionRequest) -> OperationSpec? {
        rows.first { $0.action == action }
    }
}

@MemberwiseInit
public struct ActionMenuRow: Hashable, Sendable {
    public let message: String
    public let action: ActionRequest
    public let asksForDestination: Bool
    public let titleKey: String
}

extension ActionMenuRow {
    public var title: String {
        Localization.string(titleKey)
    }
}

public enum ActionMenu {
    public static let rows: [ActionMenuRow] = OperationTable.rows.flatMap(rows(for:))

    public static func rows(for spec: OperationSpec) -> [ActionMenuRow] {
        [
            ActionMenuRow(
                message: "\(spec.action.rawValue)Here",
                action: spec.action,
                asksForDestination: false,
                titleKey: "menu.\(spec.action.rawValue).here",
            ),
            ActionMenuRow(
                message: "\(spec.action.rawValue)To",
                action: spec.action,
                asksForDestination: true,
                titleKey: "menu.\(spec.action.rawValue).to",
            ),
        ]
    }

    public static func row(named message: some StringProtocol) -> ActionMenuRow? {
        let name = String(message)
        return rows.first { $0.message == name }
    }

    public static func row(at index: Int) -> ActionMenuRow? {
        if rows.indices.contains(index) { rows[index] } else { nil }
    }

    public static func index(of row: ActionMenuRow) -> Int? {
        rows.firstIndex(of: row)
    }
}
