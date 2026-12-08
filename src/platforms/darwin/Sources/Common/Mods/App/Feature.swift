import ModsABI

public enum ModsFeature {
    public static let abiVersion = ModsABI.version
    public static let manifestSchema = ModsABI.manifestSchema

    public static var isSupported: Bool {
        #if MODS_DISABLED
            false
        #else
            if #available(macOS 15, *) { true } else { false }
        #endif
    }
}
