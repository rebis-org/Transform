public import Backend
public import Design
public import Foundation
public import Observation
public import Shared
import Macros
import Substrate

@Observable
@MainActor
public final class OperationModel {
    public let kind: OperationKind
    public private(set) var state: OperationState

    public let settings: AppSettingsModel

    private let taskCenter: TaskCenter
    private let panel: PanelClient
    private let probe: ArchiveProbe
    private let folderAccess: FolderAccessClient
    private let volumeCapacity: VolumeCapacityClient
    private let uuid: UUIDClient
    private let registry = TaskRegistry<RegistryKey>()

    @ObservationIgnored private var observedSettingsRules: [Exclusions.Rule] = []
    @ObservationIgnored private var rulesObservation: ModelObservation?
    @ObservationIgnored private var probeGeneration: UInt64 = 0
    @ObservationIgnored private var capacityGeneration: UInt64 = 0

    public var onRequest: ((OperationRequest) -> Void)?
    public var onDismissRequest: (() -> Void)?
    public var onDeclared: ((TaskID) -> Void)?
    public var onBlocked: ((OperationTransition.RunBlocker) -> Void)?

    public enum RegistryKey: Sendable {
        case panel
        case destinationPanel
        case capacity
        case destinationProbe
        case folderAccess
        case sourceProbe
    }

    public init(
        kind: OperationKind,
        capabilities: Capabilities = Capabilities(formats: []),
        settings: AppSettingsModel,
        taskCenter: TaskCenter,
        panel: PanelClient = .liveValue,
        mods: ModsClient = .disabled,
        folderAccess: FolderAccessClient = .liveValue,
        volumeCapacity: VolumeCapacityClient = .liveValue,
        probe: ArchiveProbe = .unknown,
        uuid: UUIDClient = .liveValue,
    ) {
        self.kind = kind
        self.settings = settings
        self.taskCenter = taskCenter
        self.panel = panel
        self.folderAccess = folderAccess
        self.volumeCapacity = volumeCapacity
        self.probe = probe
        self.uuid = uuid

        var base = ArchiveOperationOptions(inputs: .init(settings))
        base.additionalExclusions += mods.rules()
        let resolution = Self.resolution(kind: kind, settings: settings, base: base)
        state = OperationState(capabilities: capabilities, options: resolution.options)
        state.configurationID = resolution.selection.configurationID
        state.format = resolution.format
        observedSettingsRules = settings.exclusion.effectiveRules
        rulesObservation = observeModel { [weak self] in
            guard let self else { return }

            let rules = self.settings.exclusion.effectiveRules
            guard rules != observedSettingsRules else { return }

            observedSettingsRules = rules
            FireAndForget.onMain { [weak self] in self?.settingsRulesDidChange() }
        }
    }

    private static func resolution(
        kind: OperationKind,
        settings: AppSettingsModel,
        base: ArchiveOperationOptions,
    ) -> OperationResolution {
        guard let workspace = settings.presetWorkspace(for: kind.form.presets) else {
            return OperationResolution(selection: .custom, format: nil, options: base)
        }

        return workspace.resolution(base: base, defaultFormat: kind.defaultFormat)
    }

    private func settingsRulesDidChange() {
        guard kind == .unarchive else { return }

        probeEncryption()
    }

    public var task: TaskProgressSnapshot? {
        guard let pending = state.pending else { return nil }

        return taskCenter.tasks[id: pending.id] ?? pending
    }

    public var isRunning: Bool {
        task?.phase == .running
    }

    public var activeTaskID: TaskID? {
        task?.id
    }

    public var isSuspendable: Bool {
        task?.isSuspendable == true
    }

    public var kindDescriptor: OperationKind.Descriptor {
        OperationFormatting.descriptor(for: kind)
    }

    public var gateNotice: OperationNotice? {
        OperationTransition.gateNotice(kind, state)
    }

    public var canChooseDestination: Bool {
        !state.sources.isEmpty && gateNotice == nil
    }

