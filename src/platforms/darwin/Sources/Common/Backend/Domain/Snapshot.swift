import Foundation

extension EntryIndex {
    enum Snapshot {
        static let magic: UInt32 = 0x5844_4954
        static let version: UInt16 = 3
        static let headerSize = 64
        static let archiveStride = 24
        static let entryStride = 36
        static let directoryFlag: UInt16 = 1
        static let sizeFlag: UInt16 = 2
        static let modifiedFlag: UInt16 = 4
        static let knownFlags: UInt16 = 7

        static func encode(
            _ groups: [(archive: URL, records: [EntryIndex.Record])],
            classifier: EntryType.Classifier,
        ) -> Data? {
            let poolDemand = groups.reduce(0) { total, group in
                total + group.archive.fileSystemPath.utf8.count
                    + group.records.reduce(0) { $0 + $1.name.utf8.count + $1.path.utf8.count }
            }
            guard poolDemand <= Int(UInt32.max) else { return nil }

            var pool: [UInt8] = []
            var interned: [String: UInt32] = [:]
            var classified: [String: UInt16] = [:]
            var archives: [ArchiveRow] = []
            var entries: [EntryRow] = []

            func intern(_ text: String) -> (offset: UInt32, length: UInt32) {
                if let offset = interned[text] {
                    return (offset, UInt32(text.utf8.count))
                }
                let offset = UInt32(pool.count)
                pool.append(contentsOf: text.utf8)
                interned[text] = offset
                return (offset, UInt32(text.utf8.count))
            }

            for group in groups.sorted(by: { $0.archive.fileSystemPath.utf8.lexicographicallyPrecedes($1.archive.fileSystemPath.utf8) }) {
                let archive = intern(group.archive.fileSystemPath)
                let first = UInt32(entries.count)
                for record in group.records.sorted(by: { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }) {
                    let name = intern(record.name)
                    let path = UInt32(pool.count)
                    pool.append(contentsOf: record.path.utf8)
                    var flags: UInt16 = record.isDirectory ? directoryFlag : 0
                    if record.size != nil { flags |= sizeFlag }
                    if record.modified != nil { flags |= modifiedFlag }
                    let types = record.isDirectory
                        ? 0
                        : (classified[record.name] ?? classifier.categories(of: record.name).rawValue)
                    if !record.isDirectory { classified[record.name] = types }
                    entries.append(EntryRow(
                        name: name.offset,
                        nameLength: name.length,
                        path: path,
                        pathLength: UInt32(record.path.utf8.count),
                        flags: flags,
                        types: types,
                        size: record.size ?? 0,
                        modified: record.modified ?? 0,
                    ))
                }
                archives.append(ArchiveRow(
                    name: archive.offset,
                    length: archive.length,
                    first: first,
                    count: UInt32(group.records.count),
                ))
            }

            let namesOffset = headerSize
            let archiveOffset = align(namesOffset + pool.count)
            let entryOffset = align(archiveOffset + archives.count * archiveStride)
            let total = entryOffset + entries.count * entryStride
            guard archives.count <= Int(UInt32.max),
                  entries.count <= Int(UInt32.max),
                  archiveOffset <= Int(UInt32.max),
                  entryOffset <= Int(UInt32.max)
            else { return nil }

            var bytes: [UInt8] = []
            bytes.reserveCapacity(total)
            append(magic, to: &bytes)
            append(version, to: &bytes)
            append(UInt16(headerSize), to: &bytes)
            append(UInt32(entries.count), to: &bytes)
            append(UInt32(archives.count), to: &bytes)
            append(UInt32(namesOffset), to: &bytes)
            append(UInt32(pool.count), to: &bytes)
            append(UInt32(archiveOffset), to: &bytes)
            append(UInt32(entryOffset), to: &bytes)
            append(UInt64(total), to: &bytes)
            bytes.append(contentsOf: [UInt8](repeating: 0, count: headerSize - bytes.count))

            bytes.append(contentsOf: pool)
            bytes.append(contentsOf: [UInt8](repeating: 0, count: archiveOffset - namesOffset - pool.count))
            for archive in archives {
                append(archive.name, to: &bytes)
                append(archive.length, to: &bytes)
                append(archive.first, to: &bytes)
                append(archive.count, to: &bytes)
                append(UInt64(0), to: &bytes)
            }
            for entry in entries {
                append(entry.name, to: &bytes)
                append(entry.nameLength, to: &bytes)
                append(entry.path, to: &bytes)
                append(entry.pathLength, to: &bytes)
                append(entry.flags, to: &bytes)
                append(entry.types, to: &bytes)
                append(entry.size, to: &bytes)
                append(entry.modified, to: &bytes)
            }
            return Data(bytes)
        }

