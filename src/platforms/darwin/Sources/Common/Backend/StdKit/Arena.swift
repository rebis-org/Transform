import Foundation
import StdK
import Substrate

@unsafe
struct StdKitCallArena: ~Copyable {
    private var nodes: [StdKitNodeRef]
    private var allocations: [UnsafeMutableRawPointer]
    private var secretAllocations: [(pointer: UnsafeMutableRawPointer, count: Int)]

    private var retainedSources: [Data]

    init() {
        unsafe nodes = []
        unsafe allocations = []
        unsafe secretAllocations = []
        unsafe retainedSources = []
    }

    deinit {
        unsafe nodes.forEach { node in unsafe node.deallocate() }
        // swiftformat:disable:next preferForLoop
        unsafe secretAllocations.forEach { secret in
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

        unsafe retainedSources.append(data)
        let bridged = data as NSData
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
