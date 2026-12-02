internal import kernel
import Darwin
import Foundation
import Library
import Substrate

@unsafe
struct StdKitCallArena: ~Copyable {
    private var nodes: [StdKitNodeRef]
    private var allocations: [UnsafeMutableRawPointer]
    private var secretAllocations: [(pointer: UnsafeMutableRawPointer, count: Int)]

    private var retainedSources: [NSData]

    init() {
        unsafe nodes = []
        unsafe allocations = []
        unsafe secretAllocations = []
        unsafe retainedSources = []
    }

    deinit {
        unsafe nodes.forEach { node in unsafe node.deallocate() }
        for unsafe secret in unsafe secretAllocations {
            unsafe UnsafeMutableRawBufferPointer(start: secret.pointer, count: secret.count).zeroize()
        }
        unsafe allocations.forEach { allocation in unsafe allocation.deallocate() }
    }

    private mutating func makeNode() -> StdKitNodeRef {
        let node = StdKitNodeRef.allocate(capacity: 1)
        unsafe node.initialize(to: stdk_node())
        unsafe node.pointee.structure_size = UInt32(MemoryLayout<stdk_node>.size)
        unsafe nodes.append(node)
        return unsafe node
    }

    private mutating func copy(_ data: Data, secret: Bool = false) -> (pointer: UnsafeMutablePointer<UInt8>?, count: Int) {
        guard !data.isEmpty else { return (nil, 0) }

        let raw = UnsafeMutableRawPointer.allocate(byteCount: data.count, alignment: 1)
        unsafe allocations.append(raw)
        if secret {
            unsafe secretAllocations.append((raw, data.count))
        }
        unsafe data.copyBytes(to: raw.assumingMemoryBound(to: UInt8.self), count: data.count)
        return (unsafe raw.assumingMemoryBound(to: UInt8.self), data.count)
    }

    private mutating func node(_ id: StdKitID? = nil, fill: (StdKitNodeRef) -> Void = { _ in }) -> StdKitNodeRef {
        let node = unsafe makeNode()
        if let id {
            unsafe node.pointee.id.low = id.low
            unsafe node.pointee.id.high = id.high
        }
        unsafe fill(node)
        return unsafe node
    }

    mutating func plainNode() -> StdKitNodeRef {
        unsafe makeNode()
    }

    mutating func diagnosticNode(_ id: StdKitID) -> StdKitNodeRef {
        unsafe node(id)
    }

    mutating func profileNode(_ id: StdKitID) -> StdKitNodeRef {
        unsafe node(.profile) { node in
            unsafe node.pointee.value_low = id.low
            unsafe node.pointee.value_high = id.high
        }
    }

    mutating func cryptoProfileNode() -> StdKitNodeRef {
        unsafe node(.cryptoProfileParam) { node in
            unsafe node.pointee.value_low = StdKitID.cryptoProfile.low
            unsafe node.pointee.value_high = StdKitID.cryptoProfile.high
        }
    }

    mutating func planningBoundNode(_ bound: UInt64) -> StdKitNodeRef {
        unsafe node(.planningBound) { unsafe $0.pointee.value_low = bound }
    }

    private mutating func borrow(_ data: Data) -> (pointer: UnsafeMutablePointer<UInt8>?, count: Int) {
        guard !data.isEmpty else { return (nil, 0) }

        let bridged = data as NSData
        unsafe retainedSources.append(bridged)
        let raw = unsafe UnsafeMutableRawPointer(mutating: bridged.bytes)
        return (unsafe raw.assumingMemoryBound(to: UInt8.self), data.count)
    }

    mutating func sourceSpan(_ data: Data) -> StdKitNodeRef {
        let bytes = unsafe borrow(data)
        return unsafe node(.source) { node in
            unsafe Self.setBytes(node, pointer: bytes.pointer, capacity: bytes.count, length: bytes.count)
        }
    }

    mutating func emptySource() -> StdKitNodeRef {
        unsafe node(.source)
    }

