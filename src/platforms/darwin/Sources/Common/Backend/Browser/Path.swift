public enum ArchivePath {
    static func components(of path: String) -> [String] {
        path.split(separator: "/").map(String.init)
    }

    static func join(_ components: some Sequence<String>) -> String {
        components.joined(separator: "/")
    }

    static func normalized(_ path: String) -> String {
        join(components(of: path))
    }

    public static func name(of path: String) -> String {
        components(of: path).last ?? ""
    }

    public static func parent(of path: String) -> String {
        join(components(of: path).dropLast())
    }
}
