internal import kernel
import Darwin
import Foundation
import Substrate

func kernelSlice(_ pointer: UnsafePointer<CChar>) -> kernel_slice {
    unsafe kernel_slice(
        ptr: unsafe UnsafeRawPointer(pointer).assumingMemoryBound(to: UInt8.self),
        len: unsafe strlen(pointer),
    )
}

func kernelText(
    _ pointer: UnsafePointer<UInt8>?,
    length: Int,
    encoding: kernel_name_encoding = kernel_name_encoding(KERNEL_NAME_ENCODING_UTF8),
) -> String? {
    guard let pointer = unsafe pointer else { return nil }

    let bytes = unsafe UnsafeBufferPointer(start: pointer, count: length)
    if encoding == kernel_name_encoding(KERNEL_NAME_ENCODING_CP437) {
        return unsafe CP437.decode(bytes)
    }
    if let text = unsafe String(bytes: bytes, encoding: .utf8) {
        return text
    }
    return unsafe CP437.decode(bytes)
}

private func fileSourceBox(_ user: UnsafeMutableRawPointer?) -> KernelDescriptorBox? {
    guard let user = unsafe user else { return nil }

    return unsafe Unmanaged<KernelDescriptorBox>.fromOpaque(user).takeUnretainedValue()
}

private func fileSourceRead(
    _ user: UnsafeMutableRawPointer?,
    _ offset: UInt64,
    _ out: UnsafeMutablePointer<kernel_out>?,
) -> kernel_status {
    guard let box = unsafe fileSourceBox(user),
          let out = unsafe out,
          let destination = unsafe out.pointee.ptr,
          offset <= UInt64(Int64.max)
    else { return KERNEL_STATUS_INVALID_CALL }

    let descriptor = unsafe box.descriptor
    let capacity = unsafe Int(out.pointee.capacity)
    var count: Int
    repeat {
        count = unsafe pread(descriptor, destination, capacity, off_t(bitPattern: offset))
    } while count < 0 && errno == EINTR
    guard count >= 0 else { return KERNEL_STATUS_IO_FAILURE }

    unsafe out.pointee.used = count
    return KERNEL_STATUS_OK
}

private func fileSourceSize(
    _ user: UnsafeMutableRawPointer?,
    _ outSize: UnsafeMutablePointer<UInt64>?,
) -> kernel_status {
    guard let box = unsafe fileSourceBox(user), let outSize = unsafe outSize else {
        return KERNEL_STATUS_INVALID_CALL
    }

    let descriptor = unsafe box.descriptor
    var status = stat()
    guard fileStatus(descriptor, &status) == 0 else { return KERNEL_STATUS_IO_FAILURE }

    unsafe outSize.pointee = UInt64(status.st_size)
    return KERNEL_STATUS_OK
}

private func fileStatus(_ descriptor: Int32, _ status: inout stat) -> Int32 {
    var result: Int32
    repeat {
        result = unsafe fstat(descriptor, &status)
    } while result != 0 && errno == EINTR
    return result
}

private func fileSourceClose(_ user: UnsafeMutableRawPointer?) {
    unsafe fileSourceBox(user)?.close()
}

private func openFile(_ path: String) -> Int32 {
    var descriptor: Int32
    repeat {
        descriptor = path.withCString { unsafe Darwin.open($0, O_RDONLY) }
    } while descriptor < 0 && errno == EINTR
    return descriptor
}

private let fileSourceVtable = unsafe kernel_source_vtable(
    read: fileSourceRead,
    size: fileSourceSize,
    close: fileSourceClose,
)

@unsafe
private final class KernelContextBox: Sendable {
    nonisolated(unsafe) let context: OpaquePointer?

    init(_ context: OpaquePointer?) {
        unsafe self.context = context
    }
}

@unsafe
private final class KernelDescriptorBox: Sendable {
    nonisolated(unsafe) var descriptor: Int32

    init(_ descriptor: Int32) {
        unsafe self.descriptor = descriptor
    }

    func close() {
        let descriptor = unsafe self.descriptor
        unsafe self.descriptor = -1
        if descriptor >= 0 {
            Darwin.close(descriptor)
        }
    }
}

