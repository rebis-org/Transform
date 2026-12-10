public import Backend
public import Foundation

public enum EntryPreviewState: Equatable, Sendable {
    case hidden
    case loading
    case ready(id: ArchiveEntryID, url: URL)
    case unavailable(EntryPreviewUnavailable)
}

public enum EntryPreviewUnavailable: Error, Sendable, Equatable {
    case folder
    case link
    case empty
    case tooLarge
    case encrypted
    case unreadable

    package var messageKey: String {
        switch self {
        case .folder:
            "browser.preview.folder"

        case .link:
            "browser.preview.link"

        case .empty:
            "browser.preview.empty"

        case .tooLarge:
            "browser.preview.tooLarge"

        case .encrypted:
            "browser.preview.encrypted"

        case .unreadable:
            "browser.preview.unreadable"
        }
    }

    package var symbolName: String {
        switch self {
        case .folder:
            "folder"

        case .link:
            "link"

        case .empty:
            "doc"

        case .tooLarge:
            "doc.badge.ellipsis"

        case .encrypted:
            "lock"

        case .unreadable:
            "exclamationmark.triangle"
        }
    }
}

public struct EntryPreviewPlan: Equatable, Sendable {
    public static let entryByteLimit: UInt64 = 64 << 20
    private static let extensionByteLimit = 12

    public let entryID: ArchiveEntryID
    public let ordinal: UInt64
    public let pathExtension: String
    public let expectedSize: UInt64?

    public static func resolve(
        entry: borrowing Entry,
        ordinal: UInt64,
        isLink: Bool,
        isEncrypted: Bool,
        hasPassword: Bool,
    ) -> Result<Self, EntryPreviewUnavailable> {
        guard !entry.isDirectory else { return .failure(.folder) }
        guard !isLink else { return .failure(.link) }

        if entry.size == 0 { return .failure(.empty) }
        guard !isEncrypted || hasPassword else { return .failure(.encrypted) }

        if let size = entry.size, size > entryByteLimit { return .failure(.tooLarge) }

        return .success(Self(
            entryID: entry.id,
            ordinal: ordinal,
            pathExtension: fileExtension(of: entry.name),
            expectedSize: entry.size,
        ))
    }

    private static func fileExtension(of name: String) -> String {
        let tail = name.lastIndex(of: ".").map { name[name.index(after: $0)...] } ?? ""
        let allowed = tail.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
        return String(String.UnicodeScalarView(allowed.prefix(extensionByteLimit)))
    }
}
