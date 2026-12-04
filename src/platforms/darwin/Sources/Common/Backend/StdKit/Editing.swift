public import Foundation
internal import kernel
import Substrate

public enum ArchiveEdit: Sendable, Equatable {
    case delete(path: String)
    case rename(path: String, to: String)
}

public enum ArchiveEditing {
    public static func apply(_ edits: [ArchiveEdit], to data: Data, password: String? = nil) throws -> Data {
        guard let listing = try KernelClient.list(data, password: password), listing.isRewritable else {
            throw StdKitError.unsupportedOperation("The kernel cannot rewrite this container.")
        }

        let originals = listing.entries.map(\.path)

        var names: [String?] = originals.map(\.self)

        func resolving(_ path: String) -> Int? {
            names.indices.first { names[$0] == path && originals[$0] == path }
                ?? names.indices.first { names[$0] == path }
        }

        for edit in edits {
            switch edit {
            case let .delete(path):
                guard let index = resolving(path) else {
                    throw StdKitError.invalidData("The entry \"\(path)\" no longer exists in the archive.")
                }

                names[index] = nil

            case let .rename(path, to):
                guard let index = resolving(path) else {
                    throw StdKitError.invalidData("The entry \"\(path)\" no longer exists in the archive.")
                }

                let target = to.trimmingCharacters(in: .whitespaces)
                if target.isEmpty { throw StdKitError.invalidData("The new name is empty.") }

                names[index] = target
            }
        }

        var originalCounts: [String: Int] = [:]
        for name in originals {
            originalCounts[name, default: 0] += 1
        }
        var finalCounts: [String: Int] = [:]
        for name in names.compactMap(\.self) {
            finalCounts[name, default: 0] += 1
        }
        for (name, count) in finalCounts
            where count > max(1, originalCounts[name, default: 0]) {
            throw StdKitError.invalidData(
                "The edit produces duplicate entry names at \(name).",
            )
        }

        var recipe: [KernelRewrite.Edit] = []
        for index in names.indices {
            switch names[index] {
            case .none:
                recipe.append(.delete(index: index))

            case let .some(name) where name == originals[index]:
                break

            case let .some(name):
                recipe.append(.rename(index: index, name: name))
            }
        }

        return try KernelRewrite.rewrite(data, password: password, edits: recipe)
    }
}

enum KernelRewrite {
    enum Edit: Sendable, Equatable {
        case delete(index: Int)
        case rename(index: Int, name: String)
        case replace(index: Int, payload: Data)
        case add(name: String, payload: Data, modificationTime: UInt64)
    }

    struct Item: Sendable {
        var name: String
        var payload: Data?
    }

    private static func withContext<T>(
        _ data: Data,
        password: String?,
        extra: Int = 0,
        _ body: (OpaquePointer?) throws -> T,
    ) throws -> T {
        var context: OpaquePointer?
        var scratch: UnsafeMutableRawPointer?
        var volumes: UnsafeMutableBufferPointer<kernel_slice>?
        var retained: [NSObject] = []
        defer {
            unsafe KernelClient.close(context: context, scratch: scratch, volumes: volumes)
            _ = retained
        }

        guard try unsafe KernelClient.open(
            .image(data),
            password: password,
            hint: KERNEL_FORMAT_UNKNOWN,
            extra: extra,
            context: &context,
            scratch: &scratch,
            volumes: &volumes,
            retained: &retained,
        ) != nil else {
            throw StdKitError.invalidData("The kernel declined the container.")
        }

        return try unsafe body(context)
    }

