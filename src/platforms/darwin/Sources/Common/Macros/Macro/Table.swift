enum Substitution: Int {
    case zero = 0
    case one = 1
    case two = 2
}

struct LocalizedKeyTable {
    private let arities: [String: Substitution]
    private let byLength: [Int: [String]]

    init(zero: [String], one: [String], two: [String]) {
        let rows = [(zero, Substitution.zero), (one, .one), (two, .two)]
            .flatMap { keys, substitution in keys.map { ($0, substitution) } }
        arities = Dictionary(uniqueKeysWithValues: rows)
        byLength = Dictionary(grouping: arities.keys) { $0.unicodeScalars.count }
            .mapValues { $0.sorted() }
    }

    func substitution(of key: String) -> Substitution? { arities[key] }

    func nearest(to key: String) -> String? {
        let length = key.unicodeScalars.count
        let limit = min(2, max(1, length / 6))
        var best: (candidate: String, distance: Int)?
        for candidateLength in length - limit ... length + limit {
            for candidate in byLength[candidateLength] ?? [] {
                let distance = editDistance(key, candidate)
                guard distance <= limit else { continue }

                if distance < (best?.distance ?? .max) {
                    best = (candidate, distance)
                }
            }
        }
        return best?.candidate
    }

    private func editDistance(_ lhs: String, _ rhs: String) -> Int {
        let left = Array(lhs.unicodeScalars)
        let right = Array(rhs.unicodeScalars)
        guard !left.isEmpty else { return right.count }
        guard !right.isEmpty else { return left.count }

        var previous = Array(0 ... right.count)
        for row in 1 ... left.count {
            var current = [row] + Array(repeating: 0, count: right.count)
            for column in 1 ... right.count {
                let substitution = previous[column - 1] + (left[row - 1] == right[column - 1] ? 0 : 1)
                current[column] = min(previous[column] + 1, current[column - 1] + 1, substitution)
            }
            previous = current
        }
        return previous[right.count]
    }
}
