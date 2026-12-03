public import Foundation
internal import kernel
import Darwin
import Macros

public enum ArchiveLoader {
    public enum Contents: Sendable {
        case image(Format, Data, entries: [StdKitListedEntry])
        case volumeParts(Format, [Data], entries: [StdKitListedEntry])

        public var format: Format {
            switch self {
            case let .image(format, _, _):
                format

            case let .volumeParts(format, _, _):
                format
            }
        }

        public var entries: [StdKitListedEntry] {
            switch self {
            case let .image(_, _, entries):
                entries

            case let .volumeParts(_, _, entries):
                entries
            }
        }

        public var image: Data? {
            guard case let .image(_, data, _) = self else { return nil }

            return data
        }
    }

    public static func detect(at url: URL) throws -> Format? {
        if let set = VolumeSet.set(for: url) { return set.format }

        return try headerFormat(at: url)
    }

    private static func headerFormat(at url: URL) throws -> Format? {
        try Bookmarks.shared.coordinatedRead(at: url) { url in
            HeaderReader.defaultRead(url).flatMap { Format.detect(url: url, header: $0) }
        }
    }

    public static func read(at url: URL, execution: StdKitExecutionPreferences) throws -> Data {
        try Bookmarks.shared.coordinatedRead(at: url) { url in
            try url.archiveInputData(execution: execution)
        }
    }

    public static func load(
        at url: URL,
        execution: StdKitExecutionPreferences,
    ) throws -> Contents? {
        if let group = VolumeSet.set(for: url) {
            if !group.isJoinable {
                let parts = try VolumeSet.readParts(of: group, execution: execution)
                let entries = try StdKitClient().listVolumeArchive(parts: parts)
                return .volumeParts(group.format, parts, entries: entries)
            }

            let data = try Bookmarks.shared.coordinatedRead(at: url) { url in
                try VolumeSet.image(of: group, execution: execution)
                    ?? url.fileContents(limitedTo: execution.maxArchiveInputBytes)
            }
            let entries = try StdKitClient().listArchive(
                group.format,
                sourceData: data,
                execution: execution,
            )
            return .image(group.format, data, entries: entries)
        }

        guard let format = try headerFormat(at: url) else { return nil }

        let data = try read(at: url, execution: execution)
        let entries = try StdKitClient().listArchive(format, sourceData: data, execution: execution)
        return .image(format, data, entries: entries)
    }

    public static func list(
        at url: URL,
        format: Format,
        password: String? = nil,
        execution: StdKitExecutionPreferences,
    ) throws -> [StdKitListedEntry] {
        try Bookmarks.shared.coordinatedRead(at: url) { url in
            try StdKitClient().listArchive(
                format,
                sourceURL: url,
                password: password,
                execution: execution,
            )
        }
    }

    public static func membership(for url: URL) -> Membership? {
        VolumeSet.membership(for: url)
    }
}

@MemberwiseInit
public struct HeaderReader: Sendable {
    public static let window = Signature.window

    public var read: @Sendable (URL) -> Data? = Self.defaultRead

    public static func defaultRead(_ url: URL) -> Data? {
        Bookmarks.withScope(to: url) {
            guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }

            defer { try? handle.close() }
            return try? handle.read(upToCount: window)
        }
    }
}

enum VolumeSet {
    @MemberwiseInit(access: "internal")
    struct Group: Sendable {
        var format: Format
        var members: [URL]
        var isTruncated: Bool = false

        var isJoinable: Bool { format == .zip || format == .sevenZip }

        func readParts(execution: StdKitExecutionPreferences) throws -> [Data] {
            try members.map { try $0.fileContents(limitedTo: execution.maxArchiveInputBytes) }
        }
    }

    private static let memberLimit = 1_000