    public var canRun: Bool {
        !isRunning
            && !state.starting
            && task?.phase != .pending
            && state.format != nil
            && canChooseDestination
            && state.destination != nil
    }

    public var requiresPassword: Bool {
        OperationTransition.requiresPassword(state)
    }

    public var offersSubset: Bool {
        OperationTransition.offersSubset(state)
    }

    public var inheritedRuleCount: Int {
        settings.exclusion.effectiveRules.count
    }

    public var showsPassword: Bool {
        guard format?.supportsPassword == true else { return false }

        return OperationTransition.showsPassword(state)
    }

    public var options: ArchiveOperationOptions {
        get { state.options }
        set {
            guard !state.starting else { return }

            let previousExclusions = state.options.additionalExclusions
            state.options = newValue
            if kind == .unarchive, previousExclusions != newValue.additionalExclusions {
                probeEncryption()
            }
            if let id = state.configurationID,
               presetWorkspace?.kind(of: id) == .prefab,
               presetWorkspace?.matches(id: id, options: newValue, format: state.format) == false {
                state.configurationID = nil
            }
        }
    }

    public var selectedPresetID: UUID? {
        state.configurationID
    }

    var configurations: [PresetSummary] {
        presetWorkspace?.configurations ?? []
    }

    public var isConfigurationLocked: Bool {
        state.configurationID.flatMap { presetWorkspace?.kind(of: $0) } == .preset
    }

    private var presetWorkspace: any PresetWorkspace? {
        settings.presetWorkspace(for: kind.form.presets)
    }

    public func selectPreset(_ id: UUID) {
        guard !state.starting,
              let resolution = presetWorkspace?.select(id, base: state.options)
        else { return }

        state.configurationID = resolution.selection.configurationID
        state.options = resolution.options
        state.format = resolution.format
        if kind == .unarchive {
            probeEncryption()
        }
    }

    public func clearConfigurationSelection() {
        state.configurationID = nil
    }

    public func saveCurrentPreset(named name: String, kind configurationKind: ConfigurationKind = .prefab) {
        guard let savedID = presetWorkspace?.save(
            name: name,
            kind: configurationKind,
            options: state.options,
            format: state.format,
            execution: selectedExecutionPreferences,
        ) else { return }

        state.configurationID = savedID
    }

    public var capabilities: Capabilities {
        state.capabilities
    }

    public func updateCapabilities(_ matrix: Capabilities) {
        OperationTransition.updateCapabilities(matrix, kind: kind, &state)
    }

    public func chooseSources() {
        let choose = kind.detectsFormat ? panel.chooseArchive : panel.chooseSources
        registry.spawn(.panel, priority: .userInitiated) { [weak self] in
            let urls = await (try? choose()) ?? []
            await self?.setSources(urls)
        }
    }

    public func setSources(_ urls: [URL]) {
        guard !urls.isEmpty, !isRunning, !state.starting else { return }

        OperationTransition.setSources(urls, kind: kind, &state)
        probeEncryption()
    }

    public func chooseDestination() {
        presentDestinationPanel { [weak self] url in
            self?.setDestination(url)
        }
    }

    private func presentDestinationPanel(then finish: @escaping @MainActor @Sendable (URL?) -> Void) {
        let ext = destinationExtension
        if let name = suggestedDestinationName {
            let choose = panel.chooseDestination
            registry.spawn(.destinationPanel, priority: .userInitiated) {
                let url = try? await choose(name, ext)
                await finish(url)
            }
        } else {
            let choose = panel.chooseFolder
            registry.spawn(.destinationPanel, priority: .userInitiated) {
                let url = try? await choose()
                await finish(url)
            }
        }
    }

    public func setDestination(_ url: URL?) {
        let url = fileDestination(from: url)
        OperationTransition.setDestination(url, &state)
        guard let url, kind == .unarchive else { return }

        reportCapacity(url)
    }

    private func requestDestinationThenRun(_ url: URL?) {
        OperationTransition.requestDestinationThenRun(fileDestination(from: url), kind: kind, &state)
        guard let url else { return }

        if kind == .unarchive {
            reportCapacity(url)
        }
        run()
    }