        private static func align(_ value: Int) -> Int {
            (value + 7) & ~7
        }

        private static func append(_ value: UInt16, to bytes: inout [UInt8]) {
            let word = value.littleEndian
            bytes.append(UInt8(truncatingIfNeeded: word))
            bytes.append(UInt8(truncatingIfNeeded: word >> 8))
        }

        private static func append(_ value: UInt32, to bytes: inout [UInt8]) {
            let word = value.littleEndian
            for shift in stride(from: 0, to: 32, by: 8) {
                bytes.append(UInt8(truncatingIfNeeded: word >> UInt32(shift)))
            }
        }

        private static func append(_ value: UInt64, to bytes: inout [UInt8]) {
            let word = value.littleEndian
            for shift in stride(from: 0, to: 64, by: 8) {
                bytes.append(UInt8(truncatingIfNeeded: word >> UInt64(shift)))
            }
        }

        static func image(_ bytes: Data) -> EntryIndexImage? {
            guard bytes.count >= headerSize else { return nil }

            return unsafe bytes.withUnsafeBytes { buffer in
                guard unsafe read32(buffer, 0) == magic,
                      unsafe read16(buffer, 4) == version,
                      Int(unsafe read16(buffer, 6)) >= headerSize,
                      unsafe read64(buffer, 32) == UInt64(bytes.count)
                else { return nil }

                let entries = Int(unsafe read32(buffer, 8))
                let archives = Int(unsafe read32(buffer, 12))
                let namesOffset = Int(unsafe read32(buffer, 16))
                let namesBytes = Int(unsafe read32(buffer, 20))
                let archiveOffset = Int(unsafe read32(buffer, 24))
                let entryOffset = Int(unsafe read32(buffer, 28))

                guard namesOffset >= headerSize,
                      namesOffset + namesBytes <= archiveOffset,
                      archiveOffset + archives * archiveStride <= entryOffset,
                      entryOffset + entries * entryStride <= bytes.count
                else { return nil }

                let pool = 0 ..< namesBytes
                for index in 0 ..< archives {
                    let base = archiveOffset + index * archiveStride
                    guard
                        pool.containsRange(Int(unsafe read32(buffer, base)), Int(unsafe read32(buffer, base + 4))),
                        Int(unsafe read32(buffer, base + 8)) + Int(unsafe read32(buffer, base + 12)) <= entries
                    else { return nil }
                }
                for index in 0 ..< entries {
                    let base = entryOffset + index * entryStride
                    guard
                        pool.containsRange(Int(unsafe read32(buffer, base)), Int(unsafe read32(buffer, base + 4))),
                        pool.containsRange(Int(unsafe read32(buffer, base + 8)), Int(unsafe read32(buffer, base + 12))),
                        unsafe read16(buffer, base + 16) & ~knownFlags == 0,
                        unsafe read16(buffer, base + 18) & ~EntryType.every.rawValue == 0
                    else { return nil }
                }

                return EntryIndexImage(
                    bytes: bytes,
                    archiveCount: archives,
                    namesOffset: namesOffset,
                    archiveOffset: archiveOffset,
                    entryOffset: entryOffset,
                )
            }
        }
    }
}

@MemberwiseInit(access: "fileprivate")
private struct ArchiveRow {
    var name: UInt32
    var length: UInt32
    var first: UInt32
    var count: UInt32
}

@MemberwiseInit(access: "fileprivate")
private struct EntryRow {
    var name: UInt32
    var nameLength: UInt32
    var path: UInt32
    var pathLength: UInt32
    var flags: UInt16
    var types: UInt16
    var size: UInt64
    var modified: UInt64
}

@MemberwiseInit(access: "fileprivate")
private struct EntryFields {
    let entry: Int
    let name: Int
    let nameLength: Int
    let path: Int
    let pathLength: Int
}

@MemberwiseInit(access: "fileprivate")
private struct ArchiveView {
    let url: URL
    let first: Int
    let count: Int
}

@MemberwiseInit
struct SnapshotHit: Sendable {
    let archive: URL
    let path: String
    let isDirectory: Bool
}

@MemberwiseInit
struct EntryIndexImage: Sendable {
    let bytes: Data
    let archiveCount: Int
    let namesOffset: Int
    let archiveOffset: Int
    let entryOffset: Int

