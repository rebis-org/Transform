public enum ArchiveEntryVisibility {
    public static func isHiddenName(_ name: String) -> Bool {
        isHidden(name)
    }

    public static func isHiddenPath(_ path: String) -> Bool {
        path.split(separator: "/").contains { isHidden($0) }
    }

    private static func isHidden(_ name: some StringProtocol) -> Bool {
        name.hasPrefix(".") && name != "." && name != ".."
    }
}
