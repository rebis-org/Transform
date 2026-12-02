import AppKit
import Backend
import Design
import Shared

final class AquaSpotlightRowView: NSTableRowView {
    private let wash = NSView()

    var isHovered = false {
        didSet { applyFill() }
    }

    override var isSelected: Bool {
        didSet { applyFill() }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wash.wantsLayer = true
        wash.layer?.cornerCurve = .continuous
        wash.layer?.cornerRadius = Dimensions.Radius.control
        wash.isHidden = true
        addSubview(wash, positioned: .below, relativeTo: nil)
        applyFill()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        wash.frame = bounds.insetBy(dx: Dimensions.Layout.base, dy: 0)
    }

    override func drawSelection(in _: NSRect) {}

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyFill()
    }

    private func applyFill() {
        let color: NSColor? =
            if isSelected {
                .controlAccentColor
            } else if isHovered {
                .labelColor
            } else {
                nil
            }
        wash.isHidden = color == nil
        wash.layer?.backgroundColor = color?.withAlphaComponent(Wash.opacity).cgColor
    }
}

final class AquaSpotlightSectionCell: NSTableCellView {
    private let label = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)

        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(
                equalTo: leadingAnchor,
                constant: Dimensions.Layout.section + Dimensions.Layout.compact,
            ),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Dimensions.Layout.section),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Dimensions.Layout.compact),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(_ title: String) {
        label.stringValue = title
        setAccessibilityLabel(title)
    }
}