    mutating func sinkSpan(_ buffer: UnsafeMutableBufferPointer<UInt8>) -> StdKitNodeRef {
        unsafe node(.sink) { node in
            unsafe Self.setBytes(node, pointer: buffer.baseAddress, capacity: buffer.count, length: 0)
        }
    }

    mutating func targetCommandNode(_ id: StdKitID) -> StdKitNodeRef {
        unsafe node(.targetCommand) { node in
            unsafe node.pointee.value_low = id.low
            unsafe node.pointee.value_high = id.high
        }
    }

    mutating func scalarParam(
        family: UInt16,
        ordinal: UInt32,
        value: UInt64,
        commandMask: UInt32,
    ) -> StdKitNodeRef {
        unsafe param(
            selector: stdkSelector(
                family: family,
                ordinal: ordinal,
                encoding: StdKitEncoding(representation: .scalarWords, cardinality: .singleton, direction: .in),
                commandMask: commandMask,
            ),
        ) { node in
            unsafe node.pointee.value_low = value
        }
    }

    mutating func bytesParam(
        family: UInt16,
        ordinal: UInt32,
        data: Data,
        commandMask: UInt32,
        direction: StdKitDirection = .inOut,
    ) -> StdKitNodeRef {
        let bytes = unsafe copy(data, secret: family == StdKitParameterFamily.crypto)
        return unsafe param(
            selector: stdkSelector(
                family: family,
                ordinal: ordinal,
                encoding: StdKitEncoding(representation: .bytes, cardinality: .singleton, direction: direction),
                commandMask: commandMask,
            ),
        ) { node in
            unsafe Self.setBytes(node, pointer: bytes.pointer, capacity: bytes.count, length: bytes.count)
        }
    }

    private static func setBytes(
        _ node: StdKitNodeRef,
        pointer: UnsafeMutablePointer<UInt8>?,
        capacity: Int,
        length: Int,
    ) {
        unsafe node.pointee.bytes = pointer
        unsafe node.pointee.byte_capacity = UInt64(capacity)
        unsafe node.pointee.byte_length = UInt64(length)
    }

    private mutating func param(
        selector: UInt64,
        fill: (StdKitNodeRef) -> Void,
    ) -> StdKitNodeRef {
        unsafe node(.parameter) { node in
            unsafe node.pointee.value_high = selector
            unsafe fill(node)
        }
    }

    mutating func volumeParam(data: Data) -> StdKitNodeRef {
        let bytes = unsafe copy(data)
        return unsafe param(
            selector: stdkSelector(
                family: StdKitParameterFamily.archive,
                ordinal: StdKitArchiveParameter.archiveVolumes,
                encoding: StdKitEncoding(representation: .bytes, cardinality: .repeated, direction: .in),
                commandMask: StdKitCommandMask.query | StdKitCommandMask.read,
            ),
        ) { node in
            unsafe Self.setBytes(node, pointer: bytes.pointer, capacity: bytes.count, length: bytes.count)
        }
    }

    mutating func responseVolumePart(capacity: Int) -> StdKitNodeRef {
        unsafe responseBytesParam(
            family: StdKitParameterFamily.archive,
            ordinal: StdKitArchiveParameter.archiveVolumes,
            capacity: capacity,
            cardinality: .repeated,
        )
    }

    mutating func responseBytesParam(
        family: UInt16,
        ordinal: UInt32,
        capacity: Int,
        cardinality: StdKitCardinality = .singleton,
    ) -> StdKitNodeRef {
        let bytes = UnsafeMutableRawPointer.allocate(byteCount: max(capacity, 1), alignment: 1)
        unsafe allocations.append(bytes)
        return unsafe param(
            selector: stdkSelector(
                family: family,
                ordinal: ordinal,
                encoding: StdKitEncoding(representation: .bytes, cardinality: cardinality, direction: .out),
                commandMask: StdKitCommandMask.query | StdKitCommandMask.read,
            ),
        ) { node in
            unsafe Self.setBytes(
                node,
                pointer: unsafe bytes.assumingMemoryBound(to: UInt8.self),
                capacity: capacity,
                length: 0,
            )
        }
    }

