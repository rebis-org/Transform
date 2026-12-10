public import Backend
public import Foundation
import Macros

@MainActor
@MemberwiseInit(access: "package")
public struct PresetStorage<Preset: OperationPreset, Memory: OperationSheetMemory>
    where Memory.Parameter == Preset {
    private let readPresets: () -> [Preset]
    private let writePresets: ([Preset]) -> Void
    private let readMemory: () -> Memory
    private let writeMemory: (Memory) -> Void

    public var presets: [Preset] {
        readPresets()
    }

    public var defaultPreset: Preset? {
        presets.first(where: \.isDefault)
    }

    package var memory: Memory {
        readMemory()
    }

    public func save(_ presets: [Preset]) {
        let normalized = presets.isEmpty ? [] : PresetCollection.normalized(presets)
        writePresets(normalized)

        var memory = readMemory()
        if let id = memory.selection.configurationID, !normalized.contains(where: { $0.id == id }) {
            memory.selection = .custom
            writeMemory(memory)
        }
    }

    public func append(_ preset: Preset) {
        writePresets(PresetCollection.normalized(presets + [preset]))

        var memory = readMemory()
        memory.selection = .configuration(preset.id)
        writeMemory(memory)
    }

    public func replace(_ preset: Preset) {
        save(presets.map { $0.id == preset.id ? preset : $0 })
    }

    public func remove(_ id: UUID) {
        save(presets.filter { $0.id != id })
    }

    public func makeDefault(_ id: UUID) {
        save(presets.map { preset in
            var preset = preset
            preset.isDefault = preset.id == id
            return preset
        })
    }

    public func move(_ id: UUID, by offset: Int) {
        var values = presets
        guard let index = values.firstIndex(where: { $0.id == id }) else { return }

        let destination = index + offset
        guard values.indices.contains(destination) else { return }

        values.swapAt(index, destination)
        save(values)
    }

    func remember(selection: OperationSelection, parameters: Preset?) {
        var memory = readMemory()
        memory.selection = selection
        if selection == .custom {
            memory.parameters = parameters ?? memory.parameters
        }
        writeMemory(memory)
    }
}

@MainActor
public protocol PresetWorkspace {
    var configurations: [PresetSummary] { get }

    func kind(of id: UUID) -> ConfigurationKind?
    func format(of id: UUID) -> Format?
    func matches(id: UUID, options: ArchiveOperationOptions, format: Format?) -> Bool?
    func resolution(base: ArchiveOperationOptions, defaultFormat: Format?) -> OperationResolution
    func select(_ id: UUID, base: ArchiveOperationOptions) -> OperationResolution?
    func save(
        name: String,
        kind: ConfigurationKind,
        options: ArchiveOperationOptions,
        format: Format?,
        execution: StdKitExecutionPreferences,
    ) -> UUID?
    func remember(
        selection: OperationSelection,
        options: ArchiveOperationOptions,
        format: Format?,
        execution: StdKitExecutionPreferences,
    )
}

@MainActor
@MemberwiseInit(access: "package")
public struct ArchivePresetWorkspace: PresetWorkspace {
    public let storage: PresetStorage<ArchivePreset, ArchiveSheetMemory>

    public let pinnedDefaultID: UUID?

    public var configurations: [PresetSummary] {
        storage.presets.map { PresetSummary(id: $0.id, name: $0.name, kind: $0.kind) }
    }

    public func kind(of id: UUID) -> ConfigurationKind? {
        storage.presets.first { $0.id == id }?.kind
    }

    public func format(of id: UUID) -> Format? {
        storage.presets.first { $0.id == id }?.format
    }

    public func matches(id: UUID, options: ArchiveOperationOptions, format: Format?) -> Bool? {
        guard let preset = storage.presets.first(where: { $0.id == id }) else { return nil }

        return OperationPresetProjection.matches(preset, options: options, format: format)
    }

