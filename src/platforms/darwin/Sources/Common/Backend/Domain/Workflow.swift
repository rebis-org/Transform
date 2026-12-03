public enum Workflow: String, Codable, Hashable, Sendable {
    case archive = "createArchive"
    case browseArchive = "browseArchive"
    case unarchive = "extractArchive"
    case compress = "compressFile"
    case decompress = "decompressFile"

    public enum Category: Sendable {
        case archive
        case singleFile
    }

    public var category: Category {
        switch self {
        case .archive, .browseArchive, .unarchive:
            .archive

        case .compress, .decompress:
            .singleFile
        }
    }

    public var isSingleFile: Bool {
        category == .singleFile
    }
}