    mutating func entryParam(children: [StdKitNodeRef]) -> StdKitNodeRef {
        let first = unsafe Self.link(children)
        return unsafe node(.parameter) { node in
            unsafe node.pointee.value_high = stdkSelector(
                family: StdKitParameterFamily.archive,
                ordinal: StdKitArchiveParameter.entry,
                encoding: StdKitEncoding(representation: .nodeChain, cardinality: .repeated, direction: .in),
                commandMask: StdKitCommandMask.query | StdKitCommandMask.write,
            )
            if let first = unsafe first {
                unsafe node.pointee.child = first
            }
        }
    }

    mutating func entryChildScalar(
        ordinal: UInt32,
        value: UInt64,
        commandMask: UInt32,
    ) -> StdKitNodeRef {
        unsafe scalarParam(
            family: StdKitParameterFamily.archive,
            ordinal: ordinal,
            value: value,
            commandMask: commandMask,
        )
    }

    mutating func entryChildBytes(
        ordinal: UInt32,
        data: Data,
        commandMask: UInt32,
        direction: StdKitDirection = .in,
    ) -> StdKitNodeRef {
        unsafe bytesParam(
            family: StdKitParameterFamily.archive,
            ordinal: ordinal,
            data: data,
            commandMask: commandMask,
            direction: direction,
        )
    }

    static func link(_ refs: [StdKitNodeRef]) -> StdKitNodeRef? {
        guard unsafe !refs.isEmpty else { return nil }

        if unsafe refs.count > 1 {
            for index in 0 ..< (unsafe refs.count - 1) {
                unsafe refs[index].pointee.next = refs[index + 1]
            }
        }

        unsafe refs.last?.pointee.next = nil
        return unsafe refs.first
    }
}

@unsafe
struct CallSurface {
    var root: StdKitNodeRef
    var response: StdKitNodeRef?
    var children: [StdKitNodeRef]

    init(_ arena: inout StdKitCallArena, responseChildren: [StdKitNodeRef] = unsafe []) {
        let response = unsafe arena.plainNode()
        let diagnosticRoot = unsafe arena.plainNode()
        var diagnosticChildren: [StdKitNodeRef] = unsafe []
        for id in DiagnosticSlot.ids {
            unsafe diagnosticChildren.append(arena.diagnosticNode(id))
        }
        if let head = unsafe StdKitCallArena.link(diagnosticChildren) {
            unsafe diagnosticRoot.pointee.child = head
        }

        if let head = unsafe StdKitCallArena.link(responseChildren) {
            unsafe response.pointee.child = head
        }
        unsafe root = diagnosticRoot
        unsafe self.response = response
        unsafe children = diagnosticChildren
    }
}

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
        return unsafe CP437.decode(bytes.span)
    }
    if #available(anyAppleOS 26.0, *) {
        if let text = try? unsafe UTF8Span(validating: bytes.span) {
            return String(copying: text)
        }
    } else if let text = unsafe String(bytes: bytes, encoding: .utf8) {
        return text
    }
    return unsafe CP437.decode(bytes.span)
}

func kernelText(
    _ slice: kernel_slice,
    encoding: kernel_name_encoding = kernel_name_encoding(KERNEL_NAME_ENCODING_UTF8),
) -> String? {
    unsafe kernelText(slice.ptr, length: slice.len, encoding: encoding)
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
    _ body: @escaping @Sendable () throws(StdKitError) -> T,
) throws(StdKitError) -> T {
    try DeepThread.run(
        name: "dev.rebis.transform.kernel.open",
        stackBytes: Int(clamping: StdKitExecutionPreferences.clampedWorkerStackBytes(
            StdKitExecutionPreferences.shared.workerStackBytes,
        )),
        body,
    )
}

enum KernelClient {
    fileprivate static let openGrowthRounds = 5
    fileprivate static let storedPayloadCeiling: UInt64 = 1 << 30

    enum Source {
        case image(Data)
        case file(URL)
        case volumes([Data])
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