@unsafe
private final class KernelSliceBox: Sendable {
    nonisolated(unsafe) let value: UnsafeMutableBufferPointer<kernel_slice>

    init(_ value: UnsafeMutableBufferPointer<kernel_slice>) {
        unsafe self.value = value
    }
}

@unsafe
private struct BorrowedImage: Sendable {
    // periphery:ignore
    nonisolated(unsafe) let storage: NSObject?
    nonisolated(unsafe) let pointer: UnsafePointer<UInt8>
    let count: Int
}

@unsafe
private func borrowedBytes(_ data: Data) -> BorrowedImage {
    if data.isEmpty {
        return unsafe BorrowedImage(storage: nil, pointer: StaticEmptyBytes.address, count: 0)
    }
    let bridged = data as NSData
    return unsafe BorrowedImage(
        storage: bridged,
        pointer: UnsafeRawPointer(bridged.bytes).assumingMemoryBound(to: UInt8.self),
        count: bridged.length,
    )
}

private enum StaticEmptyBytes {
    nonisolated(unsafe) static let address: UnsafePointer<UInt8> = {
        let storage = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        unsafe storage.initialize(to: 0)
        return unsafe UnsafePointer(storage)
    }()
}

private func kernelOpenDeep<T: Sendable>(
    _ body: @escaping @Sendable () -> T,
) throws -> T {
    try DeepThread.run(
        name: "dev.rebis.transform.kernel.open",
        stackBytes: Int(clamping: StdKitExecutionPreferences.clampedWorkerStackBytes(
            StdKitExecutionPreferences.shared.workerStackBytes,
        )),
        body,
    )
}

enum KernelClient {
    private static let openGrowthRounds = 5
    private static let storedPayloadCeiling: UInt64 = 1 << 30

    enum Source {
        case image(Data)
        case file(URL)
        case volumes([Data])
    }

    static func open(
        _ source: Source,
        password: String?,
        hint: kernel_format,
        limit: UInt64 = 0,
        extra: Int = 0,
        context: inout OpaquePointer?,
        scratch: inout UnsafeMutableRawPointer?,
        volumes: inout UnsafeMutableBufferPointer<kernel_slice>?,
        retained: inout [NSObject],
    ) throws -> kernel_format? {
        var capacity: Int
        switch source {
        case let .image(data):
            capacity = (64 * 1_024) + (data.count / 2) + extra

        case let .file(url):
            try Emission.recover(at: url)
            let size = try fileSize(at: url, limit: limit)
            capacity = (64 * 1_024) + Int(clamping: size) + extra

        case let .volumes(parts):
            capacity = (64 * 1_024) + (parts[0].count * 2) + (8 * 1_024 * 1_024) + extra
        }
        capacity = max(capacity, 1)

        var status = KERNEL_STATUS_INSUFFICIENT_CAPACITY
        var format = KERNEL_FORMAT_UNKNOWN
        var lastPeak = 0

        for _ in 0 ..< openGrowthRounds where status == KERNEL_STATUS_INSUFFICIENT_CAPACITY {
            guard let round = unsafe malloc(capacity) else { throw allocationFailure }

            var newContext: OpaquePointer?
            status = unsafe kernel_context_create(
                kernel_arena(ptr: round.assumingMemoryBound(to: UInt8.self), capacity: capacity),
                &newContext,
            )
            if status != KERNEL_STATUS_OK {
                unsafe free(round)
                break
            }

            var newVolumes: UnsafeMutableBufferPointer<kernel_slice>?
            var newRetained: [NSObject] = []
            let opened: (status: kernel_status, format: kernel_format)
            do {
                opened = try unsafe openRound(
                    source,
                    context: newContext,
                    password: password,
                    hint: hint,
                    volumes: &newVolumes,
                    retained: &newRetained,
                )
            } catch {
                unsafe kernel_context_destroy(newContext)
                unsafe free(round)
                unsafe newVolumes?.deallocate()
                throw error
            }

            status = opened.status
            format = opened.format

            if status == KERNEL_STATUS_INSUFFICIENT_CAPACITY {
                lastPeak = unsafe kernel_context_workspace_peak(newContext)
                unsafe kernel_context_destroy(newContext)
                unsafe free(round)
                unsafe newVolumes?.deallocate()
                capacity = max(lastPeak + extra, capacity * 2)
                continue
            }
            if status != KERNEL_STATUS_OK {
                unsafe kernel_context_destroy(newContext)
                unsafe free(round)
                unsafe newVolumes?.deallocate()
                if let refusal = try refuse(status: status, format: format, peak: lastPeak) {
                    throw refusal
                }
                return nil
            }

            unsafe context = newContext
            unsafe scratch = round
            unsafe volumes = newVolumes
            retained = newRetained
            return opened.format
        }

        if let refusal = try refuse(status: status, format: format, peak: lastPeak) {
            throw refusal
        }
        return nil
    }