    public func dismiss() {
        onDismissRequest?()
    }

    private func requestFolderAccessThenRun(_ directory: URL) {
        let ensureAccess = folderAccess.ensureAccess
        let isWritable = folderAccess.isWritable
        let refusal = OperationError(
            title: #localized("error.folderAccessRequired"),
            message: #localized("operation.unarchive.folderAccessRequired"),
        )
        registry.spawn(.folderAccess, priority: .userInitiated) { [weak self] in
            guard await ensureAccess(directory), isWritable(directory) else {
                await self?.presentError(refusal)
                return
            }

            await self?.run()
        }
    }

    public func rememberSelection() {
        let selection = state.configurationID.map(OperationSelection.configuration) ?? .custom
        presetWorkspace?.remember(
            selection: selection,
            options: state.options,
            format: state.format,
            execution: selectedExecutionPreferences,
        )
    }

    public func dismissError() {
        OperationTransition.dismissError(&state)
    }

    public func applyTaskSnapshot(_ snapshot: consuming TaskProgressSnapshot) {
        OperationTransition.applyTaskSnapshot(snapshot, kind: kind, &state)
    }

    public func run() {
        guard !isRunning, task?.phase != .pending, !state.starting else { return }

        switch OperationTransition.runBlocker(kind, state) {
        case let blocker?:
            onBlocked?(blocker)
            switch blocker {
            case .missingSource:
                noticeForMissingSource()

            case .gate:
                state.notice = gateNotice

            case .needsDestination:
                presentDestinationPanel { [weak self] url in
                    self?.requestDestinationThenRun(url)
                }
            }
            return

        case nil:
            break
        }

        guard let destination = state.destination, let format = state.format else {
            noticeForMissingSource()
            return
        }

        OperationTransition.beginRun(&state)
        registry.spawn(.destinationProbe, priority: .userInitiated) { [weak self, destination, format] in
            let writeDirectory = WriteScope.directory(for: destination)
            let writable = self?.folderAccess.isWritable(writeDirectory) ?? false
            await self?.continueRun(
                destination: destination,
                format: format,
                writeDirectory: writeDirectory,
                isWritable: writable,
            )
        }
    }

    private func continueRun(
        destination: URL,
        format: Format,
        writeDirectory: URL,
        isWritable: Bool,
    ) {
        OperationTransition.endRun(&state)

        guard isWritable else {
            onBlocked?(.gate)
            requestFolderAccessThenRun(writeDirectory)
            return
        }

        state.options.effectiveRules = settings.exclusion.effectiveRules

        let operation = ArchiveOperation(
            kind: kind,
            format: format,
            sources: state.sources,
            destination: destination,
            options: state.options,
            execution: Execution.from(selectedExecutionPreferences),
        )

        let descriptor = OperationFormatting.descriptor(for: kind)
        let taskID = TaskID(uuid.generate())
        let title = "\(descriptor.verb) \(format.rawValue)"
        let detail = state.sources.map(\.lastPathComponent).joined(separator: ", ")
        state.pending = TaskProgressSnapshot(
            id: taskID,
            title: title,
            phase: .pending,
            detail: detail,
            operation: operation,
        )
        OperationTransition.noteRunRequested(&state)

        onRequest?(.run(TaskRecord(
            id: taskID,
            title: title,
            operation: operation,
            detail: detail,
        )))
        onDeclared?(taskID)
    }

    public func suspend() {
        guard isSuspendable, let id = activeTaskID else { return }

        onRequest?(.suspend(id))
    }

    public func cancel() {
        guard let id = activeTaskID else { return }

        onRequest?(.cancel(id))
    }

    private func noticeForMissingSource() {
        state.notice = .missingSource(kind)
    }

    public func presentError(_ error: OperationError) {
        OperationTransition.presentError(error, &state)
    }