    @unsafe
    private func archive(
        at index: Int,
        _ buffer: UnsafeRawBufferPointer,
    ) -> ArchiveView {
        let base = archiveOffset + index * EntryIndex.Snapshot.archiveStride
        let url = URL(
            filePath: unsafe string(
                buffer,
                namesOffset + Int(unsafe read32(buffer, base)),
                Int(unsafe read32(buffer, base + 4)),
            ),
            directoryHint: .notDirectory,
        )
        return ArchiveView(
            url: url,
            first: Int(unsafe read32(buffer, base + 8)),
            count: Int(unsafe read32(buffer, base + 12)),
        )
    }

    var archivePaths: Set<String> {
        unsafe bytes.withUnsafeBytes { buffer in
            Set((0 ..< archiveCount).map { index in
                unsafe archive(at: index, buffer).url.fileSystemPath
            })
        }
    }

    func groups() -> [(archive: URL, records: [EntryIndex.Record])] {
        unsafe bytes.withUnsafeBytes { buffer in
            (0 ..< archiveCount).map { index in
                let archive = unsafe archive(at: index, buffer)
                let records: [EntryIndex.Record] = (archive.first ..< (archive.first + archive.count)).map { ordinal in
                    let entry = entryOffset + ordinal * EntryIndex.Snapshot.entryStride
                    let flags = unsafe read16(buffer, entry + 16)
                    return EntryIndex.Record(
                        path: unsafe string(
                            buffer,
                            namesOffset + Int(unsafe read32(buffer, entry + 8)),
                            Int(unsafe read32(buffer, entry + 12)),
                        ),
                        name: unsafe string(
                            buffer,
                            namesOffset + Int(unsafe read32(buffer, entry)),
                            Int(unsafe read32(buffer, entry + 4)),
                        ),
                        isDirectory: flags & EntryIndex.Snapshot.directoryFlag != 0,
                        size: flags & EntryIndex.Snapshot.sizeFlag == 0 ? nil : unsafe read64(buffer, entry + 20),
                        modified: flags & EntryIndex.Snapshot.modifiedFlag == 0 ? nil : unsafe read64(buffer, entry + 28),
                    )
                }
                return (archive.url, records)
            }
        }
    }

    func hits(for plan: EntryQuery.Plan, limit: Int, allowed: Set<String>?) -> [SnapshotHit] {
        guard limit > 0 else { return [] }

        return unsafe bytes.withUnsafeBytes { buffer in
            var hits: [SnapshotHit] = []
            for index in 0 ..< archiveCount {
                let archive = unsafe archive(at: index, buffer)
                if let allowed, !allowed.contains(archive.url.fileSystemPath) { continue }

                for ordinal in archive.first ..< (archive.first + archive.count) {
                    guard hits.count < limit else { return hits }

                    if ordinal & 0x1FF == 0, Task.isCancelled { return [] }

                    let entry = entryOffset + ordinal * EntryIndex.Snapshot.entryStride
                    let fields = EntryFields(
                        entry: entry,
                        name: namesOffset + Int(unsafe read32(buffer, entry)),
                        nameLength: Int(unsafe read32(buffer, entry + 4)),
                        path: namesOffset + Int(unsafe read32(buffer, entry + 8)),
                        pathLength: Int(unsafe read32(buffer, entry + 12)),
                    )
                    guard unsafe Self.matches(plan.node, buffer, fields) else { continue }

                    hits.append(SnapshotHit(
                        archive: archive.url,
                        path: unsafe string(buffer, fields.path, fields.pathLength),
                        isDirectory: unsafe Self.isDirectory(buffer, entry),
                    ))
                }
            }
            return hits
        }
    }

