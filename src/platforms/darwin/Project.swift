import Foundation
import ProjectDescription

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
    exit(1)
}

struct ManifestEnvironment {
    private let files: [String: String]

    static func reading(beside manifest: String, depth: Int = 6) -> Self {
        var directory = URL(filePath: manifest, directoryHint: .notDirectory).deletingLastPathComponent()
        var files: [String: String] = [:]
        for _ in 0 ..< depth {
            if let text = try? String(contentsOf: directory.appending(path: ".env"), encoding: .utf8) {
                files.merge(assignments(text)) { nearest, _ in nearest }
            }
            directory = directory.deletingLastPathComponent()
        }
        return Self(files: files)
    }

    func required(_ key: String) -> String {
        if let value = ProcessInfo.processInfo.environment[key], !value.isEmpty {
            return value
        }
        if let value = files[key], !value.isEmpty {
            return value
        }
        fail("\(key) is not set: export it, or add it to a .env above this manifest")
    }

    private static func assignments(_ text: String) -> [String: String] {
        text.split(whereSeparator: \.isNewline).reduce(into: [:]) { values, line in
            var body = Substring(line.drop(while: \.isWhitespace))
            guard !body.isEmpty, !body.hasPrefix("#") else { return }

            if body.hasPrefix("export ") {
                body = body.dropFirst("export ".count)
            }
            let pair = body.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2 else { return }

            values[pair[0].trimmingCharacters(in: .whitespaces)] = unquoted(pair[1].trimmingCharacters(in: .whitespaces))
        }
    }

    private static func unquoted(_ value: String) -> String {
        for quote in ["\"", "'"] where value.count >= 2 && value.hasPrefix(quote) && value.hasSuffix(quote) {
            return String(value.dropFirst().dropLast())
        }
        return value
    }
}

