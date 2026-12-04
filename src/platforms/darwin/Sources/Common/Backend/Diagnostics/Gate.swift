import Substrate

struct InstallGate: Sendable {
    private let claimed = Locked(false)

    var isClaimed: Bool {
        claimed.withLock { $0 }
    }

    func claim() -> Bool {
        claimed.withLock { claimed in
            guard !claimed else { return false }

            claimed = true
            return true
        }
    }

    func release() -> Bool {
        claimed.withLock { claimed in
            guard claimed else { return false }

            claimed = false
            return true
        }
    }
}
