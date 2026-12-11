import AppKit
import Backend
import Design
import Macros
import Shared

enum AquaSpotlightEmpty {
    case noMatch
    case noArchive
    case noEntries

    @MemberwiseInit(access: "fileprivate")
    private struct Row {
        let symbol: String
        let titleKey: String
        let explanationKey: String
    }

    private var row: Row {
        switch self {
        case .noMatch:
            Row(symbol: "magnifyingglass", titleKey: "spotlight.noResults", explanationKey: "spotlight.empty.noMatch")

        case .noArchive:
            Row(
                symbol: "archivebox",
                titleKey: "spotlight.empty.noArchive",
                explanationKey: "spotlight.empty.noArchive.explanation",
            )

        case .noEntries:
            Row(symbol: "tray", titleKey: "spotlight.empty.noEntries", explanationKey: "spotlight.empty.noEntries.explanation")
        }
    }

    var symbol: String { row.symbol }
    var titleKey: String { row.titleKey }
    var explanationKey: String { row.explanationKey }
}

final class AquaSpotlightEmptyView: NSView {
    private let glyph = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let explanation = NSTextField(wrappingLabelWithString: "")

    init() {
        super.init(frame: .zero)

        glyph.contentTintColor = .tertiaryLabelColor
        glyph.imageScaling = .scaleProportionallyDown
        glyph.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            glyph.widthAnchor.constraint(equalToConstant: Dimensions.Layout.panel),
            glyph.heightAnchor.constraint(equalToConstant: Dimensions.Layout.panel),
        ])

        title.font = .systemFont(ofSize: 13, weight: .medium)
        title.alignment = .center

        explanation.font = .systemFont(ofSize: 11)
        explanation.textColor = .secondaryLabelColor
        explanation.alignment = .center
        explanation.maximumNumberOfLines = 2
        explanation.lineBreakMode = .byWordWrapping

        let stack = NSStackView(views: [glyph, title, explanation])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = Dimensions.Layout.base
        stack.setCustomSpacing(Dimensions.Layout.small, after: glyph)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(_ empty: AquaSpotlightEmpty) {
        let title = #localized(empty.titleKey)
        let explanation = #localized(empty.explanationKey)
        glyph.image = NSImage(systemSymbolName: empty.symbol, accessibilityDescription: nil)
        self.title.stringValue = title
        self.explanation.stringValue = explanation
        setAccessibilityLabel("\(title). \(explanation)")
    }
}