    static func rewrite(_ data: Data, password: String? = nil, edits: [Edit]) throws -> Data {
        let demand = try rewriteDemand(data, password: password, edits: edits)

        return try unsafe withContext(data, password: password, extra: demand.source) { context in
            var envCapacity = max(demand.envelope, 64 * 1_024 * 1_024)
            for _ in 0 ..< 2 {
                guard let envScratch = unsafe malloc(envCapacity) else { throw KernelClient.allocationFailure }

                var env: OpaquePointer?
                let created = unsafe kernel_env_create(
                    kernel_arena(ptr: envScratch.assumingMemoryBound(to: UInt8.self), capacity: envCapacity),
                    &env,
                )
                guard created == KERNEL_STATUS_OK else {
                    unsafe free(envScratch)
                    throw KernelClient.kernelError(created)
                }

                do {
                    let plan = try unsafe buildPlan(env: unsafe env, context: context, edits: edits)

                    nonisolated(unsafe) let handle = unsafe plan
                    let output = try unsafe run(plan: handle)
                    unsafe kernel_env_destroy(unsafe env)
                    unsafe free(envScratch)
                    return output
                } catch let error as StdKitError where error.code == .insufficientCapacity {
                    unsafe kernel_env_destroy(unsafe env)
                    unsafe free(envScratch)
                    envCapacity *= 2
                    continue
                } catch {
                    unsafe kernel_env_destroy(unsafe env)
                    unsafe free(envScratch)
                    throw error
                }
            }
            throw KernelClient.kernelError(KERNEL_STATUS_RESOURCE_LIMIT)
        }
    }

    static func preview(_ data: Data, password: String? = nil, edits: [Edit]) throws -> [Item] {
        let demand = try rewriteDemand(data, password: password, edits: edits)

        return try unsafe withContext(data, password: password, extra: demand.source) { context in
            try unsafe withCOperations(edits) { ops in
                var items: UnsafeMutablePointer<kernel_entry_view>?
                var count = 0
                let status = unsafe kernel_rewrite_preview(
                    nil, context, ops.baseAddress, ops.count, &items, &count,
                )
                guard status == KERNEL_STATUS_OK else { throw KernelClient.kernelError(status) }
                guard let base = unsafe items else { throw KernelClient.kernelError(KERNEL_STATUS_INVALID_DATA) }

                return (0 ..< count).map { index in
                    let raw = unsafe base[index]
                    let name = unsafe kernelText(
                        unsafe raw.entry.name.ptr,
                        length: unsafe raw.entry.name.len,
                        encoding: unsafe raw.entry.name_encoding,
                    ) ?? ""
                    let payload: Data? = if let pointer = unsafe raw.payload.ptr {
                        unsafe Data(bytes: pointer, count: unsafe raw.payload.len)
                    } else {
                        nil
                    }

                    return Item(name: name, payload: payload)
                }
            }
        }
    }

    private struct RewriteDemand {
        var source: Int
        var envelope: Int
    }

    private static func rewriteDemand(
        _ data: Data,
        password: String?,
        edits: [Edit],
    ) throws -> RewriteDemand {
        try unsafe withContext(data, password: password) { context in
            try unsafe withCOperations(edits) { ops in
                var budget = kernel_rewrite_budget()
                let status = unsafe kernel_rewrite_demand(
                    context, ops.baseAddress, ops.count, &budget,
                )
                guard status == KERNEL_STATUS_OK else { throw KernelClient.kernelError(status) }

                return RewriteDemand(source: budget.source, envelope: budget.envelope)
            }
        }
    }

    private static func buildPlan(
        env: OpaquePointer?,
        context: OpaquePointer?,
        edits: [Edit],
    ) throws -> OpaquePointer? {
        try unsafe withCOperations(edits) { ops in
            var plan: OpaquePointer?
            let status = unsafe kernel_rewrite_plan(env, context, ops.baseAddress, ops.count, &plan)
            guard status == KERNEL_STATUS_OK else { throw KernelClient.kernelError(status) }

            return unsafe plan
        }
    }

    private final class DoneBox: Sendable {
        let status = Locked<kernel_status>(KERNEL_STATUS_INTERNAL_FAILURE)
    }

    private static func done(_ status: kernel_status, _ user: UnsafeMutableRawPointer?) {
        guard let pointer = unsafe user else { return }

        unsafe Unmanaged<DoneBox>.fromOpaque(pointer).takeUnretainedValue().status.withLock { $0 = status }
    }

