import Backend
import Foundation
import UniformTypeIdentifiers

struct Write: Sendable {
    let source: EntrySource
    let relativePath: String
}

struct Promise: Sendable {
    let name: String
    let isDirectory: Bool
    let writes: [Write]
    let quarantine: Quarantine.Mark?
}

struct Extractor {
    struct Root: Sendable {
        var format: Format?
        var data: Data?
        var quarantine: Quarantine.Mark?
    }

    private let reader = EntryReader()

    func unarchive(
        nodes: [Node],
        to destinationURL: URL,
        root: Root,
    ) async throws {
        let writes = Self.plan(nodes: nodes, root: root)
        let quarantine = root.quarantine
        try Self.prepareDirectory(destinationURL, quarantine: quarantine)
        guard !writes.isEmpty else { return }

        let reader = reader
        try await Logs.withSpan("look.extract", category: .extensions) { _ in
            try await Tasks.detached("look.extract", priority: .userInitiated) { [writes, quarantine, reader] in
                try Self.execute(
                    writes,
                    base: destinationURL,
                    quarantine: quarantine,
                    context: "selected-entry extraction",
                    reader: reader,
                )
            }.value
        }
    }

    func filePromisePayload(
        for node: Node,
        rootFormat: Format?,
        rootData: Data?,
        quarantine: Quarantine.Mark?,
    ) -> Promise {
        let writes = Self.leafNodes(of: node).compactMap { leaf in
            EntrySource(node: leaf, rootFormat: rootFormat, rootData: rootData).map {
                Write(source: $0, relativePath: Self.relativePath(of: leaf, under: node))
            }
        }
        return Promise(
            name: node.name,
            isDirectory: node.isDirectory,
            writes: writes,
            quarantine: quarantine,
        )
    }

    func pasteboardType(for node: Node) -> String {
        if node.isDirectory {
            UTType.folder.identifier
        } else {
            UTType.content(forFilename: node.name).identifier
        }
    }

    func writePromise(payload: consuming Promise, to destination: URL) throws {
        guard !payload.writes.isEmpty else { return }

        let base = payload.isDirectory ? destination : destination.deletingLastPathComponent()
        let leafName = destination.lastPathComponent
        let writes = payload.writes.map {
            Write(
                source: $0.source,
                relativePath: payload.isDirectory ? $0.relativePath : leafName,
            )
        }

        try Self.prepareDirectory(base, quarantine: payload.quarantine)
        try Self.execute(
            writes,
            base: base,
            quarantine: payload.quarantine,
            context: "drag-out extraction",
            reader: reader,
        )
    }

    private static func plan(
        nodes: [Node],
        root: Root,
    ) -> [Write] {
        var seen = Set<String>()
        var writes: [Write] = []

        for node in nodes {
            for leaf in leafNodes(of: node) {
                guard let source = EntrySource(
                    node: leaf,
                    rootFormat: root.format,
                    rootData: root.data,
                ) else { continue }

                let relative = relativePath(of: leaf, under: node)
                let path = node.isDirectory ? "\(node.name)/\(relative)" : node.name
                guard seen.insert(path).inserted else { continue }

                writes.append(Write(source: source, relativePath: path))
            }
        }

        return writes
    }

    private static func leafNodes(of node: Node) -> [Node] {
        if node.isDirectory { node.children.flatMap { leafNodes(of: $0) } } else { [node] }
    }

    private static func relativePath(of node: Node, under ancestor: Node) -> String {
        guard node.path != ancestor.path else { return node.name }

        let prefix = ancestor.path + "/"
        guard node.path.hasPrefix(prefix) else { return node.name }

        return String(node.path.dropFirst(prefix.count))
    }

    private static func execute(
        _ writes: [Write],
        base: URL,
        quarantine: Quarantine.Mark?,
        context: String,
        reader: EntryReader,
    ) throws {
        var prepared = Set<URL>()
        let root = base.standardizedFileURL.fileSystemPath

        for write in writes {
            guard let url = containedURL(relativePath: write.relativePath, base: base, root: root) else {
                continue
            }

            let parent = url.deletingLastPathComponent()
            if prepared.insert(parent).inserted {
                try prepareDirectory(parent, quarantine: quarantine)
            }

            let payload = try reader(write.source, context: context)
            try payload.write(to: url, options: .atomic)
            if let quarantine {
                Quarantine.apply(quarantine, at: url)
            }
        }
    }

    private static func containedURL(relativePath: String, base: URL, root: String) -> URL? {
        let components = relativePath.split(separator: "/")
        guard !components.contains(".."), !relativePath.hasPrefix("/") else {
            logEscapedEntry()
            return nil
        }

        let url = relativePath.isEmpty
            ? base
            : base.appending(path: relativePath, directoryHint: .notDirectory)
        let resolved = url.standardizedFileURL.fileSystemPath
        guard Path(root)?.contains(resolved) == true else {
            logEscapedEntry()
            return nil
        }

        return url
    }

    private static func logEscapedEntry() {
        Logs.emit(
            "look.extract.escapedEntrySkipped",
            category: .extensions,
            level: .notice,
            message: "An entry name escapes the destination, so the preview skipped its write.",
        )
    }

    private static func prepareDirectory(_ url: URL, quarantine: Quarantine.Mark?) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        if let quarantine {
            Quarantine.apply(quarantine, at: url)
        }
    }
}
