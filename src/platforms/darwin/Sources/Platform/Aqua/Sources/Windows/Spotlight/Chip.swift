import AppKit
import Backend
import Design
import Shared

class AquaSpotlightChip: NSView {
    private let radius: CGFloat

    init(radius: CGFloat) {
        self.radius = radius
        super.init(frame: .zero)

        wantsLayer = true
        layer?.cornerCurve = .continuous
        applyFill()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyFill()
    }

    func applyFill() {
        layer?.cornerRadius = radius
        layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
    }
}

final class AquaSpotlightActionPill: AquaSpotlightChip {
    private let label = NSTextField(labelWithString: "")
    private let cap = AquaSpotlightKeyCap()

    init() {
        super.init(radius: Dimensions.Radius.control)

        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .secondaryLabelColor
        cap.configure("\u{23CE}")

        let stack = NSStackView(views: [label, cap])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = Dimensions.Layout.small
        stack.edgeInsets = NSEdgeInsets(
            top: 0,
            left: Dimensions.Layout.medium,
            bottom: 0,
            right: Dimensions.Layout.medium,
        )
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    // periphery:ignore
    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(_ title: String?) {
        isHidden = title == nil
        label.stringValue = title ?? ""
    }
}

final class AquaSpotlightKeyCap: AquaSpotlightChip {
    private let label = NSTextField(labelWithString: "")

    init() {
        super.init(radius: Dimensions.Spotlight.keycapRadius)

        label.font = .systemFont(ofSize: 10, weight: .medium)
        label.textColor = .secondaryLabelColor
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Dimensions.Spotlight.keycapHeight),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Dimensions.Layout.compact),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Dimensions.Layout.compact),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityElement(false)
    }

    // periphery:ignore
    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(
            width: label.intrinsicContentSize.width + 2 * Dimensions.Layout.compact,
            height: Dimensions.Spotlight.keycapHeight,
        )
    }

    func configure(_ text: String?) {
        label.stringValue = text ?? ""
        isHidden = text == nil
        invalidateIntrinsicContentSize()
    }
}