    private static func matches(_ node: EntryQuery.Plan.Node, _ buffer: UnsafeRawBufferPointer, _ fields: EntryFields) -> Bool {
        switch node {
        case let .term(text):
            let inName = unsafe contains(buffer, at: fields.name, length: fields.nameLength, folded: text.folded)
            let inPath = unsafe contains(buffer, at: fields.path, length: fields.pathLength, folded: text.folded)
            return inName || inPath

        case let .pattern(pattern):
            let inName = unsafe glob(buffer, at: fields.name, length: fields.nameLength, pattern: pattern.folded)
            let inPath = unsafe glob(buffer, at: fields.path, length: fields.pathLength, pattern: pattern.folded)
            return inName || inPath

        case let .ext(names):
            return names.contains { suffix in
                unsafe endsWith(buffer, at: fields.path, length: fields.pathLength, folded: suffix.folded)
            }

        case let .category(types):
            if unsafe Self.isDirectory(buffer, fields.entry) { return false }

            return unsafe read16(buffer, fields.entry + 18) & types.rawValue != 0

        case .folder:
            return unsafe isDirectory(buffer, fields.entry)

        case .file:
            let directory = unsafe Self.isDirectory(buffer, fields.entry)
            return !directory

        case let .size(range):
            guard let value = unsafe measured(buffer, fields.entry, flag: EntryIndex.Snapshot.sizeFlag, at: 20) else {
                return false
            }

            return range.contains(value)

        case let .modified(range):
            guard let value = unsafe measured(buffer, fields.entry, flag: EntryIndex.Snapshot.modifiedFlag, at: 28) else {
                return false
            }

            return range.contains(value)

        case let .and(nodes):
            return nodes.allSatisfy { unsafe matches($0, buffer, fields) }

        case let .or(nodes):
            return nodes.contains { unsafe matches($0, buffer, fields) }

        case let .not(node):
            let matched = unsafe matches(node, buffer, fields)
            return !matched
        }
    }

    private static func measured(_ buffer: UnsafeRawBufferPointer, _ entry: Int, flag: UInt16, at offset: Int) -> UInt64? {
        guard unsafe read16(buffer, entry + 16) & flag != 0 else { return nil }

        return unsafe read64(buffer, entry + offset)
    }

    private static func isDirectory(_ buffer: UnsafeRawBufferPointer, _ entry: Int) -> Bool {
        unsafe read16(buffer, entry + 16) & EntryIndex.Snapshot.directoryFlag != 0
    }
}

private func read16(_ buffer: UnsafeRawBufferPointer, _ offset: Int) -> UInt16 {
    UInt16(littleEndian: unsafe buffer.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
}

private func read32(_ buffer: UnsafeRawBufferPointer, _ offset: Int) -> UInt32 {
    UInt32(littleEndian: unsafe buffer.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
}

private func read64(_ buffer: UnsafeRawBufferPointer, _ offset: Int) -> UInt64 {
    UInt64(littleEndian: unsafe buffer.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
}

private func string(_ buffer: UnsafeRawBufferPointer, _ offset: Int, _ length: Int) -> String {
    unsafe String(decoding: buffer[offset ..< (offset + length)], as: UTF8.self)
}

private func contains(_ buffer: UnsafeRawBufferPointer, at offset: Int, length: Int, folded: [UInt8]) -> Bool {
    guard length >= folded.count else { return false }

    var start = 0
    let last = length - folded.count
    while start <= last {
        var index = 0
        while index < folded.count, ASCII.fold(unsafe buffer[offset + start + index]) == folded[index] {
            index += 1
        }
        if index == folded.count { return true }
        start += 1
    }
    return false
}

private func glob(_ buffer: UnsafeRawBufferPointer, at offset: Int, length: Int, pattern: [UInt8]) -> Bool {
    var patternIndex = 0
    var subjectIndex = 0
    var star = -1
    var mark = 0

    while subjectIndex < length {
        if patternIndex < pattern.count, pattern[patternIndex] == 0x3F {
            patternIndex += 1
            subjectIndex += 1
            while subjectIndex < length, unsafe buffer[offset + subjectIndex] & 0xC0 == 0x80 {
                subjectIndex += 1
            }
        } else if patternIndex < pattern.count,
                  pattern[patternIndex] == ASCII.fold(unsafe buffer[offset + subjectIndex]) {
            patternIndex += 1
            subjectIndex += 1
        } else if patternIndex < pattern.count, pattern[patternIndex] == 0x2A {
            star = patternIndex
            patternIndex += 1
            mark = subjectIndex
        } else if star >= 0 {
            patternIndex = star + 1
            mark += 1
            subjectIndex = mark
        } else {
            return false
        }
    }
    while patternIndex < pattern.count, pattern[patternIndex] == 0x2A {
        patternIndex += 1
    }
    return patternIndex == pattern.count
}

private func endsWith(_ buffer: UnsafeRawBufferPointer, at offset: Int, length: Int, folded: [UInt8]) -> Bool {
    guard length >= folded.count else { return false }

    let start = offset + length - folded.count
    for index in 0 ..< folded.count where ASCII.fold(unsafe buffer[start + index]) != folded[index] {
        return false
    }
    return true
}

extension Range where Element == Int {
    fileprivate func containsRange(_ offset: Int, _ length: Int) -> Bool {
        offset >= lowerBound && offset <= upperBound && offset + length <= upperBound
    }
}