    static func close(
        context: OpaquePointer?,
        scratch: UnsafeMutableRawPointer?,
        volumes: UnsafeMutableBufferPointer<kernel_slice>?,
    ) {
        unsafe kernel_context_destroy(context)
        unsafe free(scratch)
        unsafe volumes?.deallocate()
    }

    private static func fileSize(at url: URL, limit: UInt64) throws -> UInt64 {
        var info = stat()
        let descriptor = openFile(url.fileSystemPath)
        guard descriptor >= 0 else {
            throw StdKitError.ioFailure(downstreamStatus: UInt32(bitPattern: errno))
        }

        defer { Darwin.close(descriptor) }
        guard fileStatus(descriptor, &info) == 0 else {
            throw StdKitError.ioFailure(downstreamStatus: UInt32(bitPattern: errno))
        }

        let size = UInt64(info.st_size)
        if limit > 0, size > limit {
            throw StdKitError.resourceLimit(
                "Archive size \(size) bytes exceeds the input ceiling of \(limit) bytes.",
            )
        }
        return size
    }

    private static func openRound(
        _ source: Source,
        context: OpaquePointer?,
        password: String?,
        hint: kernel_format,
        volumes: inout UnsafeMutableBufferPointer<kernel_slice>?,
        retained: inout [NSObject],
    ) throws -> (status: kernel_status, format: kernel_format) {
        let box = unsafe KernelContextBox(context)

        switch source {
        case let .image(data):
            let image = unsafe borrowedBytes(data)
            if let storage = unsafe image.storage {
                retained.append(storage)
            }
            return try kernelOpenDeep {
                var format = KERNEL_FORMAT_UNKNOWN
                let status = unsafe withSecret(password) { secret in
                    var request = unsafe kernel_open_image_request(
                        kernel_slice(ptr: image.pointer, len: image.count),
                        hint,
                        secret,
                    )
                    return unsafe kernel_open(box.context, &request, &format)
                }
                return (status: status, format: format)
            }

        case let .file(url):
            let descriptor = openFile(url.fileSystemPath)
            guard descriptor >= 0 else {
                throw StdKitError.ioFailure(downstreamStatus: UInt32(bitPattern: errno))
            }

            let source = unsafe KernelDescriptorBox(descriptor)
            defer { unsafe source.close() }
            return try kernelOpenDeep {
                var format = KERNEL_FORMAT_UNKNOWN
                let status = unsafe withSecret(password) { secret in
                    withUnsafePointer(to: fileSourceVtable) { vtable in
                        var request = unsafe kernel_open_stream_request(
                            kernel_stream(
                                vtable: vtable,
                                user: unsafe Unmanaged.passUnretained(source).toOpaque(),
                            ),
                            hint,
                            secret,
                        )
                        return unsafe kernel_open(box.context, &request, &format)
                    }
                }
                return (status: status, format: format)
            }

        case let .volumes(parts):
            let slices = UnsafeMutableBufferPointer<kernel_slice>.allocate(capacity: parts.count)
            for (index, part) in parts.enumerated() {
                let image = part as NSData
                retained.append(image)
                unsafe slices[index] = kernel_slice(
                    ptr: UnsafeRawPointer(image.bytes).assumingMemoryBound(to: UInt8.self),
                    len: image.length,
                )
            }

            let sliceBox = unsafe KernelSliceBox(slices)
            let opened: (status: kernel_status, format: kernel_format)
            do {
                opened = try kernelOpenDeep {
                    var format = KERNEL_FORMAT_UNKNOWN
                    let status = unsafe withSecret(password) { secret in
                        var request = unsafe kernel_open_volumes_request(
                            unsafe kernel_slices(
                                ptr: unsafe sliceBox.value.baseAddress,
                                count: unsafe sliceBox.value.count,
                            ),
                            secret,
                        )
                        return unsafe kernel_open(box.context, &request, &format)
                    }
                    return (status: status, format: format)
                }
            } catch {
                unsafe slices.deallocate()
                throw error
            }

            guard opened.status == KERNEL_STATUS_OK else {
                unsafe slices.deallocate()
                return opened
            }

            unsafe volumes = slices
            return opened
        }
    }

