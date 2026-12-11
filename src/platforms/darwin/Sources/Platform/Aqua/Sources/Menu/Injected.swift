import AppKit

extension MainMenu {
    private static let injectedSystemActions: Set<String> = [
        "miniaturizeAll:",
        "toggleTabBar:",
        "selectPreviousTab:",
        "selectNextTab:",
        "moveTabToNewWindow:",
        "mergeAllWindows:",
    ]

    private static let injectedSystemItems: Set<String> = [
        "全部最小化", "全部缩放", "Minimize All", "Zoom All",
        "显示标签页栏", "显示所有标签页", "显示上一个标签页", "显示下一个标签页",
        "将标签页移到新窗口", "合并所有窗口", "从组中移除窗口", "移除组窗口",
        "Show Tab Bar", "Show All Tabs", "Show Previous Tab", "Show Next Tab",
        "Move Tab to New Window", "Merge All Windows", "Remove Window from Group",
        "Remove Window from Set",
        "將全部縮到最小", "縮放全部", "顯示標籤頁列", "顯示所有標籤頁",
        "顯示上一個標籤頁", "顯示下一個標籤頁", "將標籤頁移到新視窗",
        "合併所有視窗", "從組合中移除視窗",
        "將全部縮到最細", "顯示分頁列", "顯示所有分頁",
        "顯示上一個分頁", "顯示下一個分頁", "將分頁移至新視窗",
        "從組合移除視窗",
    ]

    private static let retitledSystemItems: [String: String] = [
        "移动与调整大小": "移动与调整",
        "移動與調整大小": "移動與調整",
        "从组中移除窗口": "移除组窗口",
        "從組合中移除視窗": "移除組窗口",
    ]

    private static let injectedRestoreSizeItems: Set<String> = [
        "恢复上一个大小", "返回上一個大小", "回到之前大小", "Return to Previous Size",
    ]

    static func pruneSystemItems(in menu: NSMenu) {
        for item in menu.items {
            if let submenu = item.submenu {
                pruneSystemItems(in: submenu)
            }
            if let renamed = retitledSystemItems[item.title] {
                item.title = renamed
            }
            let injected = injectedSystemItems.contains(item.title)
                || injectedRestoreSizeItems.contains(item.title)
                || (item.action.map { injectedSystemActions.contains($0.description) } ?? false)
            if injected {
                menu.removeItem(item)
            }
        }
    }
}