let environment = ManifestEnvironment.reading(beside: #filePath)
let developmentTeam = environment.required("DEVELOPMENT_TEAM")

enum Identity {
    static let bundle = "dev.rebis.transform"
    static let scheme = "dev.rebis.transform"
    static let appGroup = "group.dev.rebis.transform"
}

let macOSVersion = "14.0"
let iOSVersion = "17.0"

let adoptedFloor: DeploymentTargets = .multiplatform(iOS: iOSVersion, macOS: macOSVersion)
let modsFloor: DeploymentTargets = .macOS("15.0")
let crashFloorAqua: DeploymentTargets = .macOS("27.0")
let crashFloorSpring: DeploymentTargets = .iOS("27.0")

let kernelArtifact = "../../common/kernel/dist/kernel.xcframework"
let kernelInclude = "$(SRCROOT)/../../common/kernel/include"
let kernelModuleMap = "\(kernelInclude)/modules/module.modulemap"
let atomicModuleMap = "$(SRCROOT)/Sources/Common/Substrate/Atomic/include/module.modulemap"

let cquickjsRoot = "Sources/Common/Mods/Helper/CQuickJS"
let quickjsRoot = "Vendor/quickjs"
let cwasmkitRoot = "Vendor/WasmKit/Sources/_CWasmKit"

let aquaSupport = "Sources/Platform/Aqua/Support"
let designCatalog: Path = "Sources/Common/Features/Design/Resources/Localizable.xcstrings"
let licensesFolder: Path = "Sources/Resources/Licenses"

let compatibilityRuntime = "Staged/embed/deployment/back/libswiftCompatibilitySpan.dylib"

let extensionLayerSources: [SourceFileGlob] = [
    "Shared/**",
    "ActionExtension/Sources/**",
    "FinderExtension/Sources/**",
    "FileExtension/Sources/**",
    "LookExtension/Sources/**",
].map { .glob(Path(stringLiteral: "\(System.mac.row.extensionRoot)/\($0)")) }

let interfaceTestSources: [SourceFileGlob] = [
    "Tests/XCTest/UI/**",
    "Tests/XCTest/Harness/**",
    "Tests/XCTest/Performance/UI/**",
    "Tests/Testing/Support/UI/**",
]

struct EmbeddedHost {
    let product: TargetName
    let binary: String
    let signed: String
    let infoPlist: String?
    let entitlements: String

    var name: String { product.rawValue }

    var plist: String { "\(name).plist" }
}

let modsHelperHost = EmbeddedHost(
    product: .modsHelperExe,
    binary: "Helpers/ModsHelper",
    signed: "Helpers/ModsHelper",
    infoPlist: nil,
    entitlements: "ModsHelper.entitlements",
)

let modsServiceHost = EmbeddedHost(
    product: .modsService,
    binary: "XPCServices/ModsService.xpc/Contents/MacOS/ModsService",
    signed: "XPCServices/ModsService.xpc",
    infoPlist: "XPCServices/ModsService.xpc/Contents/Info.plist",
    entitlements: "ModsService.entitlements",
)

func embed(_ host: EmbeddedHost) -> TargetScript {
    let container = "${TARGET_BUILD_DIR}/${CONTENTS_FOLDER_PATH}"
    var lines = [
        "set -e",
        "case \" ${SWIFT_ACTIVE_COMPILATION_CONDITIONS:-} \" in",
        "  *\" MODS_DISABLED \"*)",
        "    exit 0",
        "    ;;",
        "esac",
        "src=\"${BUILT_PRODUCTS_DIR}/\(host.name)\"",
        "dst=\"\(container)/\(host.binary)\"",
        "test -x \"$src\" || {",
        "  echo \"error: \(host.name) is missing at $src\" >&2",
        "  exit 1",
        "}",
        "mkdir -p \"$(dirname \"$dst\")\"",
        "cp -f \"$src\" \"$dst\"",
    ]
    if let infoPlist = host.infoPlist {
        lines.append("cp -f \"${SRCROOT}/\(aquaSupport)/\(host.plist)\" \"\(container)/\(infoPlist)\"")
    }
    lines += [
        "if [ -n \"${EXPANDED_CODE_SIGN_IDENTITY:-}\" ] && [ \"${EXPANDED_CODE_SIGN_IDENTITY}\" != \"-\" ]; then",
        "  codesign --force --options runtime --timestamp=none \\",
        "    --sign \"${EXPANDED_CODE_SIGN_IDENTITY}\" \\",
        "    --entitlements \"${SRCROOT}/\(aquaSupport)/\(host.entitlements)\" \\",
        "    \"\(container)/\(host.signed)\"",
        "else",
        "  codesign --force --entitlements \"${SRCROOT}/\(aquaSupport)/\(host.entitlements)\" --sign - \"\(container)/\(host.signed)\"",
        "fi",
    ]
    return .post(
        script: lines.joined(separator: "\n"),
        name: "Embed \(host.name)",
        inputPaths: ["$(BUILT_PRODUCTS_DIR)/\(host.name)"]
            + (host.infoPlist == nil ? [] : ["$(SRCROOT)/\(aquaSupport)/\(host.plist)"]),
        outputPaths: ["\(container)/\(host.binary)"],
    )
}

let embedModsHosts: [TargetScript] = [embed(modsHelperHost), embed(modsServiceHost)]

let embedRuntime: [TargetScript] = [
    .pre(
        script: """
        cd "$SRCROOT"
        env -u SDKROOT swift run Scripts embed deployment/back
        """,
        name: "Embed Runtime",
        outputPaths: ["$(SRCROOT)/\(compatibilityRuntime)"],
        runForInstallBuildsOnly: false,
    ),
]

let embedProviders = TargetScript.post(
    script: """
    set -euo pipefail
    if [ "${WRAPPER_EXTENSION:-}" = "appex" ]; then
      frameworks="${FRAMEWORKS_FOLDER_PATH:-Contents/Frameworks}"
      rm -rf "$TARGET_BUILD_DIR/$frameworks/Providers"
      exit 0
    fi
    src="$SRCROOT/Staged/providers/$PLATFORM_NAME"
    [ -d "$src" ] || {
      echo "error: provider libraries for $PLATFORM_NAME are missing; run make stdk providers" >&2
      exit 1
    }
    frameworks="${FRAMEWORKS_FOLDER_PATH:-Contents/Frameworks}"
    dst="$TARGET_BUILD_DIR/$frameworks/Providers"
    mkdir -p "$dst"
    for library in "$src"/*.dylib; do
      [ -e "$library" ] || continue
      name="$(basename "$library")"
      cp -f "$library" "$dst/$name"
      if [ -n "${EXPANDED_CODE_SIGN_IDENTITY:-}" ] && [ "${EXPANDED_CODE_SIGN_IDENTITY}" != "-" ]; then
        codesign --force --identifier org.rebis.stdk --options runtime --timestamp=none --sign "$EXPANDED_CODE_SIGN_IDENTITY" "$dst/$name"
      else
        codesign --force --identifier org.rebis.stdk --sign - "$dst/$name"
      fi
    done
    """,
    name: "Embed Providers",
    basedOnDependencyAnalysis: false,
)

enum Store: String {
    case mas = "MAS"
    case ias = "IAS"
}

struct SystemRow {
    let name: String
    let destinations: Destinations
    let store: Store
    let floor: DeploymentTargets
    let appRoot: String
    let extensionRoot: String
    let condition: PlatformFilter
}

enum System {
    case mac
    case iOS

    var row: SystemRow {
        switch self {
        case .mac:
            SystemRow(
                name: "macOS",
                destinations: .macOS,
                store: .mas,
                floor: .macOS(macOSVersion),
                appRoot: "Sources/Platform/Aqua",
                extensionRoot: "Sources/Platform/Aqua+Extension",
                condition: .macos,
            )

        case .iOS:
            SystemRow(
                name: "iOS",
                destinations: [.iPhone, .iPad],
                store: .ias,
                floor: .iOS(iOSVersion),
                appRoot: "Sources/Platform/Spring",
                extensionRoot: "Sources/Platform/Spring+Extension",
                condition: .ios,
            )
        }
    }

    var isMac: Bool { self == .mac }
}

let adoptedDestinations: Destinations = [.mac, .iPhone, .iPad]

enum LanguageMode {
    private static let shellDisables: [String] = [
        "-disable-upcoming-feature InternalImportsByDefault",
        "-disable-experimental-feature AccessLevelOnImport",
    ]

    static func flags(
        inheriting: Bool = true,
        strictMemorySafety: Bool = true,
        disabling shellDialect: Bool = false,
    ) -> String {
        let inheritance: [String] = inheriting ? ["$(inherited)"] : []
        let enables = ["$(TRANSFORM_SWIFT_UPCOMING_FLAGS)", "$(TRANSFORM_SWIFT_EXPERIMENTAL_FLAGS)"]
        let disables: [String] = shellDialect ? shellDisables : []
        let safety: [String] = strictMemorySafety ? ["-strict-memory-safety"] : []
        let scope: [String] = [
            "-package-name \(Identity.bundle)",
            "-Xcc -fmodule-map-file=\(kernelModuleMap)",
            "-Xcc -fmodule-map-file=\(atomicModuleMap)",
        ]
        return (inheritance + enables + disables + safety + scope).joined(separator: " ")
    }
}

let projectSwiftFlags = LanguageMode.flags()

let shellSwiftFlags = LanguageMode.flags(disabling: true)

let helperSwiftFlags = LanguageMode.flags(inheriting: false, strictMemorySafety: false)

extension SettingsDictionary {
    func with(_ overrides: SettingsDictionary) -> SettingsDictionary {
        merging(overrides) { _, new in new }
    }
}

let frameworkSearchPaths: SettingsDictionary = [
    "FRAMEWORK_SEARCH_PATHS": [
        "$(inherited)",
        "$(BUILT_PRODUCTS_DIR)",
        "$(BUILT_PRODUCTS_DIR)/PackageFrameworks",
    ],
]

let kernelHeaders: SettingsDictionary = ["HEADER_SEARCH_PATHS": "$(inherited) \(kernelInclude)"]

let explicitModulesOff: SettingsDictionary = ["SWIFT_ENABLE_EXPLICIT_MODULES": "NO"]
let extensionSafe: SettingsDictionary = ["APPLICATION_EXTENSION_API_ONLY": "YES"]

let stripDeclined: SettingsDictionary = ["STRIP_INSTALLED_PRODUCT": "NO"]

let hardenedRuntime: SettingsDictionary = ["ENABLE_HARDENED_RUNTIME": "YES"]
let sizeOptimized: SettingsDictionary = [
    "LLVM_LTO": "YES_THIN",
    "SWIFT_OPTIMIZATION_LEVEL": "-Osize",
]

let stringCatalog: SettingsDictionary = [
    "SWIFT_EMIT_LOC_STRINGS": "YES",
    "LOCALIZATION_PREFERS_STRING_CATALOGS": "YES",
    "GENERATE_STRINGS_CATALOG_SYMBOLS": "NO",
]

let assetCatalog: SettingsDictionary = [
    "ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME": "",
    "ASSETCATALOG_COMPILER_INCLUDE_ALL_APPICON_ASSETS": "YES",
]

let extensionFragments: SettingsDictionary = extensionSafe
    .with(frameworkSearchPaths)
    .with(stripDeclined)

let libraryConstraint: SettingsDictionary = [
    "LIBRARY_LOAD_CONSTRAINT": .string("$(SRCROOT)/Sources/Resources/LibraryLoadConstraints.plist"),
]

let lenientTest: SettingsDictionary = [
    "SWIFT_TREAT_WARNINGS_AS_ERRORS": "NO",
    "LD_RUNPATH_SEARCH_PATHS": "$(inherited) $(BUILT_PRODUCTS_DIR)",
]

let targetRelease: Configuration = .release(name: .release, settings: sizeOptimized)

let flagProjection: Path = "Flags.xcconfig"

let projectDebug: Configuration = .debug(name: .debug, settings: hardenedRuntime, xcconfig: flagProjection)
let projectRelease: Configuration = .release(
    name: .release,
    settings: [
        "ASSETCATALOG_COMPILER_OPTIMIZATION": "space",
        "DEAD_CODE_STRIPPING": "YES",
        "DEPLOYMENT_POSTPROCESSING": "YES",
        "STRIP_INSTALLED_PRODUCT": "YES",
        "COPY_PHASE_STRIP": "NO",
        "DEBUG_INFORMATION_FORMAT": "dwarf-with-dsym",
        "SWIFT_COMPILATION_MODE": "wholemodule",
        "GCC_OPTIMIZATION_LEVEL": "s",
    ]
    .with(hardenedRuntime)
    .with(sizeOptimized),
    xcconfig: flagProjection,
)

let developmentIdentity: SettingsDictionary = [
    "CODE_SIGN_IDENTITY": "Apple Development",
    "DEVELOPMENT_TEAM": .string(developmentTeam),
]

let distributionIdentity: SettingsDictionary = [
    "CODE_SIGN_IDENTITY": "Apple Distribution",
    "DEVELOPMENT_TEAM": .string(developmentTeam),
]

func signing(role: String? = nil, system: System, constrain: Bool = false) -> [Configuration] {
    let row = system.row
    func profile(_ variant: String) -> String {
        (["Transform"] + [role].compactMap(\.self) + [row.name, variant]).joined(separator: " ")
    }
    var distribution = distributionIdentity
        .with(["PROVISIONING_PROFILE_SPECIFIER": .string(profile(row.store.rawValue))])
        .with(sizeOptimized)
    if constrain {
        distribution = distribution.with(libraryConstraint)
    }
    return [
        .debug(name: .debug, settings: developmentIdentity.with([
            "PROVISIONING_PROFILE_SPECIFIER": .string(profile("Development")),
        ])),
        .release(name: .release, settings: distribution),
    ]
}

enum TargetName: String {
    case substrate = "Substrate"
    case dx = "Dx"
    case csubstrate = "CSubstrate"
    case crashExchange = "Extension"
    case backend = "Backend"
    case bridge = "Bridge"
    case activity = "Activity"
    case shared = "Shared"
    case design = "Design"
    case queue = "Queue"
    case operations = "Operations"
    case settings = "Settings"
    case browser = "Browser"
    case store = "Store"
    case onboarding = "Onboarding"
    case changelog = "Changelog"
    case home = "Home"
    case licenses = "Licenses"
    case cquickjs = "CQuickJS"
    case cwasmkit = "CWasmKit"
    case modsABI = "ModsABI"
    case modsSDK = "ModsSDK"
    case modTool = "ModTool"
    case mod = "Mod"
    case modsHelperRuntime = "ModsHelperRuntime"
    case modsHelperExe = "ModsHelperExe"
    case modsService = "ModsService"
    case mods = "Mods"
    case platform = "Platform"
    case aquaApp = "AquaApp"
    case springApp = "SpringApp"
    case actionExtension = "ActionExtensionAqua"
    case finderExtension = "FinderExtensionAqua"
    case lookExtension = "LookExtensionAqua"
    case fileExtension = "FileExtensionAqua"
    case crashExtensionAqua = "CrashExtensionAqua"
    case liveExtension = "LiveExtensionSpring"
    case crashExtensionSpring = "CrashExtensionSpring"
    case transformAqua = "TransformAqua"
    case transformSpring = "TransformSpring"
    case substrateTests = "SubstrateTests"
    case backendTests = "BackendTests"
    case sharedTests = "SharedTests"
    case aquaTests = "AquaTests"
    case modsTests = "ModsTests"
    case modsHelperTests = "ModsHelperTests"
    case modTests = "ModTests"
    case extensionTests = "ExtensionTests"
    case springTests = "SpringTests"
    case aquaUITests = "AquaUITests"
    case springUITests = "SpringUITests"
    case performanceTests = "PerformanceTests"
}

enum Link {
    case module(TargetName, when: System? = nil)
    case product(String)
    case external(String)
    case plugin(String)
    case sdk(String, when: System? = nil)
    case binary(String)
}

func dependency(_ link: Link) -> TargetDependency {
    switch link {
    case let .module(name, system):
        if let system {
            return .target(name: name.rawValue, condition: .when([system.row.condition]))
        }
        return .target(name: name.rawValue)

    case let .product(name):
        return .package(product: name)

    case let .external(name):
        return .external(name: name)

    case let .plugin(name):
        return .package(product: name, type: .plugin)

    case let .sdk(name, system):
        if let system {
            return .sdk(name: name, type: .framework, condition: .when([system.row.condition]))
        }
        return .sdk(name: name, type: .framework)

    case let .binary(path):
        return .xcframework(path: Path(stringLiteral: path))
    }
}

let domainLinks: [Link] = [.module(.backend), .module(.shared), .module(.design)]

let featureModules: [TargetName] = [
    .backend, .shared, .design, .browser, .operations,
    .queue, .settings, .store, .onboarding, .changelog, .home, .licenses,
]

func featureLinks(omitting omitted: Set<TargetName> = []) -> [Link] {
    featureModules.filter { !omitted.contains($0) }.map { .module($0) }
}

protocol Row {
    var name: TargetName { get }
    var edges: [Link] { get }
}

func defects(in rows: [any Row]) -> [String] {
    var declared: Set<TargetName> = []
    var found: [String] = []
    for row in rows {
        for edge in row.edges {
            guard case let .module(target, _) = edge else { continue }

            if !declared.contains(target) {
                found.append("\(row.name.rawValue) links \(target.rawValue), which no row above declares")
            }
        }
        if !declared.insert(row.name).inserted {
            found.append("\(row.name.rawValue) is declared twice")
        }
    }
    for module in featureModules where !declared.contains(module) {
        found.append("feature \(module.rawValue) is listed but no row declares it")
    }
    if Set(featureModules).count != featureModules.count {
        found.append("a feature module is listed twice")
    }
    return found
}

struct ModuleSpec: Row {
    let name: TargetName
    let product: Product
    let identity: String
    let sources: [SourceFileGlob]
    var system: System?
    var floor: DeploymentTargets?
    var links: [Link] = []
    var resources: ResourceFileElements = []
    var delta: SettingsDictionary = [:]
    var dialect: Dialect = .module
    var configurations: [Configuration] = [targetRelease]
    var scheme: Bool = false

    var edges: [Link] { links }
}

enum Dialect {
    case module
    case helper
    case c

    var fragments: SettingsDictionary {
        switch self {
        case .module:
            explicitModulesOff.with(frameworkSearchPaths)

        case .helper:
            explicitModulesOff.with(frameworkSearchPaths).with(["OTHER_SWIFT_FLAGS": .string(helperSwiftFlags)])

        case .c:
            [:]
        }
    }
}

struct ExtensionSpec: Row {
    let name: TargetName
    let system: System
    let identity: String
    let product: Product
    let folder: String
    var productName: String?
    var floor: DeploymentTargets?
    var links: [Link] = []
    var bridges: [Link] = []
    var support: [String] = []
    var delta: SettingsDictionary = [:]

    var edges: [Link] { (sharesEngine ? [.module(.backend)] : []) + links + bridges }

    var root: String { "\(system.row.extensionRoot)/\(folder)" }

    var sharesEngine: Bool { system.isMac && product == .appExtension }

    var label: String {
        if folder.hasSuffix("Extension") { String(folder.dropLast("Extension".count)) } else { folder }
    }
}

struct AppSpec: Row {
    let name: TargetName
    let system: System
    let icon: String
    let resources: ResourceFileElements
    let links: [Link]
    var bridgingHeader: String?
    var scripts: [TargetScript] = []
    var copyFiles: [CopyFilesAction] = []
    var delta: SettingsDictionary = [:]

    var edges: [Link] { links }
}

struct TestSpec: Row {
    let name: TargetName
    let identity: String
    let sources: [SourceFileGlob]
    var product: Product = .unitTests
    var app: TargetName?
    var system: System?
    var floor: DeploymentTargets?
    var links: [Link] = []
    var resources: ResourceFileElements = []
    var delta: SettingsDictionary = [:]

    var edges: [Link] { app.map { [.module($0)] } ?? links }
}

enum Support {
    case primitives
    case backend
    case shared
    case engine

    var globs: [SourceFileGlob] {
        switch self {
        case .primitives:
            ["Tests/Testing/Support/Primitives/**"]

        case .backend:
            Self.primitives.globs + ["Tests/Testing/Support/Backend/**"]

        case .shared:
            Self.backend.globs + ["Tests/Testing/Support/Shared/**"]

        case .engine:
            Self.backend.globs + ["Tests/Testing/Support/Extension/**"]
        }
    }
}

func target(_ spec: ModuleSpec) -> Target {
    let settings = spec.dialect.fragments.with(spec.delta)

    return .target(
        name: spec.name.rawValue,
        destinations: spec.system?.row.destinations ?? adoptedDestinations,
        product: spec.product,
        bundleId: "\(Identity.bundle).\(spec.identity)",
        deploymentTargets: spec.floor ?? spec.system?.row.floor ?? adoptedFloor,
        sources: SourceFilesList(globs: spec.sources),
        resources: spec.resources,
        dependencies: spec.edges.map(dependency),
        settings: .settings(base: settings, configurations: spec.configurations),
    )
}

func target(_ spec: ExtensionSpec) -> Target {
    let row = spec.system.row
    let root = spec.root
    let engine = spec.sharesEngine
    return .target(
        name: spec.name.rawValue,
        destinations: row.destinations,
        product: spec.product,
        productName: spec.productName,
        bundleId: "\(Identity.bundle).\(spec.identity)",
        deploymentTargets: spec.floor ?? row.floor,
        infoPlist: .file(path: Path(stringLiteral: "\(root)/Support/Info.plist")),
        sources: SourceFilesList(globs: extensionSources(spec)),
        resources: extensionResources(spec),
        entitlements: .file(path: Path(stringLiteral: "\(root)/Support/Info.entitlements")),
        scripts: [embedProviders],
        dependencies: spec.edges.map(dependency),
        settings: .settings(
            base: extensionFragments.with(spec.delta),
            configurations: signing(role: spec.label, system: spec.system, constrain: engine),
        ),
    )
}

func extensionSources(_ spec: ExtensionSpec) -> [SourceFileGlob] {
    var globs: [SourceFileGlob] = [.glob(Path(stringLiteral: "\(spec.root)/Sources/**"))]
    if spec.sharesEngine {
        globs.append(.glob(Path(stringLiteral: "\(spec.system.row.extensionRoot)/Shared/**")))
    }
    return globs
}

func extensionResources(_ spec: ExtensionSpec) -> ResourceFileElements {
    guard spec.sharesEngine else {
        return .resources(spec.support.map { ResourceFileElement.glob(pattern: Path(stringLiteral: "\(spec.root)/\($0)")) })
    }

    return [
        .glob(pattern: Path(stringLiteral: "\(spec.root)/Sources/Resources/**")),
        .glob(pattern: Path(stringLiteral: "\(spec.root)/Support/InfoPlist.xcstrings")),
        .glob(pattern: designCatalog),
    ]
}

func target(_ spec: AppSpec) -> Target {
    let row = spec.system.row
    return .target(
        name: spec.name.rawValue,
        destinations: row.destinations,
        product: .app,
        productName: "Transform",
        bundleId: Identity.bundle,
        deploymentTargets: row.floor,
        infoPlist: .file(path: Path(stringLiteral: "\(row.appRoot)/Support/Info.plist")),
        sources: SourceFilesList(globs: [
            .glob(
                Path(stringLiteral: "\(row.appRoot)/Sources/**"),
                excluding: [Path(stringLiteral: "\(row.appRoot)/Sources/App/**")],
            ),
        ]),
        resources: spec.resources,
        copyFiles: spec.copyFiles,
        entitlements: .file(path: Path(stringLiteral: "\(row.appRoot)/Support/Info.entitlements")),
        scripts: spec.scripts + [embedProviders],
        dependencies: spec.edges.map(dependency),
        settings: .settings(
            base: appSettings(spec),
            configurations: signing(system: spec.system, constrain: spec.system.isMac),
        ),
    )
}

func appSettings(_ spec: AppSpec) -> SettingsDictionary {
    var settings = stringCatalog
        .with(assetCatalog)
        .with(["ASSETCATALOG_COMPILER_APPICON_NAME": .string(spec.icon)])
        .with(frameworkSearchPaths)
        .with(kernelHeaders)
        .with(["OTHER_SWIFT_FLAGS": .string(shellSwiftFlags)])
        .with(["PRODUCT_MODULE_NAME": .string(spec.name.rawValue)])
        .with(spec.delta)
    if let header = spec.bridgingHeader {
        settings = settings.with(["SWIFT_OBJC_BRIDGING_HEADER": .string(header)])
    }
    return settings
}

func testSettings(_ spec: TestSpec) -> SettingsDictionary {
    (spec.app == nil ? lenientTest : developmentIdentity).with(frameworkSearchPaths).with(spec.delta)
}

func testBundleId(_ spec: TestSpec) -> String {
    "\(Identity.bundle).tests.\(spec.app == nil ? "" : "ui.")\(spec.identity)"
}

func target(_ spec: TestSpec) -> Target {
    .target(
        name: spec.name.rawValue,
        destinations: spec.system?.row.destinations ?? adoptedDestinations,
        product: spec.product,
        bundleId: testBundleId(spec),
        deploymentTargets: spec.floor ?? spec.system?.row.floor ?? adoptedFloor,
        sources: SourceFilesList(globs: spec.sources),
        resources: spec.resources,
        scripts: [embedProviders],
        dependencies: spec.edges.map(dependency),
        settings: .settings(base: testSettings(spec)),
    )
}

let darwinRoot = URL(filePath: #filePath).deletingLastPathComponent().path

let patchVendored = ExecutionAction.executionAction(
    title: "Patch vendored",
    scriptText: """
    set -euo pipefail
    root="\(darwinRoot)"
    for patch in "$root"/Patches/*/*.patch; do
      [ -e "$patch" ] || continue
      package="$(basename "$(dirname "$patch")")"
      checkout="$root/Vendor/$package"
      normalized="$(mktemp)"
      sed 's/^$/ /' "$patch" >"$normalized"
      if git -C "$checkout" apply --reverse --check "$normalized" >/dev/null 2>&1; then
        rm -f "$normalized"
        continue
      fi
      if ! git -C "$checkout" apply "$normalized"; then
        rm -f "$normalized"
        echo "error: $patch does not apply to $package; the vendored pin moved" >&2
        exit 1
      fi
      rm -f "$normalized"
    done
    """,
    shellPath: "/bin/bash",
)

func scheme(testing spec: TestSpec) -> Scheme {
    .scheme(
        name: spec.name.rawValue,
        buildAction: .buildAction(targets: [.target(spec.name.rawValue)], preActions: [patchVendored]),
        testAction: .targets([.testableTarget(target: TargetReference(stringLiteral: spec.name.rawValue))]),
    )
}

func scheme(building spec: ModuleSpec) -> Scheme {
    .scheme(
        name: spec.name.rawValue,
        buildAction: .buildAction(targets: [.target(spec.name.rawValue)], preActions: [patchVendored]),
    )
}

let modules: [ModuleSpec] = [
    ModuleSpec(
        name: .substrate, product: .framework, identity: "substrate",
        sources: [.glob("Sources/Common/Substrate/**", excluding: ["Sources/Common/Substrate/Atomic/**"])],
        links: [.binary(kernelArtifact), .product("Macros"), .product("Library"), .product("SwiftProtobuf"), .plugin("SwiftProtobufPlugin")],
        resources: [.glob(pattern: "Sources/Common/Substrate/protobuf.json")],
    ),
    ModuleSpec(
        name: .dx, product: .staticLibrary, identity: "dx",
        sources: ["Sources/Common/Dx/**"],
        links: [.module(.substrate), .product("Macros")],
        delta: extensionSafe,
    ),
    ModuleSpec(
        name: .csubstrate, product: .staticLibrary, identity: "csubstrate",
        sources: ["Sources/Common/Substrate/Atomic/Atomic.c", "Sources/Common/Substrate/Atomic/include/**"],
        dialect: .c,
    ),
    ModuleSpec(
        name: .crashExchange, product: .staticFramework, identity: "extension",
        sources: ["Sources/Common/Platform/Extension/**"],
        links: [.module(.substrate), .product("Macros")],
    ),
    ModuleSpec(
        name: .backend, product: .framework, identity: "backend",
        sources: ["Sources/Common/Backend/**"],
        links: [
            .module(.substrate), .module(.dx), .module(.csubstrate), .module(.crashExchange),
            .product("Library"), .product("Markup"), .product("SwiftProtobuf"), .binary(kernelArtifact),
            .external("Recording"), .external("Filters"),
            .external("BootTimeMonitor"), .external("DiscSpaceMonitor"),
        ],
        delta: ["OTHER_LDFLAGS": .array(["-ObjC"])],
    ),
    ModuleSpec(
        name: .bridge, product: .staticLibrary, identity: "bridge",
        sources: ["Sources/Common/Bridge/AppKit/**"],
        system: .mac,
        links: [.module(.backend)],
        delta: extensionSafe,
    ),
    ModuleSpec(
        name: .activity, product: .staticFramework, identity: "activity",
        sources: ["Sources/Common/Features/Activity/**"],
        system: .iOS,
        links: [.product("Macros")],
    ),
    ModuleSpec(
        name: .shared, product: .staticFramework, identity: "shared",
        sources: ["Sources/Common/Features/Shared/**"],
        links: [
            .module(.backend), .product("Macros"), .external("FuzzyMatch"),
            .sdk("UserNotifications"), .module(.activity, when: .iOS),
        ],
    ),
    ModuleSpec(
        name: .design, product: .staticFramework, identity: "design",
        sources: ["Sources/Common/Features/Design/**"],
        links: [.module(.backend), .module(.shared)],
        resources: [.glob(pattern: designCatalog)],
        delta: stringCatalog,
    ),
    ModuleSpec(
        name: .queue, product: .staticFramework, identity: "queue",
        sources: ["Sources/Common/Features/Queue/**"],
        links: domainLinks + [.sdk("Charts")],
    ),
    ModuleSpec(
        name: .operations, product: .staticFramework, identity: "operations",
        sources: ["Sources/Common/Features/Operations/**"],
        links: domainLinks + [.module(.queue)],
    ),
    ModuleSpec(
        name: .settings, product: .staticFramework, identity: "settings",
        sources: ["Sources/Common/Features/Settings/**"],
        links: domainLinks + [.module(.operations)],
    ),
    ModuleSpec(
        name: .browser, product: .staticFramework, identity: "browser",
        sources: ["Sources/Common/Features/Browser/**"],
        links: domainLinks + [.module(.bridge, when: .mac), .sdk("QuickLookUI", when: .mac)],
    ),
    ModuleSpec(
        name: .store, product: .staticFramework, identity: "store",
        sources: ["Sources/Common/Features/Store/**"],
        links: domainLinks + [.module(.substrate), .sdk("StoreKit")],
    ),
    ModuleSpec(
        name: .onboarding, product: .staticFramework, identity: "onboarding",
        sources: ["Sources/Common/Features/Onboarding/**"],
        links: domainLinks + [.sdk("TipKit")],
    ),
    ModuleSpec(
        name: .changelog, product: .staticFramework, identity: "changelog",
        sources: ["Sources/Common/Features/Changelog/**"],
        links: domainLinks,
        resources: ["../../../NEWS.md"],
    ),
    ModuleSpec(
        name: .home, product: .staticFramework, identity: "home",
        sources: ["Sources/Common/Features/Home/**"],
        links: domainLinks,
    ),
    ModuleSpec(
        name: .licenses, product: .staticFramework, identity: "licenses",
        sources: ["Sources/Common/Features/Licenses/**"],
        links: domainLinks,
    ),
    ModuleSpec(
        name: .cquickjs, product: .staticLibrary, identity: "mods.vendor.cquickjs",
        sources: [
            "\(cquickjsRoot)/include/**",
            "\(cquickjsRoot)/shim/**",
            "\(quickjsRoot)/quickjs.c",
            "\(quickjsRoot)/dtoa.c",
            "\(quickjsRoot)/libregexp.c",
            "\(quickjsRoot)/libunicode.c",
            "\(quickjsRoot)/*.h",
        ],
        system: .mac, floor: modsFloor,
        delta: [
            "HEADER_SEARCH_PATHS": "$(inherited) $(SRCROOT)/\(cquickjsRoot)/include $(SRCROOT)/\(quickjsRoot)",
            "GCC_PREPROCESSOR_DEFINITIONS": "$(inherited) _GNU_SOURCE QUICKJS_NG_BUILD QJS_DISABLE_DUMPS",
            "GCC_TREAT_WARNINGS_AS_ERRORS": "NO",
        ],
        dialect: .c,
        configurations: [
            .release(name: .release, settings: sizeOptimized.with(["GCC_OPTIMIZATION_LEVEL": "3"])),
        ],
    ),
    ModuleSpec(
        name: .cwasmkit, product: .staticLibrary, identity: "mods.vendor.cwasmkit",
        sources: ["\(cwasmkitRoot)/_CWasmKit.c", "\(cwasmkitRoot)/TrapGuard.c"],
        system: .mac, floor: modsFloor,
        delta: [
            "OTHER_CFLAGS": "$(inherited) -iquote $(SRCROOT)/\(cwasmkitRoot)/include",
            "GCC_TREAT_WARNINGS_AS_ERRORS": "NO",
        ],
        dialect: .c,
    ),
    ModuleSpec(
        name: .modsABI, product: .staticFramework, identity: "mods.abi",
        sources: ["Sources/Common/Mods/ABI/**"],
        system: .mac,
        links: [.product("Macros")],
    ),
    ModuleSpec(
        name: .modsSDK, product: .staticFramework, identity: "mods.sdk",
        sources: ["Sources/Common/Mods/SDK/**"],
        system: .mac,
        links: [.product("Macros")],
    ),
    ModuleSpec(
        name: .modTool, product: .staticFramework, identity: "mods.tool",
        sources: ["Sources/Common/Mods/Tools/ModTool/**"],
        system: .mac,
        links: [.module(.modsABI), .module(.modsSDK), .module(.substrate)],
    ),
    ModuleSpec(
        name: .mod, product: .commandLineTool, identity: "mods.cmd",
        sources: ["Sources/Common/Mods/Tools/Mod/**"],
        system: .mac,
        links: [.module(.modTool), .module(.modsABI), .external("ArgumentParser")],
    ),
    ModuleSpec(
        name: .modsHelperRuntime, product: .staticFramework, identity: "mods.helper.runtime",
        sources: ["Sources/Common/Mods/Helper/Runtime/**"],
        system: .mac, floor: modsFloor,
        links: [
            .module(.modsABI), .module(.modsSDK), .module(.cquickjs), .module(.cwasmkit),
            .external("WasmKit"), .external("WasmKitWASI"), .product("Macros"),
        ],
        dialect: .helper,
    ),
    ModuleSpec(
        name: .modsHelperExe, product: .commandLineTool, identity: "mods.helper.exe",
        sources: ["Sources/Common/Mods/Helper/main.swift"],
        system: .mac, floor: modsFloor,
        links: [.module(.modsHelperRuntime), .external("WasmKit"), .external("WasmKitWASI")],
        delta: ["SKIP_INSTALL": "YES"],
        dialect: .helper,
        scheme: true,
    ),
    ModuleSpec(
        name: .modsService, product: .commandLineTool, identity: "mods.service",
        sources: ["Sources/Common/Mods/Service/**"],
        system: .mac, floor: modsFloor,
        links: [.module(.modsABI), .module(.modsHelperRuntime), .external("WasmKit"), .external("WasmKitWASI")],
        delta: ["SKIP_INSTALL": "YES"],
        dialect: .helper,
    ),
    ModuleSpec(
        name: .mods, product: .staticFramework, identity: "mods",
        sources: ["Sources/Common/Mods/App/**"],
        system: .mac,
        links: [
            .module(.backend), .module(.shared), .module(.design), .module(.settings),
            .module(.modsABI), .module(.modsSDK), .module(.substrate), .product("Macros"),
        ],
    ),
    ModuleSpec(
        name: .platform, product: .staticFramework, identity: "platform",
        sources: [.glob("Sources/Common/Platform/**", excluding: ["Sources/Common/Platform/Extension/**"])],
        links: featureLinks(omitting: [.design, .onboarding]),
    ),
    ModuleSpec(
        name: .aquaApp, product: .staticFramework, identity: "app.aqua",
        sources: ["Sources/Platform/Aqua/Sources/App/**"],
        system: .mac,
        links: featureLinks() + [.module(.platform), .module(.mods)],
        delta: stripDeclined,
    ),
    ModuleSpec(
        name: .springApp, product: .staticFramework, identity: "app.spring",
        sources: ["Sources/Platform/Spring/Sources/App/**"],
        system: .iOS,
        links: featureLinks() + [.module(.platform)],
    ),
]

let extensions: [ExtensionSpec] = [
    ExtensionSpec(
        name: .actionExtension, system: .mac, identity: "action",
        product: .appExtension, folder: "ActionExtension", productName: "ActionExtension",
        links: [.module(.dx)],
    ),
    ExtensionSpec(
        name: .finderExtension, system: .mac, identity: "finder",
        product: .appExtension, folder: "FinderExtension", productName: "FinderExtension",
        links: [.module(.dx)],
    ),
    ExtensionSpec(
        name: .lookExtension, system: .mac, identity: "look",
        product: .appExtension, folder: "LookExtension", productName: "LookExtension",
        links: [.module(.dx)],
        bridges: [.module(.bridge)],
    ),
    ExtensionSpec(
        name: .fileExtension, system: .mac, identity: "file",
        product: .appExtension, folder: "FileExtension", productName: "FileExtension",
        links: [.module(.dx), .product("Macros"), .sdk("FileProvider")],
    ),
    ExtensionSpec(
        name: .crashExtensionAqua, system: .mac, identity: "crash",
        product: .extensionKitExtension, folder: "CrashExtension", productName: "CrashExtension",
        floor: crashFloorAqua,
        links: [.module(.crashExchange), .sdk("CrashReportExtension")],
        support: ["Support/InfoPlist.xcstrings", "Support/PrivacyInfo.xcprivacy"],
    ),
    ExtensionSpec(
        name: .liveExtension, system: .iOS, identity: "live",
        product: .appExtension, folder: "LiveExtension",
        links: [.module(.activity), .module(.dx)],
        support: ["Support/PrivacyInfo.xcprivacy"],
    ),
    ExtensionSpec(
        name: .crashExtensionSpring, system: .iOS, identity: "crash",
        product: .extensionKitExtension, folder: "CrashExtension", productName: "CrashExtension",
        floor: crashFloorSpring,
        links: [.module(.crashExchange), .sdk("CrashReportExtension")],
        support: ["Support/InfoPlist.xcstrings", "Support/PrivacyInfo.xcprivacy"],
    ),
]

let shellLinks: [Link] = [.module(.backend), .product("Library"), .product("SwiftProtobuf")]

let apps: [AppSpec] = [
    AppSpec(
        name: .transformSpring, system: .iOS, icon: "AppIcon",
        resources: [
            .glob(pattern: designCatalog),
            .folderReference(path: licensesFolder),
            .folderReference(path: "Sources/Platform/Spring/Support/Settings.bundle"),
            .glob(pattern: "Sources/Resources/Assets.xcassets"),
            .glob(pattern: "Sources/Platform/Spring/Support/InfoPlist.xcstrings"),
            .glob(pattern: "Sources/Platform/Spring/Support/PrivacyInfo.xcprivacy"),
        ],
        links: shellLinks + [.module(.springApp)]
            + featureLinks(omitting: [.backend]) + [
                .module(.platform),
                .module(.liveExtension),
                .module(.crashExtensionSpring),
            ],
        scripts: embedRuntime,
        copyFiles: [
            .frameworks(
                name: "Embed Runtime Support",
                files: [.glob(pattern: Path(stringLiteral: compatibilityRuntime))],
            ),
        ],
        delta: ["TARGETED_DEVICE_FAMILY": "1,2"],
    ),
    AppSpec(
        name: .transformAqua, system: .mac, icon: "App",
        resources: [
            .glob(
                pattern: "Sources/Resources/**",
                excluding: [
                    "Sources/Resources/Icons/Document/*.svg",
                    "Sources/Resources/Licenses/**",
                    "Sources/Resources/*.help/**",
                    "Sources/Resources/Mods/**",
                    "Sources/Resources/Help/**",
                    "Sources/Resources/LibraryLoadConstraints.plist",
                    "Sources/Resources/Icons/App/**",
                    "Sources/Resources/Assets.xcassets",
                ],
            ),
            .folderReference(path: "Sources/Resources/Icons/App/App.icon"),
            .glob(pattern: designCatalog),
            .folderReference(path: licensesFolder),
            .folderReference(path: "Sources/Resources/en.help"),
            .folderReference(path: "Sources/Resources/zh-Hans-CN.help"),
            .folderReference(path: "Sources/Resources/zh-Hant.help"),
            .folderReference(path: "Sources/Resources/Mods"),
            .glob(pattern: "Sources/Platform/Aqua/Support/InfoPlist.xcstrings"),
            .glob(pattern: "Sources/Platform/Aqua/Support/AppShortcuts.xcstrings"),
            .glob(pattern: "Sources/Platform/Aqua/Support/PrivacyInfo.xcprivacy"),
        ],
        links: shellLinks + [
            .module(.aquaApp), .module(.mods), .module(.modsHelperExe), .module(.modsService),
        ] + featureLinks(omitting: [.backend]) + [
            .module(.actionExtension),
            .module(.finderExtension),
            .module(.lookExtension),
            .module(.fileExtension),
            .module(.crashExtensionAqua),
            .module(.platform),
        ],
        bridgingHeader: "$(SRCROOT)/Sources/Platform/Aqua/Sources/Notification/Bridge.h",
        scripts: embedModsHosts,
    ),
]

let tests: [TestSpec] = [
    TestSpec(
        name: .substrateTests, identity: "substrate",
        sources: ["Tests/Testing/Substrate/**"] + Support.primitives.globs,
        links: [.module(.substrate), .product("SwiftProtobuf")],
    ),
    TestSpec(
        name: .backendTests, identity: "backend",
        sources: ["Tests/Testing/Backend/**"] + Support.backend.globs,
        links: [.module(.backend), .product("Library"), .product("SwiftProtobuf")],
        resources: [.glob(pattern: designCatalog)],
    ),
    TestSpec(
        name: .sharedTests, identity: "shared",
        sources: ["Tests/Testing/Shared/**"] + Support.shared.globs,
        links: featureLinks() + [.module(.platform)],
        resources: [.glob(pattern: designCatalog)],
        delta: ["GENERATE_STRINGS_CATALOG_SYMBOLS": "NO"],
    ),
    TestSpec(
        name: .aquaTests, identity: "aqua",
        sources: ["Tests/Testing/Aqua/**"] + Support.shared.globs,
        system: .mac,
        links: [.module(.aquaApp), .module(.platform), .module(.bridge), .module(.mods)] + featureLinks(),
        resources: [.glob(pattern: designCatalog)],
    ),
    TestSpec(
        name: .modsTests, identity: "mods",
        sources: ["Tests/Testing/Mods/App/**", "Tests/Testing/Mods/ABI/**", "Tests/Testing/Mods/SDK/**"],
        system: .mac, floor: modsFloor,
        links: [.module(.mods), .module(.modsABI), .module(.modsSDK), .module(.modsHelperExe)],
    ),
    TestSpec(
        name: .modsHelperTests, identity: "mods.helper",
        sources: ["Tests/Testing/Mods/Helper/**"],
        system: .mac, floor: modsFloor,
        links: [
            .module(.modsHelperRuntime), .module(.modsABI), .module(.modsSDK), .module(.modTool),
            .external("WasmKit"), .external("WasmKitWASI"), .external("WAT"),
        ],
    ),
    TestSpec(
        name: .modTests, identity: "mods.cmd",
        sources: ["Tests/Testing/Mods/Tools/**"],
        system: .mac,
        links: [.module(.modTool), .module(.modsABI), .module(.modsSDK)],
    ),
    TestSpec(
        name: .extensionTests, identity: "extension",
        sources: ["Tests/Testing/Extension/**"] + Support.engine.globs + extensionLayerSources,
        system: .mac,
        links: [.module(.backend), .module(.bridge), .product("Library")],
    ),
    TestSpec(
        name: .springTests, identity: "spring",
        sources: ["Tests/Testing/Spring/**"] + Support.shared.globs,
        system: .iOS,
        links: [.module(.springApp), .module(.platform)] + featureLinks(omitting: [.design]),
    ),
    TestSpec(
        name: .performanceTests, identity: "performance",
        sources: ["Tests/XCTest/Performance/Core/**"] + Support.backend.globs,
        links: [.module(.backend), .module(.substrate), .product("Library"), .product("SwiftProtobuf")],
    ),
    TestSpec(
        name: .aquaUITests, identity: "aqua",
        sources: interfaceTestSources, product: .uiTests, app: .transformAqua,
        system: .mac,
    ),
    TestSpec(
        name: .springUITests, identity: "spring",
        sources: interfaceTestSources, product: .uiTests, app: .transformSpring,
        system: .iOS,
    ),
]

let rows: [any Row] = modules.map { $0 as any Row }
    + extensions.map { $0 as any Row }
    + apps.map { $0 as any Row }
    + tests.map { $0 as any Row }

let graphDefects = defects(in: rows)

if !graphDefects.isEmpty {
    fail(graphDefects.joined(separator: "\n"))
}

let commerceSetting = "COMMERCE_CONDITION"
let commerceDefault = "PAYWALL"
let modsSetting = "MODS_CONDITION"
let modsDefault = ""

let projectSettings: SettingsDictionary = [
    "ASSETCATALOG_COMPILER_GENERATE_SWIFT_ASSET_SYMBOL_EXTENSIONS": "YES",
    "GENERATE_INFOPLIST_FILE": "NO",
    "LD_RUNPATH_SEARCH_PATHS": "$(inherited) @executable_path/../Frameworks @loader_path/../Frameworks",
    "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "$(inherited) $(\(commerceSetting)) $(\(modsSetting))",
    commerceSetting: .string(commerceDefault),
    modsSetting: .string(modsDefault),
    "SWIFT_VERSION": "6.4",
    "TRANSFORM_URL_SCHEME": .string(Identity.scheme),
    "TRANSFORM_APP_GROUP_IDENTIFIER": .string(Identity.appGroup),
    "GCC_TREAT_WARNINGS_AS_ERRORS": "YES",
    "LM_FORCE_LINK_GENERATION": "YES",
]
.with(["OTHER_SWIFT_FLAGS": .string(projectSwiftFlags)])
.with(kernelHeaders)
.with(["SWIFT_TREAT_WARNINGS_AS_ERRORS": "YES"])

let targets: [Target] = modules.map(target)
    + extensions.map(target)
    + apps.map(target)
    + tests.map(target)

let schemes: [Scheme] = tests.map(scheme(testing:)) + modules.filter(\.scheme).map(scheme(building:))

let project = Project(
    name: "Transform",
    organizationName: "Transform",
    packages: [.package(path: "."), .package(path: "Vendor/swift-protobuf")],
    settings: .settings(
        base: projectSettings,
        configurations: [projectDebug, projectRelease],
        defaultSettings: .recommended,
    ),
    targets: targets,
    schemes: schemes,
)