    private static func refuse(
        status: kernel_status,
        format: kernel_format,
        peak: Int = 0,
    ) throws -> StdKitError? {
        if status == KERNEL_STATUS_UNSUPPORTED || status == KERNEL_STATUS_INVALID_DATA,
           format == KERNEL_FORMAT_UNKNOWN {
            return nil
        }

        if format == KERNEL_FORMAT_RAR {
            if status == KERNEL_STATUS_UNSUPPORTED {
                return .passwordRequired()
            }
            if status == KERNEL_STATUS_INTEGRITY_FAILURE || status == KERNEL_STATUS_INVALID_DATA {
                return .wrongPassword()
            }
        }

        if status == KERNEL_STATUS_UNSUPPORTED {
            return .unsupportedOperation("The container uses an unsupported feature.")
        }
        throw kernelError(status, peak: peak)
    }

    private static func withSecret<T>(
        _ password: String?,
        _ body: (kernel_slice) -> T,
    ) -> T {
        var secrets = password.map { [UInt8]($0.utf8) } ?? []
        defer { secrets.zeroize() }
        return secrets.withUnsafeBufferPointer { bytes in
            unsafe body(kernel_slice(ptr: bytes.baseAddress, len: bytes.count))
        }
    }
}

extension KernelClient {
    static func kernelError(
        _ status: kernel_status,
        peak: Int = 0,
        context: String = "the kernel call",
    ) -> StdKitError {
        switch status {
        case KERNEL_STATUS_INVALID_CALL:
            .invalidCall(context)

        case KERNEL_STATUS_UNSUPPORTED:
            .unsupportedOperation(context)

        case KERNEL_STATUS_INSUFFICIENT_CAPACITY:
            .insufficientCapacity(required: UInt64(peak), available: 0)

        case KERNEL_STATUS_INVALID_DATA:
            .invalidData(context)

        case KERNEL_STATUS_INTEGRITY_FAILURE:
            .integrityFailure(context)

        case KERNEL_STATUS_IO_FAILURE:
            .ioFailure(downstreamStatus: nil)

        case KERNEL_STATUS_RESOURCE_LIMIT:
            .resourceLimit(context)

        case KERNEL_STATUS_CANCELLED:
            .cancelled()

        default:
            .internalFailure("\(context) ended with kernel status \(status.rawValue).")
        }
    }

    static var emptyBytes: UnsafePointer<UInt8> { unsafe StaticEmptyBytes.address }

    static var allocationFailure: StdKitError {
        .resourceLimit("The kernel could not allocate its scratch buffer.")
    }

    struct Listing: Sendable {
        var format: kernel_format
        var entries: [StdKitInspectedEntry]

        var isRewritable: Bool {
            format == KERNEL_FORMAT_ZIP || format == KERNEL_FORMAT_TAR
        }
    }

