public import Foundation
import Macros

@MemberwiseInit
public struct Tagged<Tag, RawValue>: RawRepresentable {
    public var rawValue: RawValue

    public init(_ rawValue: RawValue) {
        self.rawValue = rawValue
    }
}

extension Tagged: Equatable where RawValue: Equatable {}
extension Tagged: Hashable where RawValue: Hashable {}
extension Tagged: Sendable where Tag: Sendable, RawValue: Sendable {}
extension Tagged: Codable where RawValue: Codable {}

public enum TaskTag: Sendable {}
public typealias TaskID = Tagged<TaskTag, UUID>

public enum ArchiveEntryTag: Sendable {}
public typealias ArchiveEntryID = Tagged<ArchiveEntryTag, String>
