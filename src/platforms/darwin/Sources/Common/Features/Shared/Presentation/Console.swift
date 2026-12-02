public import Backend
public import SwiftUI
import Foundation
import Macros
import Observation
import Substrate

@MainActor
@Observable
final class LogConsoleModel {
    private(set) var records: [Record] = []

    var minimumLevel: Level = .info

    private let capacity = 500

    var visible: [Record] {
        records.filter { $0.event.level >= minimumLevel }
    }

    func run() async {
        for await item in Log.shared.subscribe(replay: 512, buffering: 1_024) {
            switch item {
            case .reset:
                records.removeAll()

            case let .record(record):
                records.append(record)
                if records.count > capacity {
                    records.removeFirst(records.count - capacity)
                }
            }
        }
    }
}

public struct LogConsoleView: View {
    @State private var model = LogConsoleModel()

    public init() {}

    public var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
        }
        .frame(minWidth: 320, minHeight: 240)
        .task { await model.run() }
        .accessibilityIdentifier("log.console")
    }

    private var header: some View {
        HStack(spacing: Dimensions.Layout.spacious) {
            Text(#localized("settings.logLevel"))
                .font(.headline)

            Picker(selection: Binding(
                get: { model.minimumLevel },
                set: { model.minimumLevel = $0 },
            )) {
                ForEach(Level.allCases, id: \.self) { level in
                    Text(levelTitle(level)).tag(level)
                }
            } label: {
                Text(#localized("settings.logLevel"))
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(width: 150)

            Spacer(minLength: 0)
        }
        .padding(Dimensions.Layout.spacious)
    }

    @ContentBuilder
    private var content: some View {
        if model.visible.isEmpty {
            Text(#localized("settings.logEmpty"))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let visible = model.visible
            List(visible.indices, id: \.self) { index in
                LogConsoleRow(record: visible[visible.count - 1 - index])
            }
            .listStyle(.plain)
            .font(.system(.caption, design: .monospaced))
            .textSelection(.enabled)
        }
    }

    private func levelTitle(_ level: Level) -> String {
        if level == .trace {
            #localized("settings.trace")
        } else if level == .debug {
            #localized("settings.debug")
        } else if level == .info {
            #localized("common.info")
        } else if level == .notice {
            #localized("settings.notice")
        } else if level == .warning {
            #localized("settings.warning")
        } else if level == .error {
            #localized("settings.error")
        } else {
            #localized("settings.fault")
        }
    }
}

private struct LogConsoleRow: View {
    let record: Record

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: Dimensions.Layout.small) {
                Text(verbatim: time)
                    .foregroundStyle(.secondary)
                Text(verbatim: record.event.level.rawValue.uppercased())
                    .foregroundStyle(tint)
                Text(verbatim: record.identity.category)
                    .foregroundStyle(.secondary)
                Text(verbatim: record.event.name)
                    .fontWeight(.semibold)
            }
            Text(verbatim: record.event.renderedMessage)
            if !record.event.fields.isEmpty {
                Text(verbatim: fields)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: "\(time) \(record.event.level.rawValue) \(record.event.name) \(record.event.renderedMessage)"))
    }

    private var time: String {
        Date(timeIntervalSince1970: record.timestamp)
            .formatted(date: .omitted, time: .standard)
    }

    private var fields: String {
        record.event.fields
            .sorted { $0.key < $1.key }
            .lazy.map { "\($0.key)=\($0.value.text)" }
            .joined(separator: "  ")
    }

    private var tint: Color {
        if record.event.level >= .error {
            .red
        } else if record.event.level >= .warning {
            .orange
        } else if record.event.level >= .notice {
            .primary
        } else {
            .secondary
        }
    }
}