    fileprivate static func methodName(_ method: UInt16) -> String? {
        var buffer = [CChar](repeating: 0, count: 32)
        var used = 0
        let status = buffer.withUnsafeMutableBufferPointer { pointer in
            var out = unsafe kernel_out(ptr: pointer.baseAddress, capacity: pointer.count, used: 0)
            let result = unsafe kernel_method_name(method, &out)
            used = unsafe out.used
            return result
        }
        guard status == KERNEL_STATUS_OK, used > 0 else { return nil }

        return unsafe String(
            bytes: buffer.withUnsafeBytes { raw in
                unsafe UnsafeBufferPointer(
                    start: raw.assumingMemoryBound(to: UInt8.self).baseAddress,
                    count: used,
                )
            },
            encoding: .utf8,
        )
    }

    static func list(
        _ data: Data,
        password: String? = nil,
        hint: kernel_format = KERNEL_FORMAT_UNKNOWN,
    ) throws -> Listing? {
        var context: OpaquePointer?
        var scratch: UnsafeMutableRawPointer?
        var volumes: UnsafeMutableBufferPointer<kernel_slice>?
        var retained: [NSObject] = []
        defer {
            unsafe close(context: context, scratch: scratch, volumes: volumes)
            _ = retained
        }

        guard let format = try unsafe open(
            .image(data),
            password: password,
            hint: hint,
            context: &context,
            scratch: &scratch,
            volumes: &volumes,
            retained: &retained,
        ) else { return nil }

        return try unsafe Listing(format: format, entries: entries(of: context))
    }

    static func list(
        openingFileAt url: URL,
        password: String? = nil,
        hint: kernel_format = KERNEL_FORMAT_UNKNOWN,
        limit: UInt64,
    ) throws -> Listing? {
        var context: OpaquePointer?
        var scratch: UnsafeMutableRawPointer?
        var volumes: UnsafeMutableBufferPointer<kernel_slice>?
        var retained: [NSObject] = []
        defer {
            unsafe close(context: context, scratch: scratch, volumes: volumes)
            _ = retained
        }

        guard let format = try unsafe open(
            .file(url),
            password: password,
            hint: hint,
            limit: limit,
            context: &context,
            scratch: &scratch,
            volumes: &volumes,
            retained: &retained,
        ) else { return nil }

        return try unsafe Listing(format: format, entries: entries(of: context))
    }

    static func list(volumeParts parts: [Data]) throws -> Listing {
        guard parts.count > 1 else {
            throw StdKitError.invalidCall("A volume set lists from its parts; \(parts.count) arrived.")
        }

        var context: OpaquePointer?
        var scratch: UnsafeMutableRawPointer?
        var volumes: UnsafeMutableBufferPointer<kernel_slice>?
        var retained: [NSObject] = []
        defer {
            unsafe close(context: context, scratch: scratch, volumes: volumes)
            _ = retained
        }

        guard let format = try unsafe open(
            .volumes(parts),
            password: nil,
            hint: KERNEL_FORMAT_UNKNOWN,
            context: &context,
            scratch: &scratch,
            volumes: &volumes,
            retained: &retained,
        ) else {
            throw StdKitError.invalidData("The kernel declined the volume set.")
        }

        return try unsafe Listing(format: format, entries: entries(of: context))
    }

    static func readEntry(
        _ data: Data,
        ordinal: UInt64,
        ceiling: UInt64,
        context label: String,
    ) throws -> Data? {
        var context: OpaquePointer?
        var scratch: UnsafeMutableRawPointer?
        var volumes: UnsafeMutableBufferPointer<kernel_slice>?
        var retained: [NSObject] = []
        defer {
            unsafe close(context: context, scratch: scratch, volumes: volumes)
            _ = retained
        }

        guard try unsafe open(
            .image(data),
            password: nil,
            hint: KERNEL_FORMAT_UNKNOWN,
            context: &context,
            scratch: &scratch,
            volumes: &volumes,
            retained: &retained,
        ) != nil else { return nil }
        guard let view = unsafe entryView(context, ordinal: ordinal) else {
            throw StdKitError.invalidData("\(label): the kernel has no entry at ordinal \(ordinal).")
        }

        let entry = unsafe view.entry
        let size = unsafe entry.uncompressed_size
        guard unsafe entry.kind == KERNEL_ENTRY_FILE, unsafe entry.size_known,
              !(unsafe entry.is_encrypted), unsafe entry.compression_method == 0,
              unsafe view.payload.ptr != nil
        else {
            throw StdKitError.invalidData(
                "\(label): ordinal \(ordinal) is not a stored file the kernel can serve.",
            )
        }
        guard size <= ceiling else {
            throw StdKitError.resourceLimit(
                "\(label): \(size) bytes for ordinal \(ordinal) exceeds the allocation ceiling of \(ceiling) bytes.",
            )
        }
        guard unsafe view.payload.len == size else {
            throw StdKitError.invalidData(
                "\(label): ordinal \(ordinal) does not serve its recorded size of \(size) bytes; it serves \(unsafe view.payload.len).",
            )
        }

        return unsafe Data(bytes: unsafe view.payload.ptr, count: unsafe view.payload.len)
    }