    private static func run(plan: sending OpaquePointer?) throws -> Data {
        let box = DoneBox()

        nonisolated(unsafe) let handle = unsafe plan
        return try DeepThread.run(name: "dev.rebis.transform.kernel-rewrite", stackBytes: 16 << 20) {
            let status = unsafe kernel_env_run(
                handle, nil,
                { s, u in unsafe Self.done(s, u) },
                unsafe Unmanaged.passUnretained(box).toOpaque(),
            )
            if status != KERNEL_STATUS_OK { throw KernelClient.kernelError(status) }

            let doneStatus = box.status.withLock { $0 }
            guard doneStatus == KERNEL_STATUS_OK else { throw KernelClient.kernelError(doneStatus) }

            var response = unsafe kernel_slice(ptr: nil, len: 0)
            let answered = unsafe kernel_env_plan_response(handle, &response)
            guard answered == KERNEL_STATUS_OK else { throw KernelClient.kernelError(answered) }
            guard let base = unsafe response.ptr else { throw KernelClient.kernelError(KERNEL_STATUS_INVALID_DATA) }

            return unsafe Data(bytes: base, count: unsafe response.len)
        }
    }

    private struct OperationParts {
        var kind: kernel_edit_kind
        var index: Int
        var name: Range<Int>?
        var payload: Range<Int>?
        var modificationTime: UInt64
    }

    private static func withCOperations<T>(
        _ edits: [Edit],
        _ body: (UnsafeBufferPointer<kernel_edit_op>) throws -> T,
    ) throws -> T {
        var names = Data()
        var payloads = Data()
        var parts: [OperationParts] = []
        parts.reserveCapacity(edits.count)

        for edit in edits {
            switch edit {
            case let .delete(index):
                parts.append(OperationParts(kind: KERNEL_EDIT_DELETE, index: index, name: nil, payload: nil, modificationTime: 0))

            case let .rename(index, name):
                let range = names.count ..< names.count + name.utf8.count
                names.append(contentsOf: name.utf8)
                parts.append(OperationParts(kind: KERNEL_EDIT_RENAME, index: index, name: range, payload: nil, modificationTime: 0))

            case let .replace(index, payload):
                let range = payloads.count ..< payloads.count + payload.count
                payloads.append(payload)
                parts.append(OperationParts(kind: KERNEL_EDIT_REPLACE, index: index, name: nil, payload: range, modificationTime: 0))

            case let .add(name, payload, modificationTime):
                let nameRange = names.count ..< names.count + name.utf8.count
                names.append(contentsOf: name.utf8)
                let payloadRange = payloads.count ..< payloads.count + payload.count
                payloads.append(payload)
                parts.append(OperationParts(
                    kind: KERNEL_EDIT_ADD,
                    index: Int(truncatingIfNeeded: KERNEL_REWRITE_APPEND),
                    name: nameRange,
                    payload: payloadRange,
                    modificationTime: modificationTime,
                ))
            }
        }

        return try unsafe names.withUnsafeBytes { nameBytes in
            try unsafe payloads.withUnsafeBytes { payloadBytes in
                let ops = unsafe parts.map { part -> kernel_edit_op in
                    var op = unsafe kernel_edit_op()
                    unsafe op.kind = part.kind
                    unsafe op.index = part.index
                    if let range = part.name, let base = nameBytes.baseAddress {
                        unsafe op.name.ptr = base.assumingMemoryBound(to: UInt8.self).advanced(by: range.lowerBound)
                        unsafe op.name.len = range.count
                    }
                    if let range = part.payload {
                        if let base = payloadBytes.baseAddress, !range.isEmpty {
                            unsafe op.payload.ptr = base.assumingMemoryBound(to: UInt8.self).advanced(by: range.lowerBound)
                        } else {
                            unsafe op.payload.ptr = KernelClient.emptyBytes
                        }
                        unsafe op.payload.len = range.count
                    }
                    unsafe op.modification_time = part.modificationTime
                    return unsafe op
                }
                return try ops.withUnsafeBufferPointer(body)
            }
        }
    }
}
