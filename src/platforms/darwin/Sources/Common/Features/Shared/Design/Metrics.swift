public import Backend
public import Foundation
import Substrate

public enum DesignMetrics {
    private static let table = Locked(TunablePreferences())

    public static func install(_ tunables: TunablePreferences) {
        table.withLock { $0 = tunables }
    }

    public static var current: TunablePreferences {
        table.withLock { $0 }
    }
}

public enum Dimensions {
    public enum MainWindow {
        public static let contentSize = CGSize(width: 1_080, height: 720)
        public static let minimumFrameSize = CGSize(width: 860, height: 560)
    }

    public enum SettingsWindow {
        public static let contentSize = CGSize(width: 880, height: 620)
        public static let minimumContentSize = CGSize(width: 720, height: 520)
    }

    public enum BrowserSheet {
        public static var minWidth: CGFloat {
            DesignMetrics.current.browserSheetMinWidth
        }

        public static var idealWidth: CGFloat {
            DesignMetrics.current.browserSheetIdealWidth
        }

        public static var minHeight: CGFloat {
            DesignMetrics.current.browserSheetMinHeight
        }
    }

    public enum BrowserSearchField {
        public static var minWidth: CGFloat {
            DesignMetrics.current.browserSearchFieldMinWidth
        }

        public static var idealWidth: CGFloat {
            DesignMetrics.current.browserSearchFieldIdealWidth
        }

        public static var maxWidth: CGFloat {
            DesignMetrics.current.browserSearchFieldMaxWidth
        }
    }

    public enum SettingsSheet {
        public static var minWidth: CGFloat {
            DesignMetrics.current.settingsSheetMinWidth
        }

        public static var idealWidth: CGFloat {
            DesignMetrics.current.settingsSheetIdealWidth
        }
    }

    public enum EditorSheet {
        public static var minWidth: CGFloat {
            DesignMetrics.current.editorSheetMinWidth
        }

        public static let formWidth: CGFloat = 440

        public static let minHeight: CGFloat = 260
    }

    public enum BrowserViewOptions {
        public static let width: CGFloat = 560
        public static let height: CGFloat = 620
    }

    public enum OperationSheet {
        public static var archiveWidth: CGFloat {
            DesignMetrics.current.operationSheetCreateArchiveWidth
        }

        public static var width: CGFloat {
            DesignMetrics.current.operationSheetWidth
        }

        public static let height: CGFloat = 560
    }

    public enum HUD {
        public static var minWidth: CGFloat {
            DesignMetrics.current.hudMinWidth
        }

        public static var maxWidth: CGFloat {
            DesignMetrics.current.hudMaxWidth
        }
    }

    public enum TaskDetails {
        public static let width: CGFloat = 440
        public static let bodyHeight: CGFloat = 320
    }

    public enum TaskCenterColumn {
        public static var minWidth: CGFloat {
            DesignMetrics.current.taskCenterColumnMinWidth
        }

        public static var idealWidth: CGFloat {
            DesignMetrics.current.taskCenterColumnIdealWidth
        }

        public static var maxWidth: CGFloat {
            DesignMetrics.current.taskCenterColumnMaxWidth
        }
    }

    public enum Layout {
        public static let hairline: CGFloat = 2
        public static let compact: CGFloat = 4
        public static let small: CGFloat = 6
        public static let base: CGFloat = 8
        public static let medium: CGFloat = 10
        public static let spacious: CGFloat = 12

        public static let section: CGFloat = 16
        public static let sheet: CGFloat = 20
        public static let panel: CGFloat = 24
    }

    public enum Row {
        public static let verticalInset: CGFloat = 4
        public static let iconColumn: CGFloat = 20

        public static let symbolPointSize: CGFloat = 20
        public static let iconSpacing: CGFloat = Layout.base
        public static let captionSpacing: CGFloat = Layout.hairline
    }

    public enum Spotlight {
        public static let width: CGFloat = 680
        public static let fieldHeight: CGFloat = 56
        public static let rowHeight: CGFloat = 44
        public static let maxListHeight: CGFloat = 380
        public static let sectionHeaderHeight: CGFloat = 34

        public static let footerHeight: CGFloat = 44
        public static let actionPillHeight: CGFloat = 28

        public static let emptyStateHeight: CGFloat = 132

        public static let cornerRadius: CGFloat = 26

        public static let keycapHeight: CGFloat = 18
        public static let keycapRadius: CGFloat = 6

        public static let topInsetRatio: CGFloat = 0.18

        public static let resizeDuration: TimeInterval = 0.15
    }

    public enum Card {
        public static var cornerRadius: CGFloat {
            DesignMetrics.current.cardCornerRadius
        }

        public static var padding: CGFloat {
            DesignMetrics.current.cardPadding
        }

        public static var spacing: CGFloat {
            DesignMetrics.current.cardSpacing
        }

        public static var sidebarMargin: CGFloat {
            DesignMetrics.current.cardSidebarMargin
        }
    }

    public enum Radius {
        public static let chip: CGFloat = 6
        public static let control: CGFloat = 10
        public static var card: CGFloat {
            Card.cornerRadius
        }
    }

    public enum SettingsSidebar {
        public static var minWidth: CGFloat {
            DesignMetrics.current.settingsSidebarMinWidth
        }

        public static var idealWidth: CGFloat {
            DesignMetrics.current.settingsSidebarIdealWidth
        }

        public static var maxWidth: CGFloat {
            DesignMetrics.current.settingsSidebarMaxWidth
        }
    }

    public enum SettingsDetail {
        public static var minWidth: CGFloat {
            DesignMetrics.current.settingsDetailMinWidth
        }
    }

    public enum BrowserIconCell {
        public static var width: CGFloat {
            DesignMetrics.current.browserIconCellWidth
        }

        public static var height: CGFloat {
            DesignMetrics.current.browserIconCellHeight
        }
    }

    public enum Icon {
        public static var taskPhaseWidth: CGFloat {
            DesignMetrics.current.iconTaskPhaseWidth
        }
    }

    public enum Chart {
        public static var throughputHeight: CGFloat {
            DesignMetrics.current.chartThroughputHeight
        }
    }

    public enum LicensesSheet {
        public static var minWidth: CGFloat {
            DesignMetrics.current.licensesSheetMinWidth
        }

        public static var idealWidth: CGFloat {
            DesignMetrics.current.licensesSheetIdealWidth
        }
    }
}
