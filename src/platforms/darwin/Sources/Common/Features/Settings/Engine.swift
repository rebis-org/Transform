package import SwiftUI
import Backend
import Design
import Foundation
import Macros
import Shared

package struct EngineSettingsPane: View {
    let model: SettingsModel
    @Environment(\.hasPaidAccess)
    private var hasPaidAccess
    @Environment(\.onShowPaidPane)
    private var onShowPaidPane
    @State private var resetGroup: EngineGroup?

    package init(model: SettingsModel) {
        self.model = model
    }

    private var execution: StdKitExecutionPreferences.Projection {
        model.settings.execution
    }

    private func binding<Value>(
        _ keyPath: ReferenceWritableKeyPath<StdKitExecutionPreferences.Projection, Value>,
    ) -> Binding<Value> {
        Binding(
            get: { execution[keyPath: keyPath] },
            set: { execution[keyPath: keyPath] = $0 },
        )
    }

    package var body: some View {
        SettingsPaneView {
            Form {
                detailedSections
            }
            .groupedForm()
            .accessibilityIdentifier("settings.engine.root")
            .alert(
                #localized("settings.restoreDefaults"),
                isPresented: Binding(
                    get: { resetGroup != nil },
                    set: { if !$0 { resetGroup = nil } },
                ),
            ) {
                Button(#localized("settings.restore"), role: .destructive) {
                    if let resetGroup { restore(resetGroup) }
                    resetGroup = nil
                }
                Button(#localized("common.cancel"), role: .cancel) { resetGroup = nil }
            }
        }
    }

    private var detailedSections: some View {
        ForEach(EngineGroup.allCases, id: \.self) { group in
            Section {
                groupContent(group)
            } header: {
                SettingsSectionHeader(group.section) {
                    headerAccessory(group)
                }
            } footer: {
                groupFooter(group)
            }
        }
    }

    @ContentBuilder
    private func headerAccessory(_ group: EngineGroup) -> some View {
        if !hasPaidAccess {
            paidBadge(group)
        } else if !group.keyNames.isEmpty {
            Button(#localized("settings.restoreDefaults")) { resetGroup = group }
                .buttonStyle(.borderless)
                .font(.caption)
                .accessibilityIdentifier("settings.engine.\(group.rawValue).reset")
        }
    }

    @ContentBuilder
    private func groupFooter(_ group: EngineGroup) -> some View {
        switch group {
        case .scheduling:
            if execution.parallelEntryReads {
                VStack(alignment: .leading, spacing: Dimensions.Layout.base) {
                    Text(#localized("settings.parallelEntryReads.footnote"))
                    Text(#localized("settings.entryReadConcurrency.footnote"))
                }
            }

        case .transport:
            VStack(alignment: .leading, spacing: Dimensions.Layout.base) {
                Text(#localized("settings.transport.footnote"))
                Text(#localized("settings.deliveryMode.footnote"))
            }

        default:
            EmptyView()
        }
    }

    private func paidBadge(_ group: EngineGroup) -> some View {
        Button(#localized("settings.paid.badge")) { onShowPaidPane?() }
            .buttonStyle(.borderless)
            .accessibilityLabel(#localized("settings.paid.badge"))
            .accessibilityIdentifier("settings.engine.\(group.rawValue).paid")
    }

    @ContentBuilder
    private func groupContent(_ group: EngineGroup) -> some View {
        switch group {
        case .scheduling:
            schedulingContent

        case .memory:
            memoryContent

        case .transport:
            transportContent

        case .capabilities:
            capabilitiesContent

        case .progress:
            progressContent

        case .extensions:
            extensionsContent
        }
    }

    @ContentBuilder
    private var schedulingContent: some View {
        valueRow("settings.workers", quantity(execution.workerCount, "settings.unit.workers"), id: "scheduling.workers") {
            StepperValueRow(#localized("settings.workers"), value: binding(\.workerCount), in: StdKitExecutionPreferences.workerCountRange, step: StepperStep.count(in: StdKitExecutionPreferences.workerCountRange)) {
                Text(verbatim: quantity($0, "settings.unit.workers"))
            }
            .disabledIfForced(StdKitExecutionPreferences.Key.workerCountName)
        }
        valueRow(
            "settings.parallelEntryReads",
            #localized(execution.parallelEntryReads
                ? "settings.boolean.enabled" : "settings.boolean.disabled"),
            id: "scheduling.parallelReads",
        ) {
            Toggle(#localized("settings.parallelEntryReads"), isOn: binding(\.parallelEntryReads))
                .disabledIfForced(StdKitExecutionPreferences.Key.parallelEntryReadsName)
        }
        if execution.parallelEntryReads {
            valueRow(
                "settings.entryReadConcurrency",
                quantity(execution.entryReadConcurrency, "settings.unit.reads"), id: "scheduling.readConcurrency",
            ) {
                StepperValueRow(#localized("settings.entryReadConcurrency"), value: binding(\.entryReadConcurrency), in: StdKitExecutionPreferences.entryReadConcurrencyRange, step: StepperStep.count(in: StdKitExecutionPreferences.entryReadConcurrencyRange)) {
                    Text(verbatim: quantity($0, "settings.unit.reads"))
                }
                .disabledIfForced(StdKitExecutionPreferences.Key.entryReadConcurrencyName)
            }
        }
    }

    @ContentBuilder
    private var memoryContent: some View {
        byteRow(
            "settings.workerStackSize", \.workerStackBytes,
            StdKitExecutionPreferences.Key.workerStackBytesName,
        )
        byteRow(
            "settings.workspaceInitialSize", \.workspaceInitialBytes,
            StdKitExecutionPreferences.Key.workspaceInitialBytesName,
        )
        valueRow(
            "settings.workspaceGrowthRounds", quantity(execution.workspaceMaxGrowthRounds, "settings.unit.rounds"),
            id: "memory.workspaceGrowthRounds",
        ) {
            StepperValueRow(#localized("settings.workspaceGrowthRounds"), value: binding(\.workspaceMaxGrowthRounds), in: 0 ... 64, step: StepperStep.count(in: 0 ... 64)) {
                Text(verbatim: quantity($0, "settings.unit.rounds"))
            }
            .disabledIfForced(StdKitExecutionPreferences.Key.workspaceMaxGrowthRoundsName)
        }
        unlimitedByteRow(
            "settings.maximumOutputAllocation", \.maxOutputAllocation,
            StdKitExecutionPreferences.Key.maxOutputAllocationName,
        )
        unlimitedByteRow(
            "settings.maximumArchiveInputSize", \.maxArchiveInputBytes,
            StdKitExecutionPreferences.Key.maxArchiveInputBytesName,
        )
    }

    @ContentBuilder
    private var transportContent: some View {
        let transportLabel =
            switch execution.transport {
            case .envelope:
                "settings.transport.envelope"

            case .session:
                "settings.transport.session"

            case .stream:
                "settings.transport.stream"
            }
        valueRow(
            "settings.transport",
            #localized(transportLabel),
            id: "transport.transport",
        ) {
            Picker(#localized("settings.transport"), selection: binding(\.transport)) {
                Text(#localized("settings.transport.envelope")).tag(StdKitTransport.envelope)
                Text(#localized("settings.transport.session")).tag(StdKitTransport.session)
                Text(#localized("settings.transport.stream")).tag(StdKitTransport.stream)
            }
            .disabledIfForced(StdKitExecutionPreferences.Key.transportName)
        }
        valueRow(
            "settings.deliveryMode",
            #localized(execution.deliveryMode == 0
                ? "settings.deliveryMode.auto" : "settings.deliveryMode.verified"),
            id: "transport.delivery",
        ) {
            Picker(#localized("settings.deliveryMode"), selection: binding(\.deliveryMode)) {
                Text(#localized("settings.deliveryMode.auto")).tag(UInt64(0))
                Text(#localized("settings.deliveryMode.verified")).tag(UInt64(1))
            }
            .disabledIfForced(StdKitExecutionPreferences.Key.deliveryModeName)
        }
    }

    @ContentBuilder
    private var capabilitiesContent: some View {
        valueRow(
            "settings.resourceCapabilities",
            execution.resourceCapabilities == 0
                ? #localized("settings.buildCapabilities")
                : execution.resourceCapabilities.formatted(
                    .number.locale(Formatting.presentationLocale),
                ), id: "capabilities.value",
        ) {
            SettingsNumberRow(#localized("settings.resourceCapabilities"), value: binding(\.resourceCapabilities), format: .number)
                .disabledIfForced(StdKitExecutionPreferences.Key.resourceCapabilitiesName)
        }
        valueRow("settings.provider", providerName(execution.provider), id: "capabilities.provider") {
            Picker(#localized("settings.provider"), selection: Binding(
                get: { execution.provider == 2 ? UInt64(2) : UInt64(0) },
                set: { binding(\.provider).wrappedValue = $0 },
            )) {
                Text(#localized("settings.provider.onprem")).tag(UInt64(0))
                Text(#localized("settings.provider.offprem")).tag(UInt64(2))
            }
            .disabledIfForced(StdKitExecutionPreferences.Key.providerName)
        }
    }

    @ContentBuilder
    private var progressContent: some View {
        valueRow(
            "settings.minimumProgressInterval",
            Formatting.duration(
                .milliseconds(Int64(execution.progressMinIntervalMilliseconds)),
                allowedUnits: [.milliseconds], width: .abbreviated,
            ), id: "progress.interval",
        ) {
            StepperValueRow(#localized("settings.minimumProgressInterval"), value: binding(\.progressMinIntervalMilliseconds), in: 0 ... 60_000, step: StepperStep.duration(in: 0 ... 60_000)) { value in
                Text(Formatting.duration(
                    .milliseconds(Int64(value)),
                    allowedUnits: [.milliseconds], width: .abbreviated,
                ))
            }
            .disabledIfForced(StdKitExecutionPreferences.Key.progressMinIntervalMillisecondsName)
        }
        valueRow(
            "settings.minimumProgressByteDelta",
            Formatting.byteCount(UInt64(max(0, execution.progressMinBytesDelta))),
            id: "progress.byteDelta",
        ) {
            SettingsByteCountRow(#localized("settings.minimumProgressByteDelta"), bytes: progressMinBytesDelta, isForced: isForced(StdKitExecutionPreferences.Key.progressMinBytesDeltaName))
        }
        valueRow(
            "settings.throughputSampleWindow", quantity(execution.throughputSampleWindow, "settings.unit.samples"),
            id: "progress.sampleWindow",
        ) {
            StepperValueRow(#localized("settings.throughputSampleWindow"), value: binding(\.throughputSampleWindow), in: 2 ... 1_000, step: StepperStep.count(in: 2 ... 1_000)) {
                Text(verbatim: quantity($0, "settings.unit.samples"))
            }
            .disabledIfForced(StdKitExecutionPreferences.Key.throughputSampleWindowName)
        }
        valueRow(
            "settings.maximumThroughputSamples", quantity(execution.throughputMaxSamples, "settings.unit.samples"),
            id: "progress.maxSamples",
        ) {
            StepperValueRow(#localized("settings.maximumThroughputSamples"), value: binding(\.throughputMaxSamples), in: 10 ... 10_000, step: StepperStep.count(in: 10 ... 10_000)) {
                Text(verbatim: quantity($0, "settings.unit.samples"))
            }
            .disabledIfForced(StdKitExecutionPreferences.Key.throughputMaxSamplesName)
        }
    }

    @ContentBuilder
    private var extensionsContent: some View {
        valueRow(
            "settings.maximumConcurrentProviderLoads",
            quantity(execution.maxConcurrentProviderLoads, "settings.unit.loads"),
            id: "extensions.providerLoads",
        ) {
            StepperValueRow(#localized("settings.maximumConcurrentProviderLoads"), value: binding(\.maxConcurrentProviderLoads), in: 1 ... 256, step: StepperStep.count(in: 1 ... 256)) {
                Text(verbatim: quantity($0, "settings.unit.loads"))
            }
            .disabledIfForced(StdKitExecutionPreferences.Key.maxConcurrentProviderLoadsName)
        }
        valueRow(
            "settings.requestValidity",
            Formatting.durationMinutes(
                Int((execution.providerRequestMaxAge / 60).rounded()),
            ),
            id: "extensions.requestValidity",
        ) {
            StepperValueRow(
                #localized("settings.requestValidity"),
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
            "settings.maximumCachedArchiveSize",
            Formatting.byteCount(execution.providerMaxCachedArchiveSize),
            id: "extensions.cachedArchiveSize",
        ) {
            SettingsByteCountRow(#localized("settings.maximumCachedArchiveSize"), bytes: binding(\.providerMaxCachedArchiveSize))
                .disabledIfForced(StdKitExecutionPreferences.Key.providerMaxCachedArchiveSizeName)
        }
    }

    private func valueRow(
        _ key: String, _ value: String, id: String, @ContentBuilder control: () -> some View,
    ) -> some View {
        SettingsPaidControl(
            isPaid: hasPaidAccess,
            label: plainValueLabel(#localized(key)),
            value: value,
            identifier: "settings.engine.\(id)",
        ) {
            control()
        }
    }

    private func byteRow(
        _ key: String, _ path: ReferenceWritableKeyPath<StdKitExecutionPreferences.Projection, UInt64>,
        _ preferenceKey: String,
    ) -> some View {
        let identifier = switch preferenceKey {
        case StdKitExecutionPreferences.Key.workerStackBytesName:
            "memory.stackSize"

        case StdKitExecutionPreferences.Key.workspaceInitialBytesName:
            "memory.workspaceInitialSize"

        default:
            "memory.bytes"
        }
        return valueRow(key, Formatting.byteCount(execution[keyPath: path]), id: identifier) {
            SettingsByteCountRow(
                #localized(key),
                bytes: binding(path),
                isForced: isForced(preferenceKey),
            )
        }
    }

    private func unlimitedByteRow(
        _ key: String, _ path: ReferenceWritableKeyPath<StdKitExecutionPreferences.Projection, UInt64>,
        _ preferenceKey: String,
    ) -> some View {
        valueRow(
            key,
            execution[keyPath: path] == 0
                ? #localized("settings.unlimited")
                : Formatting.byteCount(execution[keyPath: path]),
            id: key == "settings.maximumOutputAllocation"
                ? "memory.maxOutputAllocation" : "memory.maxArchiveInput",
        ) {
            SettingsByteCountRow(
                #localized(key),
                bytes: binding(path),
                isForced: isForced(preferenceKey),
                zeroMeaning: Text(#localized("settings.unlimited")),
            )
        }
    }

    private func plainValueLabel(_ template: String) -> String {
        guard let specifier = template.firstIndex(of: "%") else { return template }

        var label = template[..<specifier]
        while let last = label.last, last == ":" || last == "：" || last.isWhitespace {
            label = label.dropLast()
        }
        return String(label)
    }

    private func quantity(_ value: Int, _ unitKey: String) -> String {
        Formatting.quantity(value, #localized(unitKey))
    }

    private func isForced(_ key: String) -> Bool { model.settings.isForced(key, in: .shared) }

    private func providerName(_ value: UInt64) -> String {
        let key =
            switch value {
            case 2:
                "settings.provider.offprem"

            default:
                "settings.provider.onprem"
            }
        return #localized(key)
    }

    private func restore(_ group: EngineGroup) {
        let defaults = StdKitExecutionPreferences()
        switch group {
        case .scheduling:
            execution.workerCount = defaults.workerCount
            execution.parallelEntryReads = defaults.parallelEntryReads
            execution.entryReadConcurrency = defaults.entryReadConcurrency

        case .memory:
            execution.workerStackBytes = defaults.workerStackBytes
            execution.workspaceInitialBytes = defaults.workspaceInitialBytes
            execution.workspaceMaxGrowthRounds = defaults.workspaceMaxGrowthRounds
            execution.maxOutputAllocation = defaults.maxOutputAllocation
            execution.maxArchiveInputBytes = defaults.maxArchiveInputBytes

        case .transport:
            execution.transport = defaults.transport
            execution.deliveryMode = defaults.deliveryMode

        case .capabilities:
            execution.resourceCapabilities = defaults.resourceCapabilities
            execution.provider = defaults.provider

        case .progress:
            execution.progressMinIntervalMilliseconds = defaults.progressMinIntervalMilliseconds
            execution.progressMinBytesDelta = defaults.progressMinBytesDelta
            execution.throughputSampleWindow = defaults.throughputSampleWindow
            execution.throughputMaxSamples = defaults.throughputMaxSamples

        case .extensions:
            StdKitExecutionPreferences.restoreProviderRuntimeDefaults()
        }
    }

    private var progressMinBytesDelta: Binding<UInt64> {
        let bytes = binding(\.progressMinBytesDelta)
        return Binding(
            get: { UInt64(max(0, bytes.wrappedValue)) },
            set: { bytes.wrappedValue = Int(clamping: $0) },
        )
    }
}

private enum EngineGroup: String, CaseIterable, Hashable {
    case scheduling = "scheduling", memory = "memory", transport = "transport", capabilities = "capabilities", progress = "progress", extensions = "extensions"

    var titleKey: String {
        switch self {
        case .scheduling:
            "settings.engine.scheduling"

        case .memory:
            "settings.engine.memory"

        case .transport:
            "settings.transport"

        case .capabilities:
            "settings.resourceCapabilities"

        case .progress:
            "settings.progress"

        case .extensions:
            "settings.extensionRuntime"
        }
    }

    var keys: [(name: String, optionKey: String)] {
        switch self {
        case .scheduling:
            [
                (StdKitExecutionPreferences.Key.workerCountName, "settings.workers"),
                (StdKitExecutionPreferences.Key.parallelEntryReadsName, "settings.parallelEntryReads"),
                (StdKitExecutionPreferences.Key.entryReadConcurrencyName, "settings.entryReadConcurrency"),
            ]

        case .memory:
            [
                (StdKitExecutionPreferences.Key.workerStackBytesName, "settings.workerStackSize"),
                (StdKitExecutionPreferences.Key.workspaceInitialBytesName, "settings.workspaceInitialSize"),
                (StdKitExecutionPreferences.Key.workspaceMaxGrowthRoundsName, "settings.workspaceGrowthRounds"),
                (StdKitExecutionPreferences.Key.maxOutputAllocationName, "settings.maximumOutputAllocation"),
                (StdKitExecutionPreferences.Key.maxArchiveInputBytesName, "settings.maximumArchiveInputSize"),
            ]

        case .transport:
            [
                (StdKitExecutionPreferences.Key.transportName, "settings.transport"),
                (StdKitExecutionPreferences.Key.deliveryModeName, "settings.deliveryMode"),
            ]

        case .capabilities:
            [
                (StdKitExecutionPreferences.Key.resourceCapabilitiesName, "settings.resourceCapabilities"),
                (StdKitExecutionPreferences.Key.providerName, "settings.provider"),
            ]

        case .progress:
            [
                (StdKitExecutionPreferences.Key.progressMinIntervalMillisecondsName, "settings.minimumProgressInterval"),
                (StdKitExecutionPreferences.Key.progressMinBytesDeltaName, "settings.minimumProgressByteDelta"),
                (StdKitExecutionPreferences.Key.throughputSampleWindowName, "settings.throughputSampleWindow"),
                (StdKitExecutionPreferences.Key.throughputMaxSamplesName, "settings.maximumThroughputSamples"),
            ]

        case .extensions:
            [
                (StdKitExecutionPreferences.Key.maxConcurrentProviderLoadsName, "settings.maximumConcurrentProviderLoads"),
                (StdKitExecutionPreferences.Key.providerRequestMaxAgeName, "settings.requestValidity"),
                (StdKitExecutionPreferences.Key.providerMaxCachedArchiveSizeName, "settings.maximumCachedArchiveSize"),
            ]
        }
    }

    var keyNames: [String] {
        if self == .extensions {
            StdKitExecutionPreferences.providerRuntimeKeyNames
        } else {
            keys.map(\.name)
        }
    }

    var section: SettingsSection {
        SettingsSection(
            pane: .engine,
            key: titleKey,
            optionKeys: keys.map(\.optionKey),
            keywords: keywords,
            keyNames: keyNames,
            domain: .shared,
        )
    }

    var keywords: [String] {
        switch self {
        case .scheduling:
            ["workers", "stack", "parallel", "concurrency"]

        case .memory:
            ["workspace", "output", "allocation", "input"]

        case .transport:
            ["transport", "session", "streaming", "stream", "envelope", "delivery"]

        case .capabilities:
            ["capabilities", "provider", "onprem", "offprem"]

        case .progress:
            ["interval", "delta", "throughput", "window", "samples"]

        case .extensions:
            ["extension", "runtime", "provider", "cache"]
        }
    }
}

enum EngineSections {
    static let all: [SettingsSection] = EngineGroup.allCases.map(\.section)
}
