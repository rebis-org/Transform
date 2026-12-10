package import SwiftUI
import Backend
import Design
import Macros
import Shared

@MemberwiseInit(access: "package")
package struct BrowserViewOptions: View {
    @Bindable private var model: BrowserModel
    private let onClose: (() -> Void)?
    @State private var confirmsColumnWidthReset: Bool = false

    package var body: some View {
        Form {
            viewSection
            itemSection
            arrangementSection
            appearanceSection
            interactionSection
            searchSection
        }
        .groupedForm()
        .accessibilityIdentifier("settings.view.root")
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: Dimensions.Layout.spacious) {
                Text(#localized("settings.liveChangesFootnote"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(#localized("common.done")) {
                    onClose?()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("settings.view.done")
            }
            .padding()
        }
        .alert(#localized("settings.restoreDefaultColumnWidths"), isPresented: $confirmsColumnWidthReset) {
            Button(#localized("settings.restoreDefaultColumnWidths"), role: .destructive) {
                model.restoreDefaultColumnWidths()
            }
            Button(#localized("common.cancel"), role: .cancel) {}
        }
    }

    private func sectionHeader(_ key: String) -> some View {
        Text(key)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
    }

    private var viewSection: some View {
        Section {
            Picker(#localized("common.viewMode"), selection: Binding(
                get: { model.state.viewMode },
                set: { model.setViewMode($0) },
            )) {
                ForEach(BrowserViewMode.availableCases, id: \.self) { mode in
                    Text(#localized(mode.titleKey)).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("settings.view.mode")
            Toggle(#localized("settings.browser.showHidden"), isOn: Binding(
                get: { model.state.showsHiddenFiles },
                set: { model.setShowsHiddenFiles($0) },
            ))
            .accessibilityIdentifier("settings.view.hiddenItems")
            #if canImport(AppKit)
                Toggle(#localized("settings.browser.showPreview"), isOn: Binding(
                    get: { model.state.showsPreviewPane },
                    set: { model.setShowsPreviewPane($0) },
                ))
                .accessibilityIdentifier("settings.view.previewPane")
            #endif
            Toggle(#localized("settings.useCurrentViewAsDefault"), isOn: Binding(
                get: { model.usesCurrentViewAsDefault },
                set: { model.setUsesCurrentViewAsDefault($0) },
            ))
            .accessibilityIdentifier("settings.view.useAsDefault")
        } header: {
            sectionHeader(#localized("settings.view"))
        }
    }

    private var itemSection: some View {
        Section {
            switch model.state.viewMode {
            case .icon:
                StepperValueRow(
                    #localized("settings.iconSize"),
                    value: windowBinding(\.iconSize),
                    in: 32 ... 256,
                    step: 8,
                ) { value in
                    measurementInPoints(value)
                }
                .accessibilityIdentifier("settings.items.iconSize")

            case .list:
                ForEach(BrowserColumn.allCases) { column in
                    Toggle(#localized(column.titleKey), isOn: windowBinding(column.visibility))
                        .accessibilityIdentifier("settings.items.column.\(column.id)")
                }
                Picker(#localized("settings.columnWidthMode"), selection: columnWidthMode) {
                    Text(#localized("settings.columnWidth.automatic")).tag(false)
                    Text(#localized("settings.columnWidth.custom")).tag(true)
                }
                .accessibilityIdentifier("settings.items.columnWidthMode")
                if columnWidthMode.wrappedValue {
                    ForEach(BrowserColumn.allCases) { column in
                        SettingsNumberRow(
                            #localized(column.titleKey),
                            value: columnWidth(column),
                            format: .number,
                            meaning: measurementInPoints(
                                model.preferences.columnWidths[column.id] ?? column.defaultWidth,
                            ),
                        )
                        .accessibilityIdentifier("settings.items.columnWidth.\(column.id)")
                    }
                    Button(#localized("settings.restoreDefaultColumnWidths")) {
                        confirmsColumnWidthReset = true
                    }
                    .accessibilityIdentifier("settings.items.restoreColumnWidths")
                }

            case .column:
                StepperValueRow(
                    #localized("settings.columnViewMinimumColumnWidth"),
                    value: windowBinding(\.columnViewMinColumnWidth),
                    in: 80 ... 600,
                    step: 10,
                ) { value in
                    measurementInPoints(value)
                }
                .accessibilityIdentifier("settings.items.columnMinimumWidth")

            case .outline:
                StepperValueRow(
                    #localized("settings.outlineIndentationLevel"),
                    value: windowBinding(\.outlineIndentationPerLevel),
                    in: 0 ... 64,
                    step: 2,
                ) { value in
                    measurementInPoints(value)
                }
                .accessibilityIdentifier("settings.items.outlineIndentation")
                StepperValueRow(
                    #localized("settings.defaultExpansionDepth"),
                    value: windowBinding(\.defaultExpansionDepth),
                    in: 0 ... 64,
                    step: 1,
                ) { depth in
                    Text(verbatim: "\(depth) \(#localized("settings.unit.levels"))")
                }
                .accessibilityIdentifier("settings.items.defaultExpansionDepth")
            }
        } header: {
            sectionHeader(#localized("settings.columns"))
        }
    }

    private var arrangementSection: some View {
        Section {
            Picker(#localized("settings.browser.sortKey"), selection: Binding(
                get: { model.state.sortKey },
                set: { model.updateSort(key: $0, ascending: model.state.sortAscending) },
            )) {
                ForEach(Sort.Key.allCases) { key in
                    Text(#localized(key.titleKey)).tag(key)
                }
            }
            .accessibilityIdentifier("settings.arrangement.sortKey")
            Picker(#localized("settings.sortAscending"), selection: Binding(
                get: { model.state.sortAscending },
                set: { model.updateSort(key: model.state.sortKey, ascending: $0) },
            )) {
                Text(#localized("settings.sortAscending")).tag(true)
                Text(#localized("settings.sortDescending")).tag(false)
            }
            .accessibilityIdentifier("settings.arrangement.direction")
            Toggle(#localized("settings.groupDirectoriesFirst"), isOn: windowBinding(\.groupsDirectoriesFirst))
                .accessibilityIdentifier("settings.arrangement.directoriesFirst")
        } header: {
            sectionHeader(#localized("settings.sorting"))
        }
    }

    private var appearanceSection: some View {
        Section {
            HStack(spacing: Dimensions.Layout.medium) {
                Text(#localized("settings.hiddenItemDimming"))
                Slider(value: windowBinding(\.hiddenItemDimmingOpacity), in: 0.2 ... 1)
                    .accessibilityLabel(#localized("settings.hiddenItemDimming"))
                    .accessibilityIdentifier("settings.appearance.dimming")
                Text(
                    model.preferences.hiddenItemDimmingOpacity,
                    format: .percent.precision(.fractionLength(0)),
                )
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 44, alignment: .trailing)
            }
            HStack(spacing: Dimensions.Layout.base) {
                Image(systemName: "doc")
                    .accessibilityHidden(true)
                Text(#localized("settings.hiddenItemDimming.sample"))
                Spacer()
                Text(Formatting.byteCount(1_024))
                    .font(.caption.monospacedDigit())
            }
            .foregroundStyle(.secondary.opacity(model.preferences.hiddenItemDimmingOpacity))
            .accessibilityIdentifier("settings.appearance.dimmingPreview")
        } header: {
            sectionHeader(#localized("settings.appearance"))
        }
    }

    private var interactionSection: some View {
        Section {
            Toggle(#localized("settings.allowMultipleSelection"), isOn: windowBinding(\.allowsMultipleSelection))
                .accessibilityIdentifier("settings.interaction.multipleSelection")
        } header: {
            sectionHeader(#localized("settings.interaction"))
        }
    }

    private var searchSection: some View {
        Section {
            Picker(#localized("settings.searchMatching"), selection: windowBinding(\.searchMatcher)) {
                ForEach(BrowserSearchMatchMode.allCases, id: \.self) { mode in
                    Text(#localized(mode.titleKey)).tag(mode)
                }
            }
            .accessibilityIdentifier("settings.search.matching")
            Picker(#localized("settings.browser.searchScope"), selection: windowBinding(\.entrySearchScope)) {
                Text(#localized("settings.browser.searchScope.all")).tag(EntrySearchScope.allIndexed)
                Text(#localized("settings.browser.searchScope.recents")).tag(EntrySearchScope.recentsOnly)
            }
            .accessibilityIdentifier("settings.search.scope")
        } header: {
            sectionHeader(#localized("settings.search"))
        }
    }

    private func windowBinding<Value>(_ keyPath: WritableKeyPath<BrowserPreferences, Value>) -> Binding<Value> {
        Binding(
            get: { model.preferences[keyPath: keyPath] },
            set: { value in
                model.updatePreferences { $0[keyPath: keyPath] = value }
            },
        )
    }

    private var columnWidthMode: Binding<Bool> {
        Binding(
            get: { !model.preferences.columnWidths.isEmpty },
            set: { enabled in
                model.updatePreferences { preferences in
                    preferences.columnWidths = enabled
                        ? Dictionary(
                            uniqueKeysWithValues: BrowserColumn.allCases.map { ($0.id, $0.defaultWidth) },
                        )
                        : [:]
                }
            },
        )
    }

    private func columnWidth(_ column: BrowserColumn) -> Binding<Double> {
        Binding(
            get: { model.preferences.columnWidths[column.id] ?? column.defaultWidth },
            set: { width in
                let clamped = min(max(width, 40), 1_200)
                model.updatePreferences { $0.columnWidths[column.id] = clamped }
            },
        )
    }
}