    static func entries(of context: OpaquePointer?) throws -> [StdKitInspectedEntry] {
        var probe = unsafe kernel_entry_page()
        let probed = unsafe kernel_page(context, &probe)
        guard probed == KERNEL_STATUS_OK else {
            throw kernelError(probed, context: "the kernel page read")
        }

        let total = unsafe Int(clamping: probe.total)
        guard total > 0 else { return [] }

        let views = UnsafeMutableBufferPointer<kernel_entry_view>.allocate(capacity: total)
        defer { unsafe views.deallocate() }

        var page = unsafe kernel_entry_page()
        unsafe page.first = 0
        unsafe page.entries = views.baseAddress
        unsafe page.capacity = total
        let status = unsafe kernel_page(context, &page)
        guard status == KERNEL_STATUS_OK else {
            throw kernelError(status, context: "the kernel page fill")
        }

        let count = unsafe Int(clamping: page.count)
        guard count <= total else {
            throw StdKitError.invalidData("the kernel returned more entries than the page advertised.")
        }

        var listed: [StdKitInspectedEntry] = []
        listed.reserveCapacity(count)
        for index in 0 ..< count {
            guard let inspected = unsafe StdKitInspectedEntry(unsafe views[index].entry) else {
                throw StdKitError.invalidData("an entry in the archive has a name that is not valid UTF-8.")
            }

            listed.append(inspected)
        }

        return listed
    }

    static func entryView(_ context: OpaquePointer?, ordinal: UInt64) -> kernel_entry_view? {
        guard ordinal <= UInt64(Int.max) else { return nil }

        var view = unsafe kernel_entry_view()
        var filled = 0
        let status = withUnsafeMutablePointer(to: &view) { pointer in
            var page = unsafe kernel_entry_page()
            unsafe page.first = Int(ordinal)
            unsafe page.entries = pointer
            unsafe page.capacity = 1
            let result = unsafe kernel_page(context, &page)
            filled = unsafe page.count
            return result
        }

        guard status == KERNEL_STATUS_OK, filled == 1 else { return nil }

        return unsafe view
    }

    static func storedView(
        _ context: OpaquePointer?,
        ordinal: Int,
        expectName: String,
        expectedSize: UInt64?,
    ) -> kernel_entry_view? {
        guard ordinal >= 0, let view = unsafe entryView(context, ordinal: UInt64(ordinal)) else { return nil }

        let entry = unsafe view.entry
        guard unsafe entry.kind == KERNEL_ENTRY_FILE, unsafe entry.size_known,
              !(unsafe entry.is_encrypted), unsafe entry.compression_method == 0,
              unsafe entry.name.len > 0, unsafe view.payload.ptr != nil,
              let name = unsafe kernelText(
                  unsafe entry.name.ptr,
                  length: unsafe entry.name.len,
                  encoding: unsafe entry.name_encoding,
              ), name == expectName
        else { return nil }

        let size = unsafe entry.uncompressed_size
        guard expectedSize.map({ $0 == size }) ?? true, size > 0,
              size <= storedPayloadCeiling,
              unsafe view.payload.len == size
        else { return nil }

        return unsafe view
    }

