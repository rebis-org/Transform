public import Backend
public import SwiftUI
import Design
import Foundation
import Macros
import Shared

@MemberwiseInit(access: "package")
package struct SettingsSectionDeclaration: Sendable {
    package var key: String?
    package var optionKeys: [String] = []
    package var standardOptionKeys: [String] = []
    package var keywords: [String] = []
    package var scope: SettingsScope = .streamlined
}

@MemberwiseInit(access: "package")
package struct SettingsSection: Sendable {
    package let pane: SettingsPane
    package let declaration: SettingsSectionDeclaration

    package let id: String

    package let keyNames: @MainActor @Sendable () -> [String]
    package let domain: Defaults

    package var key: String {
        declaration.key ?? id
    }
}

extension SettingsSection {
    package init(
        pane: SettingsPane,
        key: String,
        id: String? = nil,
        optionKeys: [String] = [],
        standardOptionKeys: [String] = [],
        keywords: [String] = [],
        scope: SettingsScope = .streamlined,
        keyNames: [String] = [],
        domain: Defaults = .standard,
    ) {
        self.init(
            pane: pane,
            key: key,
            id: id,
            optionKeys: optionKeys,
            standardOptionKeys: standardOptionKeys,
            keywords: keywords,
            scope: scope,
            keyNames: { keyNames },
            domain: domain,
        )
    }

    package init(
        pane: SettingsPane,
        key: String,
        id: String? = nil,
        optionKeys: [String] = [],
        standardOptionKeys: [String] = [],
        keywords: [String] = [],
        scope: SettingsScope = .streamlined,
        keyNames: @escaping @MainActor @Sendable () -> [String],
        domain: Defaults = .standard,
    ) {
        self.init(
            pane: pane,
            declaration: SettingsSectionDeclaration(
                key: key,
                optionKeys: optionKeys,
                standardOptionKeys: standardOptionKeys,
                keywords: keywords,
                scope: scope,
            ),
            id: id ?? key,
            keyNames: keyNames,
            domain: domain,
        )
    }
}

package struct SettingsSectionHighlight: Equatable, Sendable {
    package var sectionID: String
    package var token: Int
}

extension EnvironmentValues {
    @Entry package var settingsSectionHighlight: SettingsSectionHighlight?
}

@MainActor
package struct SettingsSectionHeader<Trailing: View>: View {
    let section: SettingsSection
    @ContentBuilder var trailing: Trailing

    package init(_ section: SettingsSection, @ContentBuilder trailing: () -> Trailing) {
        self.section = section
        self.trailing = trailing()
    }

    package var body: some View {
        let keyNames = section.keyNames()
        return HStack(spacing: Dimensions.Layout.compact) {
            Text(#localized(section.key))
            #if os(iOS)

                .font(.subheadline)
                .textCase(.uppercase)
                .foregroundStyle(Color.primary.opacity(0.65))
            #elseif canImport(AppKit)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            #endif
            Spacer()

            accessory(keyNames)
                .layoutPriority(1)
        }
        .padding(.horizontal, Dimensions.Layout.compact)
        .accessibilityIdentifier(accessibilityIdentifierPrefix)
        .background {
            RoundedRectangle(cornerRadius: Dimensions.Radius.chip, style: .continuous)
                .fill(Wash.active.opacity(flashOpacity))
                .animation(.easeInOut(duration: 0.25).respectingReduceMotion, value: flashOpacity)
        }
        .task(id: highlight?.token) {
            flashOpacity = 0
            guard isHighlighted else { return }

            flashOpacity = Wash.emphasis
            try? await Task.sleep(for: .seconds(1.4))
            flashOpacity = 0
        }
        .alert(#localized("settings.restoreDefaults"), isPresented: $confirmRestore) {
            Button(#localized("settings.restore"), role: .destructive) {
                section.domain.removeValues(forKeyNames: keyNames)
                confirmRestore = false
            }
            .accessibilityIdentifier("\(accessibilityIdentifierPrefix).restoreDefaults.confirm")
            Button(#localized("common.cancel"), role: .cancel) {}
                .accessibilityIdentifier("\(accessibilityIdentifierPrefix).restoreDefaults.cancel")
        }
    }

    @ContentBuilder private func accessory(_ keyNames: [String]) -> some View {
        trailing
        #if canImport(AppKit)
            if !keyNames.isEmpty {
                Button(#localized("settings.restoreDefaults")) { confirmRestore = true }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .disabled(keyNames.contains { section.domain.isForced($0) })
                    .accessibilityIdentifier("\(accessibilityIdentifierPrefix).restoreDefaults")
            }
        #endif
    }

    @Environment(\.settingsSectionHighlight)
    private var highlight
    @State private var flashOpacity: CGFloat = 0
    @State private var confirmRestore = false

    private var isHighlighted: Bool {
        guard let highlight else { return false }

        return section.id == highlight.sectionID
    }

    private var accessibilityIdentifierPrefix: String {
        var key = Substring(section.id)
        for prefix in ["settings.", "common."] where key.hasPrefix(prefix) {
            key = key.dropFirst(prefix.count)
        }
        if key.hasSuffix(".section") {
            key = key.dropLast(".section".count)
        }
        let panePrefix = "\(section.pane.rawValue)."
        if key.hasPrefix(panePrefix) {
            key = key.dropFirst(panePrefix.count)
        }

        return "settings.\(section.pane.rawValue).\(key)"
    }
}

extension SettingsSectionHeader where Trailing == EmptyView {
    package init(_ section: SettingsSection) {
        self.init(section) { EmptyView() }
    }
}
