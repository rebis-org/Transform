import Backend
import Foundation
import Macros

@MemberwiseInit(access: "internal")
struct EntrySource: Sendable {
    let format: Format
    let data: Data
    let ordinal: UInt64
    let expectedSize: UInt64?

    init?(node: Node, rootFormat: Format?, rootData: Data?) {
        guard let format = node.containerArchiveFormat ?? rootFormat,
              let data = node.containerArchiveData ?? rootData,
              let ordinal = node.ordinal
        else { return nil }

        self.init(format: format, data: data, ordinal: ordinal, expectedSize: node.size)
    }
}

struct EntryReader: Sendable {
    var read: @Sendable (EntrySource, String) throws -> Data = { source, context in
        try StdKitClient().readEntry(
            source.format,
            source: source.data,
            ordinal: source.ordinal,
            expectedSize: source.expectedSize,
            context: context,
            execution: StdKitExecutionPreferences.shared,
        )
    }

    func callAsFunction(_ source: EntrySource, context: String) throws -> Data {
        try read(source, context)
    }
}
