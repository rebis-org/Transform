import Backend
import FileProvider
import Foundation
import UniformTypeIdentifiers

enum Thumbnail {
    static func wants(_ type: UTType) -> Bool {
        !type.conforms(to: .folder) && (type.conforms(to: .image) || type.conforms(to: .pdf))
    }
}

@MainActor
final class Item: NSObject, NSFileProviderItem {
    let itemIdentifier: NSFileProviderItemIdentifier
    let parentItemIdentifier: NSFileProviderItemIdentifier
    let filename: String
    let contentType: UTType
    let capabilities: NSFileProviderItemCapabilities
    let documentSize: NSNumber?
    let childItemCount: NSNumber?
    let contentModificationDate: Date?
    let ordinal: UInt64

    init(entry: Entry, childCount: Int? = nil, ordinal: UInt64 = 0) {
        itemIdentifier = NSFileProviderItemIdentifier(entry.path)
        parentItemIdentifier = Self.parentIdentifier(for: entry.path)
        filename = entry.name
        contentType = entry.isDirectory ? .folder : .content(forFilename: entry.path)
        capabilities = entry.isDirectory ? [.allowsReading, .allowsContentEnumerating] : .allowsReading
        self.ordinal = ordinal
        documentSize = entry.size.map { NSNumber(value: $0) }
        childItemCount = entry.isDirectory ? childCount.map { NSNumber(value: $0) } : nil
        contentModificationDate = entry.modificationTime.map {
            Date(timeIntervalSince1970: TimeInterval($0))
        }
        super.init()
    }

    @available(macOS 27.0, *)
    var namespacePolicy: NSFileProviderNamespacePolicy {
        .materializeLazily
    }

    private static func parentIdentifier(for path: String) -> NSFileProviderItemIdentifier {
        let parent = ArchivePath.parent(of: path)
        return parent.isEmpty ? .rootContainer : NSFileProviderItemIdentifier(parent)
    }
}

@MainActor
struct Index {
    private static let slashTrimSet = CharacterSet(charactersIn: "/")

    private let rows: [Item]
    private let byIdentifier: [NSFileProviderItemIdentifier: Int]
    private let children: [NSFileProviderItemIdentifier: [Int]]
    let duplicateCount: Int

    init(entries: [StdKitListedEntry] = []) {
        let declared = entries.compactMap { raw -> (raw: StdKitListedEntry, path: String)? in
            let path = Self.path(raw)
            return path.isEmpty ? nil : (raw, path)
        }
        let declaredPaths = Set(declared.map(\.path))
        let synthesized = Self.missingParentPaths(declaredPaths)
        let all = declared.map { (raw: $0.raw, path: $0.path) }
            + synthesized.map { path in
                (raw: StdKitListedEntry(name: "\(path)/", kind: .directory, isDirectory: true), path: path)
            }

        var counts: [String: Int] = [:]
        for entry in all {
            let parent = ArchivePath.parent(of: entry.path)
            guard !parent.isEmpty else { continue }

            counts[parent, default: 0] += 1
        }

        var rows: [Item] = []
        rows.reserveCapacity(all.count)
        var byIdentifier: [NSFileProviderItemIdentifier: Int] = [:]
        var children: [NSFileProviderItemIdentifier: [Int]] = [:]
        var duplicateCount = 0

        for (index, entry) in all.enumerated() {
            let item = Item(
                entry: Self.entry(entry.raw, path: entry.path),
                childCount: counts[entry.path],
                ordinal: UInt64(index),
            )
            if byIdentifier[item.itemIdentifier] == nil {
                byIdentifier[item.itemIdentifier] = index
            } else {
                duplicateCount += 1
            }
            children[item.parentItemIdentifier, default: []].append(index)
            rows.append(item)
        }

        self.rows = rows
        self.byIdentifier = byIdentifier
        self.children = children
        self.duplicateCount = duplicateCount
    }

    func item(for identifier: NSFileProviderItemIdentifier) -> Item? {
        byIdentifier[identifier].map { rows[$0] }
    }

    func items(in container: NSFileProviderItemIdentifier) -> [NSFileProviderItem] {
        (children[container] ?? []).map { rows[$0] }
    }

    private static func path(_ entry: StdKitListedEntry) -> String {
        entry.name.trimmingCharacters(in: slashTrimSet)
    }

    private static func entry(_ raw: StdKitListedEntry, path: String) -> Entry {
        let name = ArchivePath.name(of: path)
        return Entry(
            path: path,
            name: name,
            kind: raw.kind,
            isDirectory: raw.isDirectory == true || raw.kind == .directory,
            isHidden: ArchiveEntryVisibility.isHiddenName(name),
            size: raw.size,
            compressedSize: raw.compressedSize,
            modificationTime: raw.modificationTime,
        )
    }

    private static func missingParentPaths(_ declared: Set<String>) -> [String] {
        var missing: Set<String> = []
        for path in declared {
            var parent = ArchivePath.parent(of: path)
            while !parent.isEmpty, !declared.contains(parent), missing.insert(parent).inserted {
                parent = ArchivePath.parent(of: parent)
            }
        }
        return missing.sorted()
    }
}
