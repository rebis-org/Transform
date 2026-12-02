public struct KeyedArray<Element: Identifiable & Sendable>: Sendable where Element.ID: Hashable & Sendable {
    private var storage: [Element]
    private var positions: [Element.ID: Int]

    public init() {
        storage = []
        positions = [:]
    }

    public init(uniqueElements elements: [Element]) {
        storage = []
        positions = [:]
        storage.reserveCapacity(elements.count)
        positions.reserveCapacity(elements.count)
        for element in elements {
            precondition(positions[element.id] == nil, "KeyedArray identity collision: \(element.id)")
            positions[element.id] = storage.count
            storage.append(element)
        }
    }

    public var elements: [Element] {
        storage
    }

    public subscript(id id: Element.ID) -> Element? {
        get {
            positions[id].map { storage[$0] }
        }
        set {
            guard let newValue else {
                remove(id: id)
                return
            }

            if let position = positions[id] {
                storage[position] = newValue
                guard newValue.id != id else { return }

                positions[id] = nil
                precondition(positions[newValue.id] == nil, "KeyedArray identity collision: \(newValue.id)")
                positions[newValue.id] = position
            } else {
                precondition(positions[newValue.id] == nil, "KeyedArray identity collision: \(newValue.id)")
                positions[newValue.id] = storage.count
                storage.append(newValue)
            }
        }
    }

    public mutating func remove(id: Element.ID) {
        guard let position = positions.removeValue(forKey: id) else { return }

        storage.remove(at: position)

        for index in position ..< storage.count {
            positions[storage[index].id] = index
        }
    }
}

extension KeyedArray: RandomAccessCollection {
    public var startIndex: Int {
        storage.startIndex
    }

    public var endIndex: Int {
        storage.endIndex
    }

    public subscript(position: Int) -> Element {
        storage[position]
    }
}

extension KeyedArray: Equatable where Element: Equatable {
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.storage == rhs.storage
    }
}

extension KeyedArray: Hashable where Element: Hashable {
    public func hash(into hasher: inout Hasher) {
        hasher.combine(storage)
    }
}