    static func set(for url: URL) -> Group? {
        let name = url.lastPathComponent
        var members: [URL] = []
        var index = 1

        while index <= memberLimit {
            guard let member = memberName(name, index: index), let part = exists(member, beside: url)
            else { break }

            members.append(part)
            index += 1
        }

        let truncated = index > memberLimit
            && memberName(name, index: memberLimit + 1).flatMap { exists($0, beside: url) } != nil

        let terminal = terminalPart(name, beside: url)

        var schemeFormat = KERNEL_FORMAT_UNKNOWN
        let status = unsafe name.withKernelSlice { slice in
            unsafe kernel_volume_set(slice, members.count, terminal != nil, &schemeFormat)
        }
        guard status == KERNEL_STATUS_OK, let format = portFormat(schemeFormat) else { return nil }

        if let terminal {
            members.append(terminal)
        }
        return Group(format: format, members: members, isTruncated: truncated)
    }

    static func membership(for url: URL) -> Membership? {
        guard let group = set(for: url), !group.isTruncated else { return nil }

        return Membership(members: group.members)
    }

    private static func memberName(_ name: String, index: Int) -> String? {
        unsafe name.withKernelSlice { slice in
            unsafe kernelText { out in
                unsafe kernel_volume_member_name(slice, index, nil, out)
            }
        }
    }

    private static func terminalPart(_ name: String, beside url: URL) -> URL? {
        let spelling = unsafe name.withKernelSlice { slice in
            unsafe kernelText { out in
                unsafe kernel_volume_terminal_name(slice, out)
            }
        }
        guard let spelling else { return nil }

        let candidate = url.deletingLastPathComponent()
            .appending(path: spelling, directoryHint: .notDirectory)
        return FileManager.default.fileExists(atPath: candidate.fileSystemPath) ? candidate : nil
    }

    private static func ordinal(_ name: String) -> Int {
        unsafe name.withKernelSlice { slice in
            unsafe kernel_volume_ordinal(slice)
        }
    }

    private static func portFormat(_ format: kernel_format) -> Format? {
        switch format {
        case KERNEL_FORMAT_ZIP:
            .zip

        case KERNEL_FORMAT_RAR:
            .rar

        case KERNEL_FORMAT_SEVENZIP:
            .sevenZip

        case KERNEL_FORMAT_TAR:
            .tar

        case KERNEL_FORMAT_WIM:
            .wim

        default:
            nil
        }
    }

    private static func exists(_ member: String, beside url: URL) -> URL? {
        let candidate = url.deletingLastPathComponent()
            .appending(path: member, directoryHint: .notDirectory)
        return FileManager.default.fileExists(atPath: candidate.fileSystemPath) ? candidate : nil
    }

    private static func missingRarPart(for url: URL) -> URL? {
        let name = url.lastPathComponent
        let declared = ordinal(name)
        guard declared > 1 else { return nil }

        for index in 1 ..< declared {
            guard let member = memberName(name, index: index) else { break }

            if exists(member, beside: url) == nil {
                return url.deletingLastPathComponent()
                    .appending(path: member, directoryHint: .notDirectory)
            }
        }
        return nil
    }

    private static func sizes(_ group: Group) throws -> (lengths: [Int], total: Int) {
        var lengths: [Int] = []
        lengths.reserveCapacity(group.members.count)
        var total = 0

        for member in group.members {
            let values = try member.resourceValues(forKeys: [.fileSizeKey])
            guard let count = values.fileSize, count >= 0 else {
                throw StdKitError.invalidData(
                    "The \(group.format.rawValue) volume set member \(member.lastPathComponent) has no size.",
                )
            }

            let (summed, overflow) = total.addingReportingOverflow(count)
            guard !overflow else {
                throw StdKitError.resourceLimit("Volume set size exceeds the addressable range.")
            }

            total = summed
            lengths.append(count)
        }
        return (lengths, total)
    }

    private struct Plan {
        let group: Group
        let lengths: [Int]
        let total: Int

