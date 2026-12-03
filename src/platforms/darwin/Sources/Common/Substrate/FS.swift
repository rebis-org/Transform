public import Foundation
import Darwin

public struct FileSystemError: Error, LocalizedError, Sendable {
    public let verb: String
    public let subject: String
    public let cause: String?

    public init(_ verb: String, _ subject: String = "", cause: String? = nil) {
        self.verb = verb
        self.subject = subject
        self.cause = cause
    }

    public var errorDescription: String? {
        failure(verb, subject.isEmpty ? nil : subject, because: cause)
    }

    public static func notFile(path: String) -> Self {
        .init("open", path, cause: "the path names a directory")
    }

    public static func deleteFailed(path: String, underlying: any Error) -> Self {
        .init("delete", path, cause: cause(underlying))
    }

    public static func directoryCreationFailed(path: String, underlying: any Error) -> Self {
        .init("create directory", path, cause: cause(underlying))
    }

    public static func writeFailed(path: String, underlying: any Error) -> Self {
        .init("write", path, cause: cause(underlying))
    }

    public static func readFailed(path: String, underlying: any Error) -> Self {
        .init("read", path, cause: cause(underlying))
    }

    public static func closeFailed(path: String, underlying: any Error) -> Self {
        .init("close", path, cause: cause(underlying))
    }

    private static func cause(_ underlying: any Error) -> String {
        let error = underlying as NSError
        return "\(error.localizedDescription) [\(error.domain) \(error.code)]"
    }
}

public enum EntryType: Sendable {
    case file, symlink, directory
}

public protocol Volume: Sendable {
    func exists(at path: Path) -> Bool
    func type(at path: Path) -> EntryType?
    func data(at path: Path) throws(FileSystemError) -> Data
    func write(_ data: Data, at path: Path) throws(FileSystemError)
    func createDirectory(at path: Path, createIntermediateDirectories: Bool) throws(FileSystemError)
}

public struct FoundationVolume: Volume {
    public init() {}

    public func exists(at path: Path) -> Bool {
        FileManager.default.fileExists(atPath: path.string)
    }

    public func type(at path: Path) -> EntryType? {
        var metadata = stat()
        guard unsafe Darwin.lstat(path.string, &metadata) == 0 else { return nil }

        switch metadata.st_mode & S_IFMT {
        case S_IFLNK:
            return .symlink

        case S_IFDIR:
            return .directory

        default:
            return .file
        }
    }

    public func data(at path: Path) throws(FileSystemError) -> Data {
        try catching(path: path.string, FileSystemError.readFailed) {
            try Data(contentsOf: path.url)
        }
    }

    public func write(_ data: Data, at path: Path) throws(FileSystemError) {
        try catching(path: path.string, FileSystemError.writeFailed) {
            try data.write(to: path.url)
        }
    }

    public func createDirectory(at path: Path, createIntermediateDirectories: Bool) throws(FileSystemError) {
        do {
            try FileManager.default.createDirectory(
                at: path.url, withIntermediateDirectories: createIntermediateDirectories,
            )
        } catch CocoaError.Code.fileWriteFileExists {
            guard type(at: path) == .directory else {
                throw FileSystemError(
                    "create directory", path.string,
                    cause: "the path names an entry that is not a directory",
                )
            }
        } catch {
            throw FileSystemError.directoryCreationFailed(path: path.string, underlying: error)
        }
    }

    public func delete(at path: Path) throws(FileSystemError) {
        guard type(at: path) != nil else { return }

        do {
            try FileManager.default.removeItem(at: path.url)
        } catch {
            throw FileSystemError.deleteFailed(path: path.string, underlying: error)
        }
    }
}

private func catching<T>(
    path: String,
    _ makeError: (String, any Error) -> FileSystemError,
    _ body: () throws -> T,
) throws(FileSystemError) -> T {
    do {
        return try body()
    } catch {
        throw makeError(path, error)
    }
}

extension Path {
    public func exists(using volume: some Volume = FoundationVolume()) -> Bool {
        volume.exists(at: self)
    }

    public func type(using volume: some Volume = FoundationVolume()) -> EntryType? {
        volume.type(at: self)
    }

    @discardableResult
    public func makeDirectory(
        intermediate: Bool = false, using volume: some Volume = FoundationVolume(),
    ) throws(FileSystemError) -> Path {
        try volume.createDirectory(at: self, createIntermediateDirectories: intermediate)
        return self
    }
}

public struct File: Sendable {
    public let path: Path
    public let volume: any Volume

    public init(path: Path, volume: any Volume) throws(FileSystemError) {
        guard volume.type(at: path) != .directory else {
            throw FileSystemError.notFile(path: path.string)
        }

        self.path = path
        self.volume = volume
    }

    public var url: URL {
        path.url
    }

    public var name: String {
        path.baseName()
    }

    public func read() throws(FileSystemError) -> Data {
        try volume.data(at: path)
    }

    public func write(_ data: Data) throws(FileSystemError) {
        try volume.write(data, at: path)
    }
}

extension File: CustomStringConvertible {
    public var description: String {
        "File(name: \(name), path: \(path.string))"
    }
}

public struct FileSink: ~Copyable, Sendable {
    private let path: Path
    let handle: FileHandle
    private let closed = FileCloseGuard()

    public init(file: File) throws(FileSystemError) {
        try file.volume.write(Data(), at: file.path)
        do {
            handle = try FileHandle(forWritingTo: file.url)
        } catch {
            throw FileSystemError.writeFailed(path: file.path.string, underlying: error)
        }
        path = file.path
    }

    public func write(_ data: Data) throws(FileSystemError) {
        guard !closed.isClosed else {
            throw FileSystemError("write", path.string, cause: "the sink is already closed")
        }

        do {
            try handle.write(contentsOf: data)
        } catch {
            throw FileSystemError.writeFailed(path: path.string, underlying: error)
        }
    }

    public consuming func close() throws(FileSystemError) {
        guard closed.claim() else { return }

        do {
            try handle.close()
        } catch {
            closed.release()
            throw FileSystemError.closeFailed(path: path.string, underlying: error)
        }
    }

    deinit {
        if !closed.isClosed {
            try? handle.close()
        }
    }
}

struct FileCloseGuard: Sendable {
    private let closed = Locked(false)

    var isClosed: Bool {
        closed.withLock { $0 }
    }

    func claim() -> Bool {
        closed.withLock { closed in
            let previous = closed
            closed = true
            return !previous
        }
    }

    func release() {
        closed.withLock { $0 = false }
    }
}
