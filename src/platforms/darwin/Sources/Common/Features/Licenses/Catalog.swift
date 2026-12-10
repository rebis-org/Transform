public import Observation
public import Shared
import Backend
import Design
import Foundation
import Macros
import Substrate

struct CatalogParser {
    enum ParsingError: Error {
        case invalidDocument
    }

    func parse(data: Data) throws(ParsingError) -> LicenseBundle {
        let document: CatalogDocument
        do {
            document = try JSONDecoder().decode(CatalogDocument.self, from: data)
        } catch {
            throw ParsingError.invalidDocument
        }

        let texts = document.properties.reduce(into: [String: String]()) { table, property in
            table[property.name] = property.value
        }
        var seen = Set<String>()
        let components = document.components.compactMap { Self.map($0, texts: texts) }
            .filter { seen.insert($0.id).inserted }

        return LicenseBundle(
            version: document.version ?? 1,
            serialNumber: document.serialNumber ?? "",
            components: components,
        )
    }

    private static func map(_ component: CatalogComponent, texts: [String: String]) -> LicenseComponent? {
        guard let name = component.name, let version = component.version else { return nil }

        let expression = component.properties.first { $0.name == "license:expression" }?.value

        return LicenseComponent(
            id: component.bomRef ?? name,
            type: component.type ?? "library",
            scope: component.scope ?? "required",
            name: name,
            version: version,
            publisher: component.supplier?.name ?? "",
            repositoryURL: component.externalReferences.first?.url,
            licenseExpression: expression,
            licenses: component.licenses.compactMap(\.license).map { license in
                let identifier = license.id ?? license.name ?? ""

                return LicenseComponent.LicenseText(
                    id: identifier,
                    name: license.name ?? identifier,
                    text: license.bomRef.flatMap { texts[$0] } ?? "",
                )
            },
        )
    }
}

private struct CatalogProperty: Decodable {
    let name: String
    let value: String
}

private struct CatalogSupplier: Decodable {
    let name: String?
}

private struct CatalogReference: Decodable {
    let url: String?
}

private struct CatalogLicense: Decodable {
    let bomRef: String?
    let id: String?
    let name: String?

    private enum CodingKeys: String, CodingKey {
        case bomRef = "bom-ref"
        case id = "id"
        case name = "name"
    }
}

private struct CatalogChoice: Decodable {
    let license: CatalogLicense?
}

private struct CatalogComponent: Decodable {
    let bomRef: String?
    let type: String?
    let scope: String?
    let name: String?
    let version: String?
    let supplier: CatalogSupplier?
    let externalReferences: [CatalogReference]
    let properties: [CatalogProperty]
    let licenses: [CatalogChoice]

    private enum CodingKeys: String, CodingKey {
        case bomRef = "bom-ref"
        case type = "type"
        case scope = "scope"
        case name = "name"
        case version = "version"
        case supplier = "supplier"
        case externalReferences = "externalReferences"
        case properties = "properties"
        case licenses = "licenses"
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        bomRef = try container.decodeIfPresent(String.self, forKey: .bomRef)
        type = try container.decodeIfPresent(String.self, forKey: .type)
        scope = try container.decodeIfPresent(String.self, forKey: .scope)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        version = try container.decodeIfPresent(String.self, forKey: .version)
        supplier = try container.decodeIfPresent(CatalogSupplier.self, forKey: .supplier)
        externalReferences = try container.decodeIfPresent(
            [CatalogReference].self, forKey: .externalReferences,
        ) ?? []
        properties = try container.decodeIfPresent([CatalogProperty].self, forKey: .properties) ?? []
        licenses = try container.decodeIfPresent([CatalogChoice].self, forKey: .licenses) ?? []
    }
}

private struct CatalogDocument: Decodable {
    private enum CodingKeys: String, CodingKey {
        case version = "version"
        case serialNumber = "serialNumber"
        case components = "components"
        case properties = "properties"
    }

    let version: Int?
    let serialNumber: String?
    let components: [CatalogComponent]
    let properties: [CatalogProperty]

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version)
        serialNumber = try container.decodeIfPresent(String.self, forKey: .serialNumber)
        components = try container.decodeIfPresent([CatalogComponent].self, forKey: .components) ?? []
        properties = try container.decodeIfPresent([CatalogProperty].self, forKey: .properties) ?? []
    }
}

