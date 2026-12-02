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
public protocol PresetWorkspaceProviding {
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
public struct PresetWorkspace<Projection: PresetProjection>: PresetWorkspaceProviding {
    public let storage: PresetStorage<Projection.Preset, Projection.Memory>

    public let pinnedDefaultID: UUID?

    public var configurations: [PresetSummary] {
        storage.presets.map { PresetSummary(id: $0.id, name: $0.name, kind: $0.kind) }
    }

    public func kind(of id: UUID) -> ConfigurationKind? {
        storage.presets.first { $0.id == id }?.kind
    }

    public func format(of id: UUID) -> Format? {
        storage.presets.first { $0.id == id }.flatMap(Projection.format(of:))
    }

    public func matches(id: UUID, options: ArchiveOperationOptions, format: Format?) -> Bool? {
        guard let preset = storage.presets.first(where: { $0.id == id }) else { return nil }

        return Projection.matches(preset, options: options, format: format)
    }

    public func resolution(base: ArchiveOperationOptions, defaultFormat: Format?) -> OperationResolution {
        Projection.resolution(
            storage.memory,
            configurations: storage.presets,
            explicitDefaultID: pinnedDefaultID,
            base: base,
            defaultFormat: defaultFormat ?? .zip,
        )
    }

    public func select(_ id: UUID, base: ArchiveOperationOptions) -> OperationResolution? {
        guard let preset = storage.presets.first(where: { $0.id == id }) else { return nil }

        return OperationResolution(
            selection: .configuration(id),
            format: Projection.format(of: preset),
            options: Projection.applying(preset, to: base),
        )
    }

    public func save(
        name: String,
        kind: ConfigurationKind,
        options: ArchiveOperationOptions,
        format: Format?,
        execution: StdKitExecutionPreferences,
    ) -> UUID? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var preset = Projection.snapshot(
            options,
            format: format ?? .zip,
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
        format: Format?,
        execution: StdKitExecutionPreferences,
    ) {
        let parameters = Projection.snapshot(
            options,
            format: format ?? .zip,
            execution: execution,
            reusing: storage.memory.parameters,
        )
        storage.remember(selection: selection, parameters: parameters)
    }
}

public typealias ArchivePresetWorkspace = PresetWorkspace<ArchivePresetProjection>
public typealias ExtractPresetWorkspace = PresetWorkspace<ExtractPresetProjection>

@MemberwiseEquatable
@MemberwiseInit
public struct PresetSummary: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let kind: ConfigurationKind
}