    public func resolution(base: ArchiveOperationOptions, defaultFormat: Format?) -> OperationResolution {
        OperationPresetProjection.resolution(
            storage.memory,
            configurations: storage.presets,
            explicitDefaultID: pinnedDefaultID,
            base: base,
            defaultFormat: defaultFormat ?? .zip,
        )
    }

    public func select(_ id: UUID, base: ArchiveOperationOptions) -> OperationResolution? {
        guard let preset = storage.presets.first(where: { $0.id == id }) else { return nil }

        var options = base
        OperationPresetProjection.apply(preset, to: &options)
        return OperationResolution(selection: .configuration(id), format: preset.format, options: options)
    }

    public func save(
        name: String,
        kind: ConfigurationKind,
        options: ArchiveOperationOptions,
        format: Format?,
        execution _: StdKitExecutionPreferences,
    ) -> UUID? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var preset = OperationPresetProjection.snapshot(
            options,
            format: format ?? .zip,
            reusing: nil,
        )
        preset.name = trimmed
        preset.kind = kind
        storage.append(preset)
        return preset.id
    }

    public func remember(
        selection: OperationSelection,
        options: ArchiveOperationOptions,
        format: Format?,
        execution _: StdKitExecutionPreferences,
    ) {
        let parameters = OperationPresetProjection.snapshot(
            options,
            format: format ?? .zip,
            reusing: storage.memory.parameters,
        )
        storage.remember(selection: selection, parameters: parameters)
    }
}

@MainActor
@MemberwiseInit(access: "package")
public struct ExtractPresetWorkspace: PresetWorkspace {
    public let storage: PresetStorage<ExtractPreset, ExtractSheetMemory>

    public let pinnedDefaultID: UUID?

    public var configurations: [PresetSummary] {
        storage.presets.map { PresetSummary(id: $0.id, name: $0.name, kind: $0.kind) }
    }

    public func kind(of id: UUID) -> ConfigurationKind? {
        storage.presets.first { $0.id == id }?.kind
    }

    public func format(of _: UUID) -> Format? {
        nil
    }

    public func matches(id: UUID, options: ArchiveOperationOptions, format _: Format?) -> Bool? {
        guard let preset = storage.presets.first(where: { $0.id == id }) else { return nil }

        return OperationPresetProjection.matches(preset, options: options)
    }

    public func resolution(base: ArchiveOperationOptions, defaultFormat _: Format?) -> OperationResolution {
        OperationPresetProjection.resolution(
            storage.memory,
            configurations: storage.presets,
            explicitDefaultID: pinnedDefaultID,
            base: base,
        )
    }

    public func select(_ id: UUID, base: ArchiveOperationOptions) -> OperationResolution? {
        guard let preset = storage.presets.first(where: { $0.id == id }) else { return nil }

        var options = base
        OperationPresetProjection.apply(preset, to: &options)
        options.zipExtraction.stripComponents = 0
        options.tarExtraction.stripComponents = 0
        return OperationResolution(selection: .configuration(id), format: nil, options: options)
    }

    public func save(
        name: String,
        kind: ConfigurationKind,
        options: ArchiveOperationOptions,
        format _: Format?,
        execution: StdKitExecutionPreferences,
    ) -> UUID? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var preset = OperationPresetProjection.snapshot(
            options,
            execution: execution,
            reusing: nil,
        )
        preset.name = trimmed
        preset.kind = kind
        storage.append(preset)
        return preset.id
    }

    public func remember(
        selection: OperationSelection,
        options: ArchiveOperationOptions,
        format _: Format?,
        execution: StdKitExecutionPreferences,
    ) {
        let parameters = OperationPresetProjection.snapshot(
            options,
            execution: execution,
            reusing: storage.memory.parameters,
        )
        storage.remember(selection: selection, parameters: parameters)
    }
}

@MemberwiseEquatable
@MemberwiseInit
public struct PresetSummary: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let kind: ConfigurationKind
}
