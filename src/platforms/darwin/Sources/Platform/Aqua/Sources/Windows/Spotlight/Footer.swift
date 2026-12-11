import AppKit
import Backend
import Design
import Macros
import Shared

final class AquaSpotlightFooterView: NSView {
    private let action = AquaSpotlightActionPill()
    private let filterCap = AquaSpotlightKeyCap()
    private let filterLabel = NSTextField(labelWithString: "")
    private let closeCap = AquaSpotlightKeyCap()
    private let closeLabel = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)

        for label in [filterLabel, closeLabel] {
            label.font = .systemFont(ofSize: 11)
            label.textColor = .tertiaryLabelColor
        }
        filterLabel.stringValue = #localized("spotlight.hint.filter")
        closeLabel.stringValue = #localized("common.close")
        filterCap.configure("\u{21E5}")
        closeCap.configure("esc")

        let hints = NSStackView(views: [
            Self.group(cap: filterCap, label: filterLabel),
            Self.group(cap: closeCap, label: closeLabel),
        ])
        hints.orientation = .horizontal
        hints.alignment = .centerY
        hints.spacing = Dimensions.Layout.spacious

        action.translatesAutoresizingMaskIntoConstraints = false
        hints.translatesAutoresizingMaskIntoConstraints = false
        addSubview(action)
        addSubview(hints)

        NSLayoutConstraint.activate([
            action.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Dimensions.Layout.section),
            action.centerYAnchor.constraint(equalTo: centerYAnchor),
            action.heightAnchor.constraint(equalToConstant: Dimensions.Spotlight.actionPillHeight),

            hints.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Dimensions.Layout.section),
            hints.centerYAnchor.constraint(equalTo: centerYAnchor),
            hints.leadingAnchor.constraint(
                greaterThanOrEqualTo: action.trailingAnchor,
                constant: Dimensions.Layout.base,
            ),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(_ row: SpotlightRow?, query: String) {
        closeLabel.stringValue = #localized(query.isEmpty ? "common.close" : "common.clear")
        action.configure(row.map { #localized($0.kind.actionKey) })
    }

    private static func group(cap: AquaSpotlightKeyCap, label: NSTextField) -> NSStackView {
        let group = NSStackView(views: [cap, label])
        group.orientation = .horizontal
        group.alignment = .centerY
        group.spacing = Dimensions.Layout.compact
        return group
    }
}
