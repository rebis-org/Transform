package import Backend
package import SwiftUI
import Design
import Macros

@MemberwiseInit
package struct EntryInspector: View {
    @Bindable package var model: BrowserModel
    package let entry: Entry

    package var body: some View {
        let facts = EntryFacts(entry: entry, listing: model.state.allEntries)
        List {
            Section {
                InfoRow(#localized("common.path")) {
                    Text(entry.path)
                        .textSelection(.enabled)
                }
                InfoRow(#localized("common.kind")) {
                    Text(entry.localizedKindLabel)
                }
                InfoRow(#localized("common.size")) {
                    Text(entry.formattedSize)
                }
                if let compressedSize = entry.compressedSize {
                    InfoRow(#localized("browser.compressed")) {
                        Text(compressionText(compressedSize: compressedSize))
                    }
                }
                if let method = facts.method {
                    InfoRow(#localized("common.method")) {
                        Text(method)
                    }
                }
                InfoRow(#localized("common.modified")) {
                    Text(entry.formattedModificationDate)
                }
                InfoRow(#localized("options.encryption")) {
                    Text(#localized(facts.encrypted ? "browser.encrypted" : "browser.unencrypted"))
                }
                if let linkName = facts.linkName {
                    InfoRow(#localized("browser.linkTarget")) {
                        Text(linkName)
                            .textSelection(.enabled)
                    }
                }
            }
        }
        .navigationTitle(entry.name)
    }

    private func compressionText(compressedSize: UInt64) -> String {
        guard let size = entry.size, size > 0 else {
            return Formatting.byteCount(compressedSize)
        }

        let fraction = min(1, Double(compressedSize) / Double(size))
        let percent = Int((fraction * 100).rounded())
        return "\(Formatting.byteCount(compressedSize)) (\(percent)%)"
    }
}

private struct EntryFacts {
    let method: String?
    let linkName: String?
    let encrypted: Bool

    init(entry: Entry, listing: [StdKitListedEntry]) {
        let prefix = entry.path + "/"
        var method: String?
        var linkName: String?
        var encrypted = false
        for row in listing where row.name == entry.path || row.name.hasPrefix(prefix) {
            if method == nil { method = row.compressionMethod }
            if linkName == nil { linkName = row.linkName }
            if !encrypted { encrypted = row.isEncrypted }
        }
        self.method = method
        self.linkName = linkName
        self.encrypted = encrypted
    }
}

private struct InfoRow<Value: View>: View {
    let label: Text
    @ContentBuilder let value: Value

    init(_ label: String, @ContentBuilder value: () -> Value) {
        self.label = Text(label)
        self.value = value()
    }

    var body: some View {
        LabeledContent {
            value.foregroundStyle(.secondary)
        } label: {
            label
        }
    }
}