    private func probeEncryption() {
        probeGeneration &+= 1
        state.encryption = nil
        guard kind == .unarchive,
              let source = state.sources.first,
              let format = state.format,
              format.supportsPassword
        else { return }

        let rules = liveExclusionRules
        let generation = probeGeneration
        let probe = probe
        registry.spawn(.sourceProbe, priority: .utility) { [weak self] in
            let answer = probe.probe(format, source, rules)
            await self?.applyEncryption(
                answer,
                for: source,
                format: format,
                rules: rules,
                generation: generation,
            )
        }
    }

    private var liveExclusionRules: [Exclusions.Rule] {
        settings.exclusion.effectiveRules + state.options.additionalExclusions
    }

    private func applyEncryption(
        _ encryption: ArchiveEncryption?,
        for source: URL,
        format: Format,
        rules: [Exclusions.Rule],
        generation: UInt64,
    ) {
        guard generation == probeGeneration,
              state.sources.first == source,
              state.format == format,
              liveExclusionRules == rules
        else { return }

        state.encryption = encryption
    }

    private func reportCapacity(_ url: URL) {
        capacityGeneration &+= 1
        let generation = capacityGeneration
        let capacity = volumeCapacity.capacity
        registry.spawn(.capacity, priority: .utility) { [weak self] in
            let answer = capacity(url)
            await self?.applyCapacity(answer, destination: url, generation: generation)
        }
    }

    private func applyCapacity(_ capacity: VolumeCapacity, destination: URL, generation: UInt64) {
        guard generation == capacityGeneration, state.destination == destination else { return }

        OperationTransition.setCapacity(capacity, &state)
    }

    private func fileDestination(from url: URL?) -> URL? {
        guard let url, WriteScope.isDirectory(url), let name = suggestedDestinationName else { return url }

        var file = url.appending(path: name, directoryHint: .notDirectory)
        let ext = destinationExtension
        if !ext.isEmpty {
            file.appendPathExtension(ext)
        }
        return file
    }

    var suggestedDestinationName: String? {
        let source = state.sources.first
        let stripped = source.map { $0.deletingPathExtension().lastPathComponent }
        let naming = settings.finderExtension.archiveNameFormat
        return switch kind.form.naming {
        case .archive:
            naming.name(stripped ?? #localized("sheet.archive"))

        case .compress:
            naming.name(source?.lastPathComponent ?? #localized("sheet.archive"))

        case .decompress:
            stripped ?? #localized("operation.decompress.destinationPlaceholder")

        case .directory:
            nil
        }
    }

    private var destinationExtension: String {
        switch kind.form.naming {
        case .archive, .compress:
            format?.preferredExtension ?? "archive"

        case .decompress, .directory:
            ""
        }
    }

    public var format: Format? {
        get { state.format }
        set {
            guard !state.starting else { return }

            let previous = state.format
            state.format = newValue
            if let id = state.configurationID,
               presetWorkspace?.kind(of: id) == .prefab,
               presetWorkspace?.format(of: id) != newValue {
                state.configurationID = nil
            }
            if kind == .unarchive, previous != newValue {
                probeEncryption()
            }
        }
    }

    private var selectedExecutionPreferences: StdKitExecutionPreferences {
        guard kind.form.presets == .extract,
              let selectedPresetID,
              let preset = settings.extractPresets.first(where: { $0.id == selectedPresetID })
        else { return settings.execution.value }

        return OperationPresetProjection.execution(for: preset, base: settings.execution.value)
    }
}

extension OperationModel: Identifiable {
    public var id: ObjectIdentifier {
        ObjectIdentifier(self)
    }
}

extension OperationModel: ErrorPresenting {
    public var presentedError: OperationError? {
        state.errors.current
    }
}

extension AppSettingsModel {
    fileprivate func presetWorkspace(for presets: OperationForm.Presets) -> (any PresetWorkspace)? {
        switch presets {
        case .archive:
            archivePresetWorkspace

        case .compress:
            compressPresetWorkspace

        case .extract:
            extractPresetWorkspace

        case .absent:
            nil
        }
    }
}