        init(group: Group, execution: StdKitExecutionPreferences) throws {
            guard !group.isTruncated else {
                throw StdKitError.resourceLimit(
                    "The \(group.format.rawValue) volume set exceeds the \(memberLimit)-part probe limit.",
                )
            }
            guard group.isJoinable else {
                throw StdKitError.unsupportedOperation(
                    "The \(group.format.rawValue) volume set in \(group.members.count) parts has no joined image; its reads ride the volume walk.",
                )
            }

            let (lengths, total) = try VolumeSet.sizes(group)
            if execution.maxArchiveInputBytes > 0, UInt64(total) > execution.maxArchiveInputBytes {
                throw StdKitError.resourceLimit(
                    "Volume set size \(total) bytes exceeds the input ceiling of \(execution.maxArchiveInputBytes) bytes.",
                )
            }
            guard total > 0 else {
                throw StdKitError.invalidData("The \(group.format.rawValue) volume set is empty.")
            }

            self.group = group
            self.lengths = lengths
            self.total = total
        }

        @unsafe func fill(_ base: UnsafeMutableRawPointer, execution: StdKitExecutionPreferences) throws {
            var offset = 0
            for (member, length) in zip(group.members, lengths) {
                let part = try member.fileContents(limitedTo: execution.maxArchiveInputBytes)
                guard part.count == length else {
                    throw StdKitError.invalidData(
                        "The \(group.format.rawValue) volume set member \(member.lastPathComponent) changed size while the set was read.",
                    )
                }

                if length > 0 {
                    unsafe part.withUnsafeBytes { source in
                        guard let source = source.baseAddress else { return }

                        unsafe memcpy(base + offset, source, length)
                    }
                }
                offset += length
            }
        }

        @unsafe func join(_ base: UnsafeMutableRawPointer) throws -> Data {
            let slices = UnsafeMutableBufferPointer<kernel_slice>.allocate(capacity: lengths.count)
            defer { unsafe slices.deallocate() }

            var offset = 0
            for (index, length) in lengths.enumerated() {
                unsafe slices[index] = kernel_slice(
                    ptr: UnsafeRawPointer(base + offset).assumingMemoryBound(to: UInt8.self),
                    len: length,
                )
                offset += length
            }
            let kernelSlices = unsafe kernel_slices(ptr: slices.baseAddress, count: slices.count)

            var sized = unsafe kernel_out(ptr: nil, capacity: 0, used: 0)
            var status = unsafe kernel_volumes_image(kernelSlices, &sized)
            let required = unsafe sized.used
            guard status == KERNEL_STATUS_INSUFFICIENT_CAPACITY, required > 0 else {
                throw VolumeSet.refusal(group: group, status: status)
            }
            guard required <= total else {
                throw VolumeSet.refusal(group: group, status: KERNEL_STATUS_RESOURCE_LIMIT)
            }

            var out = unsafe kernel_out(ptr: base, capacity: total, used: 0)
            status = unsafe kernel_volumes_image(kernelSlices, &out)
            guard status == KERNEL_STATUS_OK, unsafe out.used <= total else {
                throw VolumeSet.refusal(group: group, status: status)
            }

            return unsafe Data(
                bytesNoCopy: base,
                count: unsafe out.used,
                deallocator: .custom { pointer, _ in
                    unsafe pointer.deallocate()
                },
            )
        }
    }

    private static func plan(
        at url: URL,
        execution: StdKitExecutionPreferences,
    ) throws -> Plan? {
        guard let group = set(for: url) else { return nil }

        return try Plan(group: group, execution: execution)
    }

    private static func materialize(_ plan: Plan, execution: StdKitExecutionPreferences) throws -> Data {
        let image = UnsafeMutableRawBufferPointer.allocate(
            byteCount: plan.total,
            alignment: MemoryLayout<UInt64>.alignment,
        )
        var handedOver = false
        defer { if !handedOver { unsafe image.deallocate() } }

        guard let base = image.baseAddress else {
            throw StdKitError.invalidData("The \(plan.group.format.rawValue) volume set is empty.")
        }

        try unsafe plan.fill(base, execution: execution)
        let joined = try unsafe plan.join(base)
        handedOver = true
        return joined
    }

