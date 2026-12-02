// GENERATED from src/common/pipeline/sources/mods/mods.pkl.
// Do not edit by hand.

public enum GuestABI {
    public static let abiVersion: Int32 = 1
    public static let manifestSchema: Int32 = 1
}

public enum GuestMethod: String, CaseIterable, Sendable {
    case rulesList = "rules.list"
    case listingProject = "listing.project"
    case uiRender = "ui.render"
    case uiEvent = "ui.event"
}

public enum HostcallSignature {
    public static let declaredParameters = 6
    public static let wasmParameters = 8
    public static let trailingParameters = 2
    public static let pointerBits = 32
    public static let lengthBits = 32
}
