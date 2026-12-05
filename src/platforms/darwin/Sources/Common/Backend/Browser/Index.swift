public enum ArchiveItemIndex {
    public static func make<Value, Key: Hashable>(
        listing: [Value],
        keyedBy key: KeyPath<Value, Key>,
    ) -> (items: [Key: Value], duplicateCount: Int) {
        var items: [Key: Value] = [:]
        var duplicateCount = 0
        for value in listing {
            let key = value[keyPath: key]
            if items[key] == nil {
                items[key] = value
            } else {
                duplicateCount += 1
            }
        }
        return (items, duplicateCount)
    }
}
