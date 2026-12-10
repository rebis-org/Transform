package import Backend
package import SwiftUI
import Design
import Foundation
import Macros
import Shared

extension View {
    package func disabledIfForced(_ key: String, in domain: Defaults = .shared) -> some View {
        disabled(domain.isForced(key))
    }
}

package struct SettingsToggleRow: View {
    let titleKey: String
    @Binding var isOn: Bool
    let forcedKey: String?
    let domain: Defaults
    let isDisabled: Bool
    let identifier: String

    package init(
        titleKey: String,
        isOn: Binding<Bool>,
        forcedKey: String? = nil,
        domain: Defaults = .standard,
        isDisabled: Bool = false,
        identifier: String,
    ) {
        self.titleKey = titleKey
        _isOn = isOn
        self.forcedKey = forcedKey
        self.domain = domain
        self.isDisabled = isDisabled
        self.identifier = identifier
    }

    package var body: some View {
        toggle
            .disabled(isDisabled)
            .accessibilityIdentifier(identifier)
    }

    @ContentBuilder private var toggle: some View {
        if let forcedKey {
            Toggle(#localized(titleKey), isOn: $isOn)
                .disabledIfForced(forcedKey, in: domain)
        } else {
            Toggle(#localized(titleKey), isOn: $isOn)
        }
    }
}

package struct SettingsByteCountRow: View {
    let title: String
    @Binding var bytes: UInt64
    var isForced = false
    var zeroMeaning: Text?

    package init(
        _ title: String, bytes: Binding<UInt64>, isForced: Bool = false,
        zeroMeaning: Text? = nil,
    ) {
        self.title = title
        _bytes = bytes
        self.isForced = isForced
        self.zeroMeaning = zeroMeaning
    }

    package var body: some View {
        SettingsNumberRow(
            title,
            value: $bytes,
            format: .number,
            meaning: bytes == 0 ? zeroMeaning : Text(Formatting.byteCount(bytes)),
            isForced: isForced,
        )
    }
}

package struct SettingsOctalRow: View {
    let title: String
    @Binding var mode: UInt32
    var isForced = false
    @State private var text: String

    package init(_ title: String, mode: Binding<UInt32>, isForced: Bool = false) {
        self.title = title
        _mode = mode
        self.isForced = isForced
        text = String(mode.wrappedValue, radix: 8)
    }

    private var parsed: UInt32? {
        guard !text.isEmpty, let value = UInt32(text, radix: 8), value <= 0o7777 else {
            return nil
        }

        return value
    }

    package var body: some View {
        ValueRow(
            title,
            caption: {
                if parsed == nil {
                    Text(#localized("settings.enterMode00007777"))
                        .font(.caption)
                        .foregroundStyle(Palette.destructive)
                }
            },
            trailing: {
                TextField("", text: $text)
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.trailing)
                    .foregroundStyle(
                        parsed == nil ? AnyShapeStyle(Palette.destructive) : AnyShapeStyle(.primary),
                    )
                    .invalidShake(value: text, isEnabled: parsed == nil)
                    .accessibilityLabel(title)
                    .onChange(of: text) {
                        guard let value = parsed, value != mode else { return }

                        mode = value
                    }
                    .onChange(of: mode) { _, newValue in
                        guard parsed != newValue else { return }

                        text = String(newValue, radix: 8)
                    }
                    .fieldFocusRing()
            },
        )
        .disabled(isForced)
    }
}