    static func canServe(
        _ context: OpaquePointer?,
        ordinal: Int,
        expectName: String,
        expectedSize: UInt64?,
    ) -> UInt64? {
        unsafe storedView(context, ordinal: ordinal, expectName: expectName, expectedSize: expectedSize)
            .map { unsafe $0.entry.uncompressed_size }
    }

    static func withStoredPayload(
        _ context: OpaquePointer?,
        ordinal: Int,
        expectName: String,
        expectedSize: UInt64?,
        _ body: (Data) throws -> Void,
    ) rethrows -> Bool {
        guard let view = unsafe storedView(
            context,
            ordinal: ordinal,
            expectName: expectName,
            expectedSize: expectedSize,
        ), let payload = unsafe view.payload.ptr
        else { return false }

        try body(unsafe Data(
            bytesNoCopy: UnsafeMutableRawPointer(mutating: payload),
            count: unsafe view.payload.len,
            deallocator: .custom { _, _ in },
        ))
        return true
    }
}

struct StdKitInspectedEntry: Equatable, Sendable {
    var path: String
    var kind: StdKitArchiveEntryKind
    var size: UInt64?
    var compressedSize: UInt64?
    var compressionMethod: String?
    var linkName: String?
    var mode: UInt32?
    var modificationTime: UInt64?
    var isEncrypted: Bool = false

    var listed: StdKitListedEntry {
        StdKitListedEntry(
            name: path,
            kind: kind,
            size: size,
            compressedSize: compressedSize,
            compressionMethod: compressionMethod,
            isDirectory: kind == .directory ? true : nil,
            linkName: linkName,
            modificationTime: modificationTime,
            isEncrypted: isEncrypted,
        )
    }
}

extension StdKitInspectedEntry {
    init?(_ entry: kernel_entry) {
        let kind: StdKitArchiveEntryKind =
            switch unsafe entry.kind {
            case KERNEL_ENTRY_DIRECTORY:
                .directory

            case KERNEL_ENTRY_SYMLINK:
                .symlink

            case KERNEL_ENTRY_HARDLINK:
                .hardlink

            default:
                .file
            }
        let mode = unsafe entry.mode

        let isDirectory = kind == .directory
        guard let path = unsafe kernelText(
            unsafe entry.name.ptr,
            length: unsafe entry.name.len,
            encoding: unsafe entry.name_encoding,
        ) else {
            return nil
        }

        self.init(
            path: path,
            kind: kind,
            size: isDirectory ? 0 : (unsafe entry.size_known ? unsafe entry.uncompressed_size : nil),
            compressedSize: isDirectory ? 0 : unsafe entry.compressed_size,
            compressionMethod: KernelClient.methodName(unsafe entry.compression_method),
            linkName: unsafe kernelText(unsafe entry.link.ptr, length: unsafe entry.link.len),
            mode: mode == 0 ? nil : mode,
            modificationTime: unsafe entry.modification_time,
            isEncrypted: unsafe entry.is_encrypted,
        )
    }
}

enum StdKitInspection {
    static func entries(
        of container: ArchiveContainer,
        in data: Data,
        password: String? = nil,
    ) throws -> [StdKitInspectedEntry] {
        let expected = container.kernelFormat
        let label = container.profileName
        guard let listing = try KernelClient.list(data, password: password, hint: expected),
              listing.format == expected
        else {
            throw StdKitError.invalidOutput("\(label): the kernel declined the container.")
        }

        return listing.entries
    }

    static func entries(
        of container: ArchiveContainer,
        openingFileAt url: URL,
        password: String? = nil,
        limit: UInt64,
    ) throws -> [StdKitInspectedEntry] {
        let expected = container.kernelFormat
        let label = container.profileName
        guard let listing = try KernelClient.list(
                  openingFileAt: url,
                  password: password,
                  hint: expected,
                  limit: limit,
              ),
              listing.format == expected
        else {
            throw StdKitError.invalidOutput("\(label): the kernel declined the container.")
        }

        return listing.entries
    }
}

