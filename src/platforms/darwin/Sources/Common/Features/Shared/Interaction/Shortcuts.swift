#if canImport(AppKit)
    public import SwiftUI
    import Backend
    import Foundation
    import Macros

    @MemberwiseInit
    public struct ShortcutsCheatsheetView: View {
        let menuState: AquaMenuState
        let scheme: CommandKeyScheme
        let overrides: [String: String]

        private var rows: [(command: WorkbenchCommand, key: CommandKey)] {
            WorkbenchCommand.remappable.compactMap { command in
                command.key(for: scheme, overrides: overrides).map { (command, $0) }
            }
        }

        public var body: some View {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(rows, id: \.command) { row in
                        HStack(spacing: Dimensions.Layout.spacious) {
                            Label(
                                row.command.menuLabel(snapshot: menuState.snapshot, locale: menuState.locale),
                                systemImage: row.command.symbolName ?? "command",
                            )
                            .lineLimit(1)
                            Spacer(minLength: 16)
                            shortcutText(row.key)
                        }
                        .padding(.horizontal, Dimensions.Layout.compact)
                        .padding(.vertical, Dimensions.Layout.small)

                        if row.command != rows.last?.command {
                            Divider()
                        }
                    }
                }
                .padding(Dimensions.Layout.sheet)
            }
            .frame(minWidth: 380, idealWidth: 440, minHeight: 320, idealHeight: 420)
        }

        private func shortcutText(_ key: CommandKey) -> some View {
            Text(verbatim: key.displayText)
                .font(.body.monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, Dimensions.Layout.base)
                .padding(.vertical, Dimensions.Layout.hairline)
                .background(
                    .quaternary.opacity(0.5),
                    in: RoundedRectangle(cornerRadius: Dimensions.Radius.chip, style: .continuous),
                )
        }
    }

#endif
