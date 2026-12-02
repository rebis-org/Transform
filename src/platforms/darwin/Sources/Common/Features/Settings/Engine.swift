package import SwiftUI
import Backend
import Design
import Foundation
import Macros
import Shared

@MemberwiseInit(access: "package")
package struct EngineSettingsPane: View {
    let model: SettingsModel
    @Environment(\.hasPaidAccess)
    private var hasPaidAccess
    @Environment(\.onShowPaidPane)
    private var onShowPaidPane

    private var execution: StdKitExecutionPreferences.Projection {
        model.settings.execution
    }

    package var body: some View {
        SettingsPaneView {
            Form {
                ForEach(EngineCatalog.groups) { group in
                    Section {
                        group.content(model, hasPaidAccess)
                    } header: {
                        SettingsSectionHeader(
                            group.section,
                            showsRestore: hasPaidAccess,
                            restore: restore(for: group),
                        ) {
                            if !hasPaidAccess {
                                paidBadge(group)
                            }
                        }
                    } footer: {
                        let notes = group.footerNotes(execution)
                        if !notes.isEmpty {
                            VStack(alignment: .leading, spacing: Dimensions.Layout.base) {
                                ForEach(notes, id: \.self) { note in
                                    Text(verbatim: note)
                                }
                            }
                        }
                    }
                }
            }
            .groupedForm()
            .accessibilityIdentifier("settings.engine.root")
        }
    }

    private func restore(for group: EngineGroup) -> SettingsRestore {
        let keyNames = group.section.keyNames()
        let domain = group.section.domain
        let model = model
        return SettingsRestore(
            identifier: "settings.engine.\(group.name).reset",
            isDisabled: keyNames.contains { domain.isForced($0) },
        ) { group.restore(model) }
    }

    private func paidBadge(_ group: EngineGroup) -> some View {
        Button(#localized("settings.paid.badge")) { onShowPaidPane?() }
            .buttonStyle(.borderless)
            .accessibilityLabel(#localized("settings.paid.badge"))
            .accessibilityIdentifier("settings.engine.\(group.name).paid")
    }
}

private struct EngineGroup: Identifiable, Sendable {
    let name: String
    let section: SettingsSection
    let footerNotes: @MainActor @Sendable (StdKitExecutionPreferences.Projection) -> [String]
    let content: @MainActor @Sendable (SettingsModel, Bool) -> AnyView
    let restore: @MainActor @Sendable (SettingsModel) -> Void

    var id: String {
        name
    }
}

private enum EngineCatalog {
    static let groups: [EngineGroup] = [
        scheduling,
        memory,
        transport,
        capabilities,
        progress,
        extensions,
    ]

    private static let scheduling = group(
        name: "scheduling",
        titleKey: "settings.engine.scheduling",
        keywords: ["workers", "stack", "parallel", "concurrency"],
        rows: [
            (StdKitExecutionPreferences.Key.workerCountName, EngineSections.workers),
            (StdKitExecutionPreferences.Key.parallelEntryReadsName, EngineSections.parallelEntryReads),
            (StdKitExecutionPreferences.Key.entryReadConcurrencyName, EngineSections.entryReadConcurrency),
        ],
        footerNotes: { execution in
            execution.parallelEntryReads
                ? [
                    #localized("settings.parallelEntryReads.footnote"),
                    #localized("settings.entryReadConcurrency.footnote"),
                ]
                : []
        },
        content: { model, isPaid in
            let execution = model.settings.execution
            return AnyView(Group {
                valueRow(model, isPaid: isPaid, EngineSections.workers, quantity(execution.workerCount, "settings.unit.workers")) {
                    StepperValueRow(#localized(EngineSections.workers.key), value: model.executionBinding(\.workerCount), in: StdKitExecutionPreferences.workerCountRange, step: StepperStep.count(in: StdKitExecutionPreferences.workerCountRange)) {
                        Text(verbatim: quantity($0, "settings.unit.workers"))
                    }
                    .disabledIfForced(StdKitExecutionPreferences.Key.workerCountName)
                }
                valueRow(
                    model,
                    isPaid: isPaid,
                    EngineSections.parallelEntryReads,
                    #localized(execution.parallelEntryReads
                        ? "settings.boolean.enabled" : "settings.boolean.disabled"),
                ) {
                    Toggle(#localized(EngineSections.parallelEntryReads.key), isOn: model.executionBinding(\.parallelEntryReads))
                        .disabledIfForced(StdKitExecutionPreferences.Key.parallelEntryReadsName)
                }
                if EngineSections.entryReadConcurrency.isAvailable(in: model.settings) {
                    valueRow(
                        model,
                        isPaid: isPaid,
                        EngineSections.entryReadConcurrency,
                        quantity(execution.entryReadConcurrency, "settings.unit.reads"),
                    ) {
                        StepperValueRow(#localized(EngineSections.entryReadConcurrency.key), value: model.executionBinding(\.entryReadConcurrency), in: StdKitExecutionPreferences.entryReadConcurrencyRange, step: StepperStep.count(in: StdKitExecutionPreferences.entryReadConcurrencyRange)) {
                            Text(verbatim: quantity($0, "settings.unit.reads"))
                        }
                        .disabledIfForced(StdKitExecutionPreferences.Key.entryReadConcurrencyName)
                    }
                }
            })
        },
        restore: { model in
            let defaults = StdKitExecutionPreferences()
            let execution = model.settings.execution
            execution.workerCount = defaults.workerCount
            execution.parallelEntryReads = defaults.parallelEntryReads
            execution.entryReadConcurrency = defaults.entryReadConcurrency
        },
    )

    private static let memory = group(
        name: "memory",
        titleKey: "settings.engine.memory",
        keywords: ["workspace", "output", "allocation", "input"],
        rows: [
            (StdKitExecutionPreferences.Key.workerStackBytesName, EngineSections.workerStackSize),
            (StdKitExecutionPreferences.Key.workspaceInitialBytesName, EngineSections.workspaceInitialSize),
            (StdKitExecutionPreferences.Key.workspaceMaxGrowthRoundsName, EngineSections.workspaceGrowthRounds),
            (StdKitExecutionPreferences.Key.maxOutputAllocationName, EngineSections.maxOutputAllocation),
            (StdKitExecutionPreferences.Key.maxArchiveInputBytesName, EngineSections.maxArchiveInputSize),
        ],
        content: { model, isPaid in
            let execution = model.settings.execution
            return AnyView(Group {
                byteRow(model, isPaid: isPaid, EngineSections.workerStackSize, \.workerStackBytes, StdKitExecutionPreferences.Key.workerStackBytesName)
                byteRow(model, isPaid: isPaid, EngineSections.workspaceInitialSize, \.workspaceInitialBytes, StdKitExecutionPreferences.Key.workspaceInitialBytesName)
                valueRow(
                    model,
                    isPaid: isPaid,
                    EngineSections.workspaceGrowthRounds,
                    quantity(execution.workspaceMaxGrowthRounds, "settings.unit.rounds"),
                ) {
                    StepperValueRow(#localized(EngineSections.workspaceGrowthRounds.key), value: model.executionBinding(\.workspaceMaxGrowthRounds), in: 0 ... 64, step: StepperStep.count(in: 0 ... 64)) {
                        Text(verbatim: quantity($0, "settings.unit.rounds"))
                    }
                    .disabledIfForced(StdKitExecutionPreferences.Key.workspaceMaxGrowthRoundsName)
                }
                unlimitedByteRow(model, isPaid: isPaid, EngineSections.maxOutputAllocation, \.maxOutputAllocation, StdKitExecutionPreferences.Key.maxOutputAllocationName)
                unlimitedByteRow(model, isPaid: isPaid, EngineSections.maxArchiveInputSize, \.maxArchiveInputBytes, StdKitExecutionPreferences.Key.maxArchiveInputBytesName)
            })
        },
        restore: { model in
            let defaults = StdKitExecutionPreferences()
            let execution = model.settings.execution
            execution.workerStackBytes = defaults.workerStackBytes
            execution.workspaceInitialBytes = defaults.workspaceInitialBytes
            execution.workspaceMaxGrowthRounds = defaults.workspaceMaxGrowthRounds
            execution.maxOutputAllocation = defaults.maxOutputAllocation
            execution.maxArchiveInputBytes = defaults.maxArchiveInputBytes
        },
    )

    private static let transport = group(
        name: "transport",
        titleKey: "settings.transport",
        keywords: ["transport", "session", "streaming", "stream", "envelope", "delivery"],
        rows: [
            (StdKitExecutionPreferences.Key.transportName, EngineSections.transport),
            (StdKitExecutionPreferences.Key.deliveryModeName, EngineSections.deliveryMode),
        ],
        footerNotes: { _ in
            [
                #localized("settings.transport.footnote"),
                #localized("settings.deliveryMode.footnote"),
            ]
        },
        content: { model, isPaid in
            let execution = model.settings.execution
            let transportLabel =
                switch execution.transport {
                case .envelope:
                    "settings.transport.envelope"

                case .session:
                    "settings.transport.session"

                case .stream:
                    "settings.transport.stream"
                }
            return AnyView(Group {
                valueRow(model, isPaid: isPaid, EngineSections.transport, #localized(transportLabel)) {
                    Picker(#localized(EngineSections.transport.key), selection: model.executionBinding(\.transport)) {
                        Text(#localized("settings.transport.envelope")).tag(StdKitTransport.envelope)
                        Text(#localized("settings.transport.session")).tag(StdKitTransport.session)
                        Text(#localized("settings.transport.stream")).tag(StdKitTransport.stream)
                    }
                    .disabledIfForced(StdKitExecutionPreferences.Key.transportName)
                }
                valueRow(
                    model,
                    isPaid: isPaid,
                    EngineSections.deliveryMode,
                    #localized(execution.deliveryMode == 0
                        ? "settings.deliveryMode.auto" : "settings.deliveryMode.verified"),
                ) {
                    Picker(#localized(EngineSections.deliveryMode.key), selection: model.executionBinding(\.deliveryMode)) {
                        Text(#localized("settings.deliveryMode.auto")).tag(UInt64(0))
                        Text(#localized("settings.deliveryMode.verified")).tag(UInt64(1))
                    }
                    .disabledIfForced(StdKitExecutionPreferences.Key.deliveryModeName)
                }
            })
        },
        restore: { model in
            let defaults = StdKitExecutionPreferences()
            let execution = model.settings.execution
            execution.transport = defaults.transport
            execution.deliveryMode = defaults.deliveryMode
        },
    )

    private static let capabilities = group(
        name: "capabilities",
        titleKey: "settings.resourceCapabilities",
        keywords: ["capabilities", "provider", "onprem", "offprem", "vendor", "system"],
        rows: [
            (StdKitExecutionPreferences.Key.resourceCapabilitiesName, EngineSections.resourceCapabilities),
            (StdKitExecutionPreferences.Key.providerName, EngineSections.provider),
        ],
        content: { model, isPaid in
            let execution = model.settings.execution
            return AnyView(Group {
                valueRow(
                    model,
                    isPaid: isPaid,
                    EngineSections.resourceCapabilities,
                    execution.resourceCapabilities == 0
                        ? #localized("settings.buildCapabilities")
                        : execution.resourceCapabilities.formatted(
                            .number.locale(Formatting.presentationLocale),
                        ),
                ) {
                    SettingsNumberRow(#localized(EngineSections.resourceCapabilities.key), value: model.executionBinding(\.resourceCapabilities), format: .number)
                        .disabledIfForced(StdKitExecutionPreferences.Key.resourceCapabilitiesName)
                }
                valueRow(model, isPaid: isPaid, EngineSections.provider, providerName(execution.provider)) {
                    Picker(#localized(EngineSections.provider.key), selection: Binding(
                        get: { StdKitProvider(rawValue: execution.provider) ?? .onprem },
                        set: { model.executionBinding(\.provider).wrappedValue = $0.rawValue },
                    )) {
                        ForEach(StdKitProvider.availableCases, id: \.self) { provider in
                            Text(providerName(provider)).tag(provider)
                        }
                    }
                    .disabledIfForced(StdKitExecutionPreferences.Key.providerName)
                }
            })
        },
        restore: { model in
            let defaults = StdKitExecutionPreferences()
            let execution = model.settings.execution
            execution.resourceCapabilities = defaults.resourceCapabilities
            execution.provider = defaults.provider
        },
    )

    private static let progress = group(
        name: "progress",
        titleKey: "settings.progress",
        keywords: ["interval", "delta", "throughput", "window", "samples"],
        rows: [
            (StdKitExecutionPreferences.Key.progressMinIntervalMillisecondsName, EngineSections.progressInterval),
            (StdKitExecutionPreferences.Key.progressMinBytesDeltaName, EngineSections.progressByteDelta),
            (StdKitExecutionPreferences.Key.throughputSampleWindowName, EngineSections.throughputSampleWindow),
            (StdKitExecutionPreferences.Key.throughputMaxSamplesName, EngineSections.throughputMaxSamples),
        ],
        content: { model, isPaid in
            let execution = model.settings.execution
            let bytes = model.executionBinding(\.progressMinBytesDelta)
            let clampedBytes = Binding(
                get: { UInt64(max(0, bytes.wrappedValue)) },
                set: { bytes.wrappedValue = Int(clamping: $0) },
            )
            return AnyView(Group {
                valueRow(
                    model,
                    isPaid: isPaid,
                    EngineSections.progressInterval,
                    Formatting.duration(
                        .milliseconds(Int64(execution.progressMinIntervalMilliseconds)),
                        allowedUnits: [.milliseconds], width: .abbreviated,
                    ),
                ) {
                    StepperValueRow(#localized(EngineSections.progressInterval.key), value: model.executionBinding(\.progressMinIntervalMilliseconds), in: 0 ... 60_000, step: StepperStep.duration(in: 0 ... 60_000)) { value in
                        Text(Formatting.duration(
                            .milliseconds(Int64(value)),
                            allowedUnits: [.milliseconds], width: .abbreviated,
                        ))
                    }
                    .disabledIfForced(StdKitExecutionPreferences.Key.progressMinIntervalMillisecondsName)
                }
                valueRow(
                    model,
                    isPaid: isPaid,
                    EngineSections.progressByteDelta,
                    Formatting.byteCount(UInt64(max(0, execution.progressMinBytesDelta))),
                ) {
                    SettingsByteCountRow(#localized(EngineSections.progressByteDelta.key), bytes: clampedBytes, isForced: isForced(model, StdKitExecutionPreferences.Key.progressMinBytesDeltaName))
                }
                valueRow(
                    model,
                    isPaid: isPaid,
                    EngineSections.throughputSampleWindow,
                    quantity(execution.throughputSampleWindow, "settings.unit.samples"),
                ) {
                    StepperValueRow(#localized(EngineSections.throughputSampleWindow.key), value: model.executionBinding(\.throughputSampleWindow), in: 2 ... 1_000, step: StepperStep.count(in: 2 ... 1_000)) {
                        Text(verbatim: quantity($0, "settings.unit.samples"))
                    }
                    .disabledIfForced(StdKitExecutionPreferences.Key.throughputSampleWindowName)
                }
                valueRow(
                    model,
                    isPaid: isPaid,
                    EngineSections.throughputMaxSamples,
                    quantity(execution.throughputMaxSamples, "settings.unit.samples"),
                ) {
                    StepperValueRow(#localized(EngineSections.throughputMaxSamples.key), value: model.executionBinding(\.throughputMaxSamples), in: 10 ... 10_000, step: StepperStep.count(in: 10 ... 10_000)) {
                        Text(verbatim: quantity($0, "settings.unit.samples"))
                    }
                    .disabledIfForced(StdKitExecutionPreferences.Key.throughputMaxSamplesName)
                }
            })
        },
        restore: { model in
            let defaults = StdKitExecutionPreferences()
            let execution = model.settings.execution
            execution.progressMinIntervalMilliseconds = defaults.progressMinIntervalMilliseconds
            execution.progressMinBytesDelta = defaults.progressMinBytesDelta
            execution.throughputSampleWindow = defaults.throughputSampleWindow
            execution.throughputMaxSamples = defaults.throughputMaxSamples
        },
    )

    private static let extensions = group(
        name: "extensions",
        titleKey: "settings.extensionRuntime",
        keywords: ["extension", "runtime", "provider", "cache"],
        rows: [
            (StdKitExecutionPreferences.Key.maxConcurrentProviderLoadsName, EngineSections.maximumConcurrentProviderLoads),
            (StdKitExecutionPreferences.Key.providerRequestMaxAgeName, EngineSections.requestValidity),
            (StdKitExecutionPreferences.Key.providerMaxCachedArchiveSizeName, EngineSections.maximumCachedArchiveSize),
        ],
        content: { model, isPaid in
            let execution = model.settings.execution
            return AnyView(Group {
                valueRow(
                    model,
                    isPaid: isPaid,
                    EngineSections.maximumConcurrentProviderLoads,
                    quantity(execution.maxConcurrentProviderLoads, "settings.unit.loads"),
                ) {
                    StepperValueRow(#localized(EngineSections.maximumConcurrentProviderLoads.key), value: model.executionBinding(\.maxConcurrentProviderLoads), in: 1 ... 256, step: StepperStep.count(in: 1 ... 256)) {
                        Text(verbatim: quantity($0, "settings.unit.loads"))
                    }
                    .disabledIfForced(StdKitExecutionPreferences.Key.maxConcurrentProviderLoadsName)
                }
                valueRow(
                    model,
                    isPaid: isPaid,
                    EngineSections.requestValidity,
                    Formatting.durationMinutes(
                        Int((execution.providerRequestMaxAge / 60).rounded()),
                    ),
                ) {
                    StepperValueRow(
                        #localized(EngineSections.requestValidity.key),
                        value: Binding(
                            get: { Int((execution.providerRequestMaxAge / 60).rounded()) },
                            set: { execution.providerRequestMaxAge = Double($0 * 60) },
                        ), in: 1 ... 1_440, step: StepperStep.duration(in: 1 ... 1_440),
                    ) { minutes in
                        Text(Formatting.durationMinutes(minutes))
                    }
                    .disabledIfForced(StdKitExecutionPreferences.Key.providerRequestMaxAgeName)
                }
                valueRow(
                    model,
                    isPaid: isPaid,
                    EngineSections.maximumCachedArchiveSize,
                    Formatting.byteCount(execution.providerMaxCachedArchiveSize),
                ) {
                    SettingsByteCountRow(#localized(EngineSections.maximumCachedArchiveSize.key), bytes: model.executionBinding(\.providerMaxCachedArchiveSize))
                        .disabledIfForced(StdKitExecutionPreferences.Key.providerMaxCachedArchiveSizeName)
                }
            })
        },
        restore: { _ in
            StdKitExecutionPreferences.restoreProviderRuntimeDefaults()
        },
    )

    private static func group(
        name: String,
        titleKey: String,
        keywords: [String],
        rows: [(key: String, row: SettingsRow)],
        footerNotes: @escaping @MainActor @Sendable (StdKitExecutionPreferences.Projection) -> [String] = { _ in [] },
        content: @escaping @MainActor @Sendable (SettingsModel, Bool) -> AnyView,
        restore: @escaping @MainActor @Sendable (SettingsModel) -> Void,
    ) -> EngineGroup {
        EngineGroup(
            name: name,
            section: SettingsSection(
                pane: .engine,
                key: titleKey,
                rows: rows.map(\.row),
                keywords: keywords,
                keyNames: rows.map(\.key),
                domain: .shared,
            ),
            footerNotes: footerNotes,
            content: content,
            restore: restore,
        )
    }

    @MainActor
    private static func valueRow(
        _: SettingsModel,
        isPaid: Bool,
        _ row: SettingsRow,
        _ value: String,
        @ContentBuilder control: () -> some View,
    ) -> some View {
        SettingsPaidControl(
            isPaid: isPaid,
            label: plainValueLabel(#localized(row.key)),
            value: value,
            reference: .row(row),
        ) {
            control()
        }
    }

    @MainActor
    private static func byteRow(
        _ model: SettingsModel,
        isPaid: Bool,
        _ row: SettingsRow,
        _ path: ReferenceWritableKeyPath<StdKitExecutionPreferences.Projection, UInt64>,
        _ preferenceKey: String,
    ) -> some View {
        valueRow(model, isPaid: isPaid, row, Formatting.byteCount(model.settings.execution[keyPath: path])) {
            SettingsByteCountRow(
                #localized(row.key),
                bytes: model.executionBinding(path),
                isForced: isForced(model, preferenceKey),
            )
        }
    }

    @MainActor
    private static func unlimitedByteRow(
        _ model: SettingsModel,
        isPaid: Bool,
        _ row: SettingsRow,
        _ path: ReferenceWritableKeyPath<StdKitExecutionPreferences.Projection, UInt64>,
        _ preferenceKey: String,
    ) -> some View {
        valueRow(
            model,
            isPaid: isPaid,
            row,
            model.settings.execution[keyPath: path] == 0
                ? #localized("settings.unlimited")
                : Formatting.byteCount(model.settings.execution[keyPath: path]),
        ) {
            SettingsByteCountRow(
                #localized(row.key),
                bytes: model.executionBinding(path),
                isForced: isForced(model, preferenceKey),
                zeroMeaning: Text(#localized("settings.unlimited")),
            )
        }
    }

    private static func plainValueLabel(_ template: String) -> String {
        guard let specifier = template.firstIndex(of: "%") else { return template }

        var label = template[..<specifier]
        while let last = label.last, last == ":" || last == "：" || last.isWhitespace {
            label = label.dropLast()
        }
        return String(label)
    }

    private static func quantity(_ value: Int, _ unitKey: String) -> String {
        Formatting.quantity(value, #localized(unitKey))
    }

    @MainActor
    private static func isForced(_ model: SettingsModel, _ key: String) -> Bool {
        model.settings.isForced(key, in: .shared)
    }

    private static func providerName(_ value: UInt64) -> String {
        providerName(StdKitProvider(rawValue: value) ?? .onprem)
    }

    private static func providerName(_ provider: StdKitProvider) -> String {
        let key =
            switch provider {
            case .onprem:
                "settings.provider.onprem"

            case .offprem:
                "settings.provider.offprem"

            case .vendor:
                "settings.provider.vendor"

            case .system:
                "settings.provider.system"
            }
        return #localized(key)
    }
}

enum EngineSections {
    static let workers = SettingsRow("settings.workers", id: "settings.engine.scheduling.workers")
    static let parallelEntryReads = SettingsRow(
        "settings.parallelEntryReads",
        id: "settings.engine.scheduling.parallelReads",
    )
    static let entryReadConcurrency = SettingsRow(
        "settings.entryReadConcurrency",
        id: "settings.engine.scheduling.readConcurrency",
    ) { $0.execution.parallelEntryReads }

    static let workerStackSize = SettingsRow("settings.workerStackSize", id: "settings.engine.memory.stackSize")
    static let workspaceInitialSize = SettingsRow(
        "settings.workspaceInitialSize",
        id: "settings.engine.memory.workspaceInitialSize",
    )
    static let workspaceGrowthRounds = SettingsRow(
        "settings.workspaceGrowthRounds",
        id: "settings.engine.memory.workspaceGrowthRounds",
    )
    static let maxOutputAllocation = SettingsRow(
        "settings.maximumOutputAllocation",
        id: "settings.engine.memory.maxOutputAllocation",
    )
    static let maxArchiveInputSize = SettingsRow(
        "settings.maximumArchiveInputSize",
        id: "settings.engine.memory.maxArchiveInput",
    )

    static let transport = SettingsRow("settings.transport", id: "settings.engine.transport.transport")
    static let deliveryMode = SettingsRow("settings.deliveryMode", id: "settings.engine.transport.delivery")

    static let resourceCapabilities = SettingsRow(
        "settings.resourceCapabilities",
        id: "settings.engine.capabilities.value",
    )
    static let provider = SettingsRow("settings.provider", id: "settings.engine.capabilities.provider")

    static let progressInterval = SettingsRow(
        "settings.minimumProgressInterval",
        id: "settings.engine.progress.interval",
    )
    static let progressByteDelta = SettingsRow(
        "settings.minimumProgressByteDelta",
        id: "settings.engine.progress.byteDelta",
    )
    static let throughputSampleWindow = SettingsRow(
        "settings.throughputSampleWindow",
        id: "settings.engine.progress.sampleWindow",
    )
    static let throughputMaxSamples = SettingsRow(
        "settings.maximumThroughputSamples",
        id: "settings.engine.progress.maxSamples",
    )

    static let maximumConcurrentProviderLoads = SettingsRow(
        "settings.maximumConcurrentProviderLoads",
        id: "settings.engine.extensions.providerLoads",
    )
    static let requestValidity = SettingsRow("settings.requestValidity", id: "settings.engine.extensions.requestValidity")
    static let maximumCachedArchiveSize = SettingsRow(
        "settings.maximumCachedArchiveSize",
        id: "settings.engine.extensions.cachedArchiveSize",
    )

    static let all: [SettingsSection] = EngineCatalog.groups.map(\.section)
}

extension SettingsModel {
    fileprivate func executionBinding<Value>(
        _ keyPath: ReferenceWritableKeyPath<StdKitExecutionPreferences.Projection, Value>,
    ) -> Binding<Value> {
        Binding(
            get: { self.settings.execution[keyPath: keyPath] },
            set: { self.settings.execution[keyPath: keyPath] = $0 },
        )
    }
}