enum KernelStoredBatch {
    static func open(
        archive: Data,
        context: inout OpaquePointer?,
        scratch: inout UnsafeMutableRawPointer?,
        volumes: inout UnsafeMutableBufferPointer<kernel_slice>?,
        retained: inout [NSObject],
    ) -> Bool {
        do {
            return try unsafe KernelClient.open(
                .image(archive),
                password: nil,
                hint: KERNEL_FORMAT_UNKNOWN,
                context: &context,
                scratch: &scratch,
                volumes: &volumes,
                retained: &retained,
            ) != nil
        } catch {
            return false
        }
    }

    static func close(
        context: OpaquePointer?,
        scratch: UnsafeMutableRawPointer?,
        volumes: UnsafeMutableBufferPointer<kernel_slice>?,
    ) {
        unsafe KernelClient.close(context: context, scratch: scratch, volumes: volumes)
    }

    static func canServe(
        _ context: OpaquePointer?,
        ordinal: Int,
        expectName: String,
        expectedSize: UInt64?,
    ) -> UInt64? {
        unsafe KernelClient.canServe(
            context,
            ordinal: ordinal,
            expectName: expectName,
            expectedSize: expectedSize,
        )
    }

    static func withPayload(
        _ context: OpaquePointer?,
        ordinal: Int,
        expectName: String,
        expectedSize: UInt64?,
        _ body: (Data) throws -> Void,
    ) rethrows -> Bool {
        try unsafe KernelClient.withStoredPayload(
            context,
            ordinal: ordinal,
            expectName: expectName,
            expectedSize: expectedSize,
            body,
        )
    }
}

private enum CP437 {
    private static let scalars: [UInt16] = [
        0x00C7, 0x00FC, 0x00E9, 0x00E2, 0x00E4, 0x00E0, 0x00E5, 0x00E7,
        0x00EA, 0x00EB, 0x00E8, 0x00EF, 0x00EE, 0x00EC, 0x00C4, 0x00C5,
        0x00C9, 0x00E6, 0x00C6, 0x00F4, 0x00F6, 0x00F2, 0x00FB, 0x00F9,
        0x00FF, 0x00D6, 0x00DC, 0x00A2, 0x00A3, 0x00A5, 0x20A7, 0x0192,
        0x00E1, 0x00ED, 0x00F3, 0x00FA, 0x00F1, 0x00D1, 0x00AA, 0x00BA,
        0x00BF, 0x2310, 0x00AC, 0x00BD, 0x00BC, 0x00A1, 0x00AB, 0x00BB,
        0x2591, 0x2592, 0x2593, 0x2502, 0x2524, 0x2561, 0x2562, 0x2556,
        0x2555, 0x2563, 0x2551, 0x2557, 0x255D, 0x255C, 0x255B, 0x2510,
        0x2514, 0x2534, 0x252C, 0x251C, 0x2500, 0x253C, 0x255E, 0x255F,
        0x255A, 0x2554, 0x2569, 0x2566, 0x2560, 0x2550, 0x256C, 0x2567,
        0x2568, 0x2564, 0x2565, 0x2559, 0x2558, 0x2552, 0x2553, 0x256B,
        0x256A, 0x2518, 0x250C, 0x2588, 0x2584, 0x258C, 0x2590, 0x2580,
        0x03B1, 0x00DF, 0x0393, 0x03C0, 0x03A3, 0x03C3, 0x00B5, 0x03C4,
        0x03A6, 0x0398, 0x03A9, 0x03B4, 0x221E, 0x03C6, 0x03B5, 0x2229,
        0x2261, 0x00B1, 0x2265, 0x2264, 0x2320, 0x2321, 0x00F7, 0x2248,
        0x00B0, 0x2219, 0x00B7, 0x221A, 0x207F, 0x00B2, 0x25A0, 0x00A0,
    ]

    static func decode(_ bytes: UnsafeBufferPointer<UInt8>) -> String {
        var result = ""
        let count = bytes.count
        result.reserveCapacity(count)
        for index in 0 ..< count {
            let byte = unsafe bytes[index]
            let value = byte < 0x80 ? UInt16(byte) : scalars[Int(byte) - 0x80]
            if let scalar = UnicodeScalar(UInt32(value)) {
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }
}