@Client
public struct LicensesClient: Sendable {
    public var load: @Sendable () async throws -> LicenseBundle
}

extension LicensesClient {
    public static let liveValue = Self {
        do {
            guard let url = Bundle.main.url(
                forResource: "licenses",
                withExtension: "json",
                subdirectory: "Licenses",
            ) else {
                Logs.emit(
                    "licenses.load.failed",
                    category: .app,
                    level: .warning,
                    message: "licenses bundle missing from app resources",
                )
                throw licensesLoadFailure()
            }

            return try CatalogParser().parse(data: Data(contentsOf: url))
        } catch let error as OperationError {
            throw error
        } catch {
            Logs.emit(
                "licenses.load.failed",
                category: .app,
                level: .warning,
                message: failure("read the licenses bundle"),
                error: error,
            )
            throw licensesLoadFailure(message: error.localizedDescription)
        }
    }
}

extension LicensesClient {
    public static let failingValue = Self {
        throw ClientFailure.unavailable
    }
}

func licensesLoadFailure(message: String? = nil) -> OperationError {
    OperationError(
        title: #localized("licenses.couldNotLoadLicenses"),
        message: message ?? #localized("licenses.licensesFileCouldLoaded"),
        underlyingError: nil,
    )
}

@MemberwiseInit
public struct LicenseComponent: Identifiable, Equatable, Sendable {
    public let id: String
    public let type: String
    public let scope: String
    public let name: String
    public let version: String
    public let publisher: String
    public let repositoryURL: String?
    public let licenseExpression: String?
    public let licenses: [LicenseText]

    public var subtitle: String {
        [version, licenseExpression ?? licenses.first?.name]
            .compactMap(\.self)
            .joined(separator: ", ")
    }

    @MemberwiseInit
    public struct LicenseText: Identifiable, Equatable, Sendable {
        public let id: String
        public let name: String
        public let text: String
    }
}

@MemberwiseInit
public struct LicenseBundle: Equatable, Sendable {
    public let version: Int
    public let serialNumber: String
    public let components: [LicenseComponent]
}

public struct LicensesState: Equatable, Sendable {
    public var components: Loadable<KeyedArray<LicenseComponent>, OperationError> = .idle
    public var selectedComponent: LicenseComponent?

    public init() {}
}

public enum LicensesTransition {
    public static func load(_ state: inout LicensesState) -> Bool {
        switch state.components {
        case .failed, .idle:
            state.components = .loading
            return true

        case .loaded, .loading:
            return false
        }
    }

    public static func receive(_ state: inout LicensesState, _ result: Result<[LicenseComponent], OperationError>) {
        switch result {
        case let .success(components):
            state.components = .loaded(KeyedArray(uniqueElements: components))

        case let .failure(error):
            state.components = .failed(error)
        }
    }

    public static func select(_ state: inout LicensesState, _ component: LicenseComponent) {
        state.selectedComponent = component
    }

    public static func dismissDetail(_ state: inout LicensesState) {
        state.selectedComponent = nil
    }
}

@Observable
@MainActor
@MemberwiseInit
public final class LicensesModel {
    public private(set) var state: LicensesState = .init()

    private let licensesClient: LicensesClient
    private let registry: TaskRegistry<RegistryKey> = .init()

    public enum RegistryKey: Sendable {
        case load
    }

    public func load() {
        guard LicensesTransition.load(&state) else { return }

        let client = licensesClient
        registry.spawn(.load, priority: .utility) { [weak self] in
            do {
                let bundle = try await client.load()
                await self?.receive(.success(bundle.components))
            } catch let error as OperationError {
                await self?.receive(.failure(error))
            } catch {
                await self?.receive(.failure(licensesLoadFailure(message: error.localizedDescription)))
            }
        }
    }

    public func select(_ component: LicenseComponent) {
        LicensesTransition.select(&state, component)
    }

    public func dismissDetail() {
        LicensesTransition.dismissDetail(&state)
    }

    private func receive(_ result: Result<[LicenseComponent], OperationError>) {
        LicensesTransition.receive(&state, result)
    }
}
