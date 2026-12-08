public import Shared
public import SwiftUI
import Backend
import Design
import Foundation
import Macros
import ModsABI
import Settings
import UniformTypeIdentifiers

@MemberwiseInit
public struct ModsSettingsView: View {
    private let registry: ModsRegistry?

    private let settings: AppSettingsModel?

    public var body: some View {
        if let registry {
            ModsSettingsContent(registry: registry, settings: settings)
        } else {
            ContentUnavailableView(
                #localized("settings.mods"),
                systemImage: "puzzlepiece.extension",
                description: Text(
                    ModsFeature.isSupported
                        ? #localized("settings.mods.requiresMacOS15")
                        : #localized("settings.mods.disabled"),
                ),
            )
        }
    }
}

private struct ModsSettingsContent: View {
    private enum SampleAction: Hashable {
        case install
        case remove
    }

    private let registry: ModsRegistry
    private let settings: AppSettingsModel?
    @State private var sampleError: String?
    @State private var pendingSampleAction: SampleAction?
    @State private var scope = ModsRootScope()
    @State private var showsFolderPicker = false

    @State private var panes: [ModsPane] = []

    init(registry: ModsRegistry, settings: AppSettingsModel?) {
        self.registry = registry
        self.settings = settings
    }

    var body: some View {
        Form {
            Section(#localized("settings.mods")) {
                ValueRow(#localized("settings.mods.folder")) {
                    Text(verbatim: scope.root.fileSystemPath)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    if !scope.usesDefaultRoot {
                        Button(#localized("settings.mods.defaultFolder")) {
                            adoptRoot(nil)
                        }
                        .buttonStyle(.borderless)
                    }
                    Button(#localized("settings.mods.chooseFolder")) {
                        showsFolderPicker = true
                    }
                    .buttonStyle(.borderless)
                }
                ValueRow(#localized("settings.mods.rules")) {
                    Text(registry.rules.count, format: .number)
                }
                if let settings {
                    ValueRow(#localized("settings.mods.transport")) {
                        Picker(#localized("settings.mods.transport"), selection: Binding(
                            get: { settings.mods.transport },
                            set: { settings.mods.transport = $0 },
                        )) {
                            Text(#localized("settings.mods.transport.service")).tag("service")
                            Text(#localized("settings.mods.transport.helper")).tag("helper")
                        }
                        .labelsHidden()
                        .accessibilityIdentifier("settings.mods.transport")
                    }
                }
            }

            Section {
                ActionRow(note: #localized("settings.mods.samplesNote")) {
                    if ModsSamples.hasInstalled(in: scope.root) {
                        Button(#localized("settings.mods.removeSamples")) {
                            pendingSampleAction = .remove
                        }
                        .accessibilityIdentifier("settings.mods.removeSamples")
                    } else {
                        Button(#localized("settings.mods.createSamples")) {
                            pendingSampleAction = .install
                        }
                        .accessibilityIdentifier("settings.mods.createSamples")
                    }
                }

                if let sampleError {
                    Text(sampleError)
                        .rowNote()
                        .foregroundStyle(Palette.destructive)
                }
            }

            if registry.mods.isEmpty {
                Section {
                    Text(#localized("settings.mods.empty"))
                        .rowNote()
                }
            } else {
                Section(#localized("settings.mods.installed")) {
                    ForEach(Array(registry.mods.enumerated()), id: \.element.id) { index, mod in
                        ModRow(registry: registry, mod: mod, index: index)
                    }
                }
            }

            if !registry.failures.isEmpty {
                Section(#localized("settings.mods.failures")) {
                    ForEach(registry.failures, id: \.directory) { failure in
                        ValueRow {
                            Text(verbatim: failure.directory.lastPathComponent)
                        } caption: {
                            Text(verbatim: failure.message)
                                .rowNote()
                                .foregroundStyle(Palette.destructive)
                        } trailing: {
                            EmptyView()
                        }
                    }
                }
            }

            if !panes.isEmpty {
                Section(#localized("settings.mods.pane")) {
                    ForEach(panes) { pane in
                        ModsPaneRow(registry: registry, pane: pane)
                    }
                }
            }

            if let settings {
                ModsLimitsSection(settings: settings)
            }
        }
        .groupedForm()
        .accessibilityIdentifier("settings.mods.root")
        .fileImporter(
            isPresented: $showsFolderPicker,
            allowedContentTypes: [.folder],
        ) { result in
            guard case let .success(url) = result,
                  let bookmark = ModsPaths.bookmark(for: url) else { return }

            adoptRoot(bookmark)
        }
        .task {
            scope.resolve(settings?.mods.rootBookmark)
            await registry.scan(root: scope.root)
        }

        .task(id: scope.root) {
            let root = scope.root
            for await _ in DirectoryMonitor.changes(at: root) {
                await registry.scan(root: root)
            }
        }
        .task(id: registry.revision) {
            panes = await registry.panes()
        }
        .task(id: pendingSampleAction) {
            guard let action = pendingSampleAction else { return }

            await run(action)
            pendingSampleAction = nil
        }
    }

    private func adoptRoot(_ bookmark: Data?) {
        settings?.mods.rootBookmark = bookmark
        scope.resolve(bookmark)
        let root = scope.root
        FireAndForget.run(priority: .userInitiated) {
            await registry.scan(root: root)
        }
    }

    private func run(_ action: SampleAction) async {
        do {
            switch action {
            case .install:
                try ModsSamples.install(into: scope.root)

            case .remove:
                for id in ModsSamples.installedIdentifiers(in: scope.root) {
                    await registry.deactivate(id)
                }
                try ModsSamples.uninstall(from: scope.root)
            }
            sampleError = nil
        } catch {
            sampleError = error.localizedDescription
        }
        await registry.scan(root: scope.root)
    }
}

private struct ModsLimitsSection: View {
    let settings: AppSettingsModel

    var body: some View {
        Section {
            ForEach(ModsABI.limits, id: \.id) { descriptor in
                StepperValueRow(
                    label(for: descriptor),
                    value: binding(for: descriptor),
                    in: descriptor.minimum ... descriptor.maximum,
                    step: step(for: descriptor),
                ) { value in
                    Text(verbatim: formatted(value, descriptor))
                }
                .accessibilityIdentifier("settings.mods.limits.\(descriptor.key)")
            }
        } header: {
            SettingsSectionHeader(
                "settings.mods.limits",
                pane: .mods,
                keyNames: [ModsPreferences.Key.limits.name],
                domain: .standard,
            )
        } footer: {
            Text(#localized("settings.mods.limits.footer"))
        }
    }

    private static let labelKeys: [ModsLimitID: String] = [
        .heapBytes: "settings.mods.limit.heapBytes",
        .callCpuMilliseconds: "settings.mods.limit.callCpuMilliseconds",
        .quotaCpuMilliseconds: "settings.mods.limit.quotaCpuMilliseconds",
        .quotaWindowMilliseconds: "settings.mods.limit.quotaWindowMilliseconds",
        .timerCount: "settings.mods.limit.timerCount",
        .linearMemoryBytes: "settings.mods.limit.linearMemoryBytes",
        .processMemoryBytes: "settings.mods.limit.processMemoryBytes",
        .callWallMilliseconds: "settings.mods.limit.callWallMilliseconds",
        .moduleBytes: "settings.mods.limit.moduleBytes",
        .manifestBytes: "settings.mods.limit.manifestBytes",
        .sourceBytes: "settings.mods.limit.sourceBytes",
        .listingEntries: "settings.mods.limit.listingEntries",
        .readBytes: "settings.mods.limit.readBytes",
        .readBudgetBytes: "settings.mods.limit.readBudgetBytes",
        .readCalls: "settings.mods.limit.readCalls",
        .labelBytes: "settings.mods.limit.labelBytes",
        .activeMods: "settings.mods.limit.activeMods",
        .failuresBeforeDisable: "settings.mods.limit.failuresBeforeDisable",
        .uiNodes: "settings.mods.limit.uiNodes",
    ]

    private func label(for descriptor: ModsLimitDescriptor) -> String {
        #localized(Self.labelKeys[descriptor.id] ?? "settings.mods.limits")
    }

    private func binding(for descriptor: ModsLimitDescriptor) -> Binding<Int> {
        Binding(
            get: { bounded(settings.mods.limits[descriptor.key] ?? descriptor.initial, descriptor) },
            set: { settings.mods.limits[descriptor.key] = bounded($0, descriptor) },
        )
    }

    private func bounded(_ value: Int, _ descriptor: ModsLimitDescriptor) -> Int {
        min(max(value, descriptor.minimum), descriptor.maximum)
    }

    private func formatted(_ value: Int, _ descriptor: ModsLimitDescriptor) -> String {
        switch descriptor.unit {
        case "bytes":
            Formatting.byteCount(UInt64(max(0, value)))

        case "milliseconds":
            Duration.milliseconds(value).formatted(
                .units(allowed: [.hours, .minutes, .seconds, .milliseconds], width: .abbreviated, maximumUnitCount: 1),
            )

        default:
            value.formatted()
        }
    }

    private func step(for descriptor: ModsLimitDescriptor) -> Int {
        let range = descriptor.minimum ... descriptor.maximum
        switch descriptor.unit {
        case "milliseconds":
            return StepperStep.duration(in: range)

        default:
            return StepperStep.count(in: range)
        }
    }
}

private struct ModRow: View {
    private enum Activation: Hashable {
        case activate
        case deactivate
    }

    private let registry: ModsRegistry
    let mod: ModsSnapshot
    let index: Int
    @State private var pendingActivation: Activation?

    init(registry: ModsRegistry, mod: ModsSnapshot, index: Int) {
        self.registry = registry
        self.mod = mod
        self.index = index
    }

    var body: some View {
        ValueRow {
            Text(mod.name)
                .font(.body)
        } caption: {
            Text(verbatim: Localization.listJoin([mod.id, mod.version, mod.frontend.rawValue]))
                .rowNote()
            if let message = mod.message {
                Text(verbatim: message)
                    .rowNote()
                    .foregroundStyle(Palette.destructive)
            }
        } trailing: {
            HStack(spacing: Dimensions.Layout.base) {
                Text(stateTitle)
                    .rowNote()
                    .accessibilityIdentifier("settings.mods.state.\(mod.id)")
                RowReorderButtons(
                    canMoveUp: index > 0,
                    canMoveDown: index < registry.mods.count - 1,
                    onUp: { registry.move(id: mod.id, by: -1) },
                    onDown: { registry.move(id: mod.id, by: 1) },
                    identifierPrefix: "settings.mods.\(mod.id)",
                )
                Button(mod.state == .active ? #localized("settings.mods.disable") : #localized("settings.mods.enable")) {
                    pendingActivation = mod.state == .active ? .deactivate : .activate
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("settings.mods.activate.\(mod.id)")
            }
        }
        .task(id: pendingActivation) {
            guard let activation = pendingActivation else { return }

            switch activation {
            case .activate:
                await registry.activate(mod.id)

            case .deactivate:
                await registry.deactivate(mod.id)
            }
            pendingActivation = nil
        }
    }

    private var stateTitle: String {
        switch mod.state {
        case .active:
            #localized("settings.mods.state.active")

        case .failed:
            #localized("settings.mods.state.failed")

        case .disabled:
            #localized("settings.mods.state.disabled")
        }
    }
}
