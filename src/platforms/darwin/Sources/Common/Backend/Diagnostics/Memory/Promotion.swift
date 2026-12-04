import Foundation

struct MemoryTimelineStats: Sendable {
    var count = 0
    var peakBytes: UInt64 = 0
    var minimumHeadroom: UInt64 = 0
    var lastSampleAt: Date?
}

enum MemoryPromotion: Equatable, Sendable {
    case discard(DiscardReason)
    case promote(Cause)

    enum DiscardReason: String, Sendable {
        case cleanExit = "cleanExit"
        case staleBuild = "staleBuild"
        case noSamples = "noSamples"
        case unattributed = "unattributed"
    }

    enum Cause: Int, Sendable {
        case pressure = 1
        case trigger = 2
        case unclean = 3

        var label: String {
            String(describing: self)
        }
    }
}

struct MemoryDraftFacts: Sendable {
    let buildVersion: String
    let currentBuildVersion: String
    let hasCleanMarker: Bool
    let sampleCount: Int
    let hasPressureEvent: Bool
    let hasTriggerEvent: Bool
    let hasTerminationEvidence: Bool
}

enum MemoryPromotionRule {
    static func decision(for facts: MemoryDraftFacts) -> MemoryPromotion {
        if facts.buildVersion != facts.currentBuildVersion {
            return .discard(.staleBuild)
        }
        if facts.hasCleanMarker {
            return .discard(.cleanExit)
        }
        if facts.hasTriggerEvent {
            return .promote(.trigger)
        }
        if facts.hasPressureEvent {
            return .promote(.pressure)
        }
        if facts.sampleCount > 0 {
            return facts.hasTerminationEvidence ? .promote(.unclean) : .discard(.unattributed)
        }
        return .discard(.noSamples)
    }

    static func isInFlight(pid: Int32, startedAt: Date, now: Date, isAlive: Bool) -> Bool {
        guard pid > 0, isAlive else { return false }

        return now.timeIntervalSince(startedAt) < 60 * 60
    }
}
