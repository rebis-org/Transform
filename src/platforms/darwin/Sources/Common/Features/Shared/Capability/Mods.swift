public import Backend
public import Foundation
import Macros

@MemberwiseInit
public struct ModsClient: Sendable {
    @MemberwiseInit
    public struct Decision: Sendable, Equatable, Hashable {
        public var hidden: Bool = false
        public var label: String?
        public var symbol: String?
        public var rank: Int?

        public var badge: String?
        public var accent: String?
    }

    @MemberwiseInit
    public struct ListingRequest: Sendable {
        public var format: String
        public var pathComponents: [String]
        public var entries: [StdKitListedEntry]
        public var archive: ArchiveAccess?

        public var listingRevision: Int = 0
    }

    public enum ListingResult: Sendable, Equatable {
        case unavailable
        case projected([ArchiveEntryID: Decision])
    }

    @MemberwiseInit
    public struct ArchiveAccess: Sendable {
        public var info: @Sendable () -> (format: String, entryCount: Int)?
        public var read: @Sendable (_ ordinal: Int, _ offset: Int, _ length: Int) -> Result<Data, StdKitError>?
    }

    public var revision: @Sendable () -> Int
    public var rules: @Sendable () -> [Exclusions.Rule]
    public var ready: @Sendable () async -> Bool
    public var listing: @Sendable (ListingRequest) async -> ListingResult

    public static let disabled = Self(
        revision: { 0 },
        rules: { [] },

        ready: { false },
        listing: { _ in .unavailable },
    )
}