    fileprivate static func fileSize(at url: URL, limit: UInt64) throws(StdKitError) -> UInt64 {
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

    fileprivate static func openRound(
        _ source: Source,
        context: OpaquePointer?,
        password: String?,
        hint: kernel_format,
        volumes: inout UnsafeMutableBufferPointer<kernel_slice>?,
        retained: inout [NSObject],
    ) throws(StdKitError) -> (status: kernel_status, format: kernel_format) {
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

    fileprivate static func refuse(
        status: kernel_status,
        format: kernel_format,
        peak: Int = 0,
    ) throws(StdKitError) -> StdKitError? {
        if status == KERNEL_STATUS_UNSUPPORTED || status == KERNEL_STATUS_INVALID_DATA,
           format == KERNEL_FORMAT_UNKNOWN {
            return nil
        }

        if format == KERNEL_FORMAT_RAR {
            if status == KERNEL_STATUS_UNSUPPORTED {
                return .passwordRequired()
            }
            if status == KERNEL_STATUS_INTEGRITY_FAILURE {
                return .wrongPassword()
            }
            if status == KERNEL_STATUS_INVALID_DATA {
                return .integrityFailure("The RAR data is damaged.")
            }
        }

        if status == KERNEL_STATUS_UNSUPPORTED {
            return .unsupportedOperation("The container uses an unsupported feature.")
        }
        throw kernelError(status, peak: peak)
    }

    fileprivate static func withSecret<T>(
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
        unsafe kernelText { out in
            unsafe kernel_method_name(method, out)
        }
    }

    static func list(
        _ data: Data,
        password: String? = nil,
        hint: kernel_format = KERNEL_FORMAT_UNKNOWN,
    ) throws(StdKitError) -> Listing? {
        guard let session = try unsafe Session.open(.image(data), password: password, hint: hint) else {
            return nil
        }

        return try unsafe Listing(format: session.format, entries: session.entries)
    }

    static func list(
        openingFileAt url: URL,
        password: String? = nil,
        hint: kernel_format = KERNEL_FORMAT_UNKNOWN,
        limit: UInt64,
    ) throws(StdKitError) -> Listing? {
        guard let session = try unsafe Session.open(
            .file(url),
            password: password,
            hint: hint,
            limit: limit,
        ) else { return nil }

        return try unsafe Listing(format: session.format, entries: session.entries)
    }

    static func list(volumeParts parts: [Data]) throws(StdKitError) -> Listing {
        guard parts.count > 1 else {
            throw StdKitError.invalidCall("A volume set lists from its parts; \(parts.count) arrived.")
        }
        guard let session = try unsafe Session.open(
            .volumes(parts),
            password: nil,
            hint: KERNEL_FORMAT_UNKNOWN,
        ) else {
            throw StdKitError.invalidData("The kernel declined the volume set.")
        }

        return try unsafe Listing(format: session.format, entries: session.entries)
    }

    static func readEntry(
        _ data: Data,
        ordinal: UInt64,
        ceiling: UInt64,
        context label: String,
    ) throws(StdKitError) -> Data? {
        guard let session = try unsafe Session.open(
            .image(data),
            password: nil,
            hint: KERNEL_FORMAT_UNKNOWN,
        ) else { return nil }
        guard let view = unsafe session.entryView(ordinal: ordinal) else {
            throw StdKitError.invalidData("\(label): the kernel has no entry at ordinal \(ordinal).")
        }

        let entry = unsafe view.entry
        let size = unsafe entry.uncompressed_size
        guard unsafe entry.kind == KERNEL_ENTRY_FILE, unsafe entry.size_known,
              !(unsafe entry.is_encrypted), unsafe entry.compression_method == 0,
              unsafe view.payload.ptr != nil
        else { return nil }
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

        return unsafe Data.copying(view.payload)
    }

    static func entries(of context: OpaquePointer?) throws(StdKitError) -> [StdKitInspectedEntry] {
        var probe = unsafe kernel_entry_page()
        let probed = unsafe kernel_page(context, &probe)
        try kernelCheck(probed, context: "the kernel page read")

        let total = unsafe Int(clamping: probe.total)
        guard total > 0 else { return [] }

        let views = UnsafeMutableBufferPointer<kernel_entry_view>.allocate(capacity: total)
        defer { unsafe views.deallocate() }

        var page = unsafe kernel_entry_page()
        unsafe page.first = 0
        unsafe page.entries = views.baseAddress
        unsafe page.capacity = total
        let status = unsafe kernel_page(context, &page)
        try kernelCheck(status, context: "the kernel page fill")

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
              let name = unsafe kernelText(unsafe entry.name, encoding: unsafe entry.name_encoding),
              name == expectName
        else { return nil }

        let size = unsafe entry.uncompressed_size
        guard expectedSize.map({ $0 == size }) ?? true, size > 0,
              size <= storedPayloadCeiling,
              unsafe view.payload.len == size
        else { return nil }

        return unsafe view
    }
}

extension KernelClient {
    @unsafe
    final class Session: @unchecked Sendable {
        let context: OpaquePointer?
        let format: kernel_format

        private let scratch: UnsafeMutableRawPointer?
        private let volumes: UnsafeMutableBufferPointer<kernel_slice>?
        // periphery:ignore
        private let source: Source
        // periphery:ignore
        private let retained: [NSObject]

        private init(
            context: OpaquePointer?,
            format: kernel_format,
            scratch: UnsafeMutableRawPointer?,
            volumes: UnsafeMutableBufferPointer<kernel_slice>?,
            source: Source,
            retained: [NSObject],
        ) {
            unsafe self.context = context
            unsafe self.format = format
            unsafe self.scratch = scratch
            unsafe self.volumes = volumes
            unsafe self.source = source
            unsafe self.retained = retained
        }

        deinit {
            unsafe KernelClient.close(context: context, scratch: scratch, volumes: volumes)
        }

        static func open(
            _ source: Source,
            password: String?,
            hint: kernel_format,
            limit: UInt64 = 0,
            extra: Int = 0,
        ) throws(StdKitError) -> Session? {
            let initial: Int
            switch source {
            case let .image(data):
                initial = (64 * 1_024) + (data.count / 2) + extra

            case let .file(url):
                try Emission.recover(at: url)
                let size = try fileSize(at: url, limit: limit)
                initial = (64 * 1_024) + Int(clamping: size) + extra

            case let .volumes(parts):
                initial = (64 * 1_024) + (parts[0].count * 2) + (8 * 1_024 * 1_024) + extra
            }

            var budget = Retry.Budget(
                initial: max(initial, 1),
                ceiling: UInt64(Int.max),
                rounds: openGrowthRounds,
            )
            var lastPeak = 0
            do {
                return try unsafe Retry.drive(
                    &budget,
                    isRetryable: { $0.code == .insufficientCapacity },
                    exhausted: { _, _ in
                        KernelClient.kernelError(KERNEL_STATUS_INSUFFICIENT_CAPACITY, peak: lastPeak)
                    },
                ) { capacity in
                    guard let round = unsafe malloc(capacity) else { throw allocationFailure }

                    var scratchTransferred = false
                    defer { if !scratchTransferred { unsafe free(round) } }

                    var context: OpaquePointer?
                    try kernelCheck(unsafe kernel_context_create(
                        kernel_arena(
                            ptr: round.assumingMemoryBound(to: UInt8.self),
                            capacity: capacity,
                        ),
                        &context,
                    ))
                    let ownedContext = unsafe context
                    var contextTransferred = false
                    defer { if !contextTransferred { unsafe kernel_context_destroy(ownedContext) } }

                    var volumes: UnsafeMutableBufferPointer<kernel_slice>?
                    var retained: [NSObject] = []
                    let opened = try unsafe openRound(
                        source,
                        context: ownedContext,
                        password: password,
                        hint: hint,
                        volumes: &volumes,
                        retained: &retained,
                    )

                    if opened.status == KERNEL_STATUS_INSUFFICIENT_CAPACITY {
                        lastPeak = unsafe kernel_context_workspace_peak(ownedContext)
                        let (required, overflow) = lastPeak.addingReportingOverflow(extra)
                        throw StdKitError.insufficientCapacity(
                            required: overflow ? UInt64(Int.max) : UInt64(clamping: required),
                            available: 0,
                        )
                    }
                    if opened.status != KERNEL_STATUS_OK {
                        if let refusal = try refuse(
                            status: opened.status,
                            format: opened.format,
                            peak: lastPeak,
                        ) {
                            throw refusal
                        }
                        throw OpenDeclined()
                    }

                    scratchTransferred = true
                    contextTransferred = true
                    return unsafe Session(
                        context: ownedContext,
                        format: opened.format,
                        scratch: round,
                        volumes: volumes,
                        source: source,
                        retained: retained,
                    )
                }
            } catch is OpenDeclined {
                return nil
            } catch let error as StdKitError {
                throw error
            } catch {
                throw StdKitError.internalFailure(
                    "The kernel open failed outside its declared error type.",
                )
            }
        }

        var entries: [StdKitInspectedEntry] {
            get throws(StdKitError) {
                try unsafe KernelClient.entries(of: context)
            }
        }

        func entryView(ordinal: UInt64) -> kernel_entry_view? {
            unsafe KernelClient.entryView(context, ordinal: ordinal)
        }

        func storedView(
            ordinal: Int,
            expectName: String,
            expectedSize: UInt64?,
        ) -> kernel_entry_view? {
            unsafe KernelClient.storedView(
                context,
                ordinal: ordinal,
                expectName: expectName,
                expectedSize: expectedSize,
            )
        }

        func canServe(ordinal: Int, expectName: String, expectedSize: UInt64?) -> UInt64? {
            unsafe storedView(
                ordinal: ordinal,
                expectName: expectName,
                expectedSize: expectedSize,
            ).map { unsafe $0.entry.uncompressed_size }
        }

        func withStoredPayload(
            ordinal: Int,
            expectName: String,
            expectedSize: UInt64?,
            _ body: (Data) throws -> Void,
        ) rethrows -> Bool {
            guard let view = unsafe storedView(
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
        let directoryKind = UInt8(KERNEL_ENTRY_DIRECTORY)
        let symlinkKind = UInt8(KERNEL_ENTRY_SYMLINK)
        let hardlinkKind = UInt8(KERNEL_ENTRY_HARDLINK)
        let rawKind = unsafe entry.kind
        let kind: StdKitArchiveEntryKind =
            switch rawKind {
            case directoryKind:
                .directory

            case symlinkKind:
                .symlink

            case hardlinkKind:
                .hardlink

            default:
                .file
            }
        let mode = UInt32(unsafe entry.mode)

        let isDirectory = kind == .directory
        guard let path = unsafe kernelText(unsafe entry.name, encoding: unsafe entry.name_encoding) else {
            return nil
        }

        self.init(
            path: path,
            kind: kind,
            size: isDirectory ? 0 : (unsafe entry.size_known ? unsafe entry.uncompressed_size : nil),
            compressedSize: isDirectory ? 0 : unsafe entry.compressed_size,
            compressionMethod: KernelClient.methodName(unsafe entry.compression_method),
            linkName: unsafe kernelText(unsafe entry.link),
            mode: mode == 0 ? nil : mode,
            modificationTime: unsafe entry.modification_time,
            isEncrypted: unsafe entry.is_encrypted,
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

    static func decode(_ bytes: Span<UInt8>) -> String {
        var result = ""
        result.reserveCapacity(bytes.count)
        for index in 0 ..< bytes.count {
            let byte = bytes[index]
            let value = byte < 0x80 ? UInt16(byte) : scalars[Int(byte) - 0x80]
            if let scalar = UnicodeScalar(UInt32(value)) {
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }
}

@unsafe
extension Data {
    static func copying(_ slice: kernel_slice) -> Data {
        guard let base = unsafe slice.ptr else { return Data() }

        return unsafe Data(bytes: base, count: slice.len)
    }
}

private struct OpenDeclined: Error {}