    static func image(at url: URL, execution: StdKitExecutionPreferences) throws -> Data? {
        guard let plan = try plan(at: url, execution: execution) else { return nil }

        return try materialize(plan, execution: execution)
    }

    static func image(of group: Group, execution: StdKitExecutionPreferences) throws -> Data? {
        let plan = try Plan(group: group, execution: execution)
        return try materialize(plan, execution: execution)
    }

    static func readParts(of group: Group, execution: StdKitExecutionPreferences) throws -> [Data] {
        guard !group.isTruncated else {
            throw StdKitError.resourceLimit(
                "The \(group.format.rawValue) volume set exceeds the \(memberLimit)-part probe limit.",
            )
        }

        return try group.readParts(execution: execution)
    }

    static func volumeParts(at url: URL, execution: StdKitExecutionPreferences) throws -> [Data] {
        if let group = set(for: url), !group.isJoinable {
            return try readParts(of: group, execution: execution)
        }

        if url.pathExtension.lowercased() == "rar", let missing = missingRarPart(for: url) {
            throw StdKitError.invalidData(
                "The RAR volume set is missing \(missing.lastPathComponent); restore it beside the other parts.",
            )
        }
        return []
    }

    private static func refusal(group: Group, status: kernel_status) -> StdKitError {
        switch status {
        case KERNEL_STATUS_INVALID_CALL, KERNEL_STATUS_INVALID_DATA:
            .invalidData("The \(group.format.rawValue) volume set in \(group.members.count) parts is malformed.")

        case KERNEL_STATUS_RESOURCE_LIMIT:
            .resourceLimit("The \(group.format.rawValue) volume set exceeds the supported size.")

        case KERNEL_STATUS_UNSUPPORTED:
            .unsupportedOperation("The \(group.format.rawValue) volume set uses a split form the kernel cannot join.")

        default:
            .ioFailure(downstreamStatus: UInt32(status.rawValue))
        }
    }

    static func creationPartURLs(destination: URL, format: Format, count: Int) throws -> [URL] {
        guard count > 1 else {
            throw StdKitError.invalidCall("A split set names its parts from a count above one; \(count) arrived.")
        }
        guard format.hasVolumeScheme else {
            throw StdKitError.unsupportedOperation("Split creation is unsupported for \(format.rawValue) archives.")
        }

        let directory = destination.deletingLastPathComponent()
        let head = try creationHead(destination: destination, format: format)

        var urls: [URL] = []
        urls.reserveCapacity(count)
        for index in 1 ... count {
            let keepsDestination = (format == .zip && index == count)
                || (format == .wim && index == 1)
            if keepsDestination {
                urls.append(destination)
                continue
            }
            guard let member = memberName(head, index: index) else {
                throw StdKitError.invalidCall("The \(format.rawValue) scheme does not spell part \(index) of \(head).")
            }

            urls.append(directory.appending(path: member, directoryHint: .notDirectory))
        }
        return urls
    }

    private static func creationHead(destination: URL, format: Format) throws -> String {
        let name = destination.lastPathComponent
        guard let suffix = format.volumeHeadSuffix else { return name }
        guard !format.volumeHeadKeepsExtension else { return name + suffix }

        let extensionText = "." + format.preferredExtension
        guard name.lowercased().hasSuffix(extensionText) else {
            throw StdKitError.invalidCall(
                "The \(format.rawValue) destination \(name) does not carry the \(extensionText) suffix.",
            )
        }

        return String(name.dropLast(extensionText.count)) + suffix
    }
}

public enum ArchiveParts {
    public static func urls(
        destination: URL,
        format: Format,
        count: Int,
    ) throws -> [URL] {
        try VolumeSet.creationPartURLs(destination: destination, format: format, count: count)
    }
}

@MemberwiseInit(access: "internal")
public struct Membership: Sendable {
    public let members: [URL]
}
