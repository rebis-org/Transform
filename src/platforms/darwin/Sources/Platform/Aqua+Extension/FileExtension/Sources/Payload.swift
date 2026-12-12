import Foundation
import Substrate

struct PayloadCache {
    private var data: Data?
    private var limit: UInt64 = 0

    private func fits(_ size: Int) -> Bool {
        limit == 0 || UInt64(size) <= limit
    }

    mutating func apply(limit: UInt64) {
        self.limit = limit
        if let data, !fits(data.count) {
            self.data = nil
        }
    }

    mutating func store(_ data: Data) {
        guard fits(data.count) else { return }

        self.data = data
    }

    func take() -> Data? {
        guard let data else {
            Log.shared.meters.counter("fileExtension.archiveCache.miss").increment()
            return nil
        }

        Log.shared.meters.counter("fileExtension.archiveCache.hit").increment()
        return data
    }

    mutating func clear() {
        data = nil
        limit = 0
    }
}
