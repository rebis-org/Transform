import AppKit
import Backend
import Design
import Shared

final class AquaSpotlightCell: NSTableCellView {
    private let glyph = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let subtitle = NSTextField(labelWithString: "")
    private let keycap = AquaSpotlightKeyCap()
    private let kindLabel = NSTextField(labelWithString: "")
    private let trailing = NSStackView()

    init() {
        super.init(frame: .zero)
        configureLabels()
        configureGlyph()
        configureTrailing()
        activateLayout()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func configureLabels() {
        title.lineBreakMode = .byTruncatingTail
        title.maximumNumberOfLines = 1
        title.cell?.usesSingleLineMode = true
        title.cell?.wraps = false
        title.setContentHuggingPriority(.defaultLow, for: .horizontal)
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        subtitle.font = .systemFont(ofSize: 11)
        subtitle.textColor = .secondaryLabelColor
        subtitle.lineBreakMode = .byTruncatingMiddle
        subtitle.maximumNumberOfLines = 1
        subtitle.cell?.usesSingleLineMode = true
        subtitle.cell?.wraps = false
        subtitle.setContentHuggingPriority(.defaultLow, for: .horizontal)
        subtitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for label in [title, subtitle] {
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
        }
    }

    private func configureGlyph() {
        glyph.contentTintColor = .secondaryLabelColor
        glyph.imageScaling = .scaleProportionallyDown
        glyph.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glyph)
    }

    private func configureTrailing() {
        kindLabel.font = .systemFont(ofSize: 11)
        kindLabel.textColor = .tertiaryLabelColor
        kindLabel.lineBreakMode = .byTruncatingTail
        kindLabel.maximumNumberOfLines = 1

        trailing.orientation = .horizontal
        trailing.alignment = .centerY
        trailing.distribution = .fill
        trailing.spacing = Dimensions.Layout.base
        trailing.setViews([kindLabel, keycap], in: .leading)
        trailing.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        trailing.setContentCompressionResistancePriority(.required, for: .horizontal)
        trailing.translatesAutoresizingMaskIntoConstraints = false
        addSubview(trailing)
    }

    private func activateLayout() {
        NSLayoutConstraint.activate([
            glyph.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Dimensions.Layout.section),
            glyph.centerYAnchor.constraint(equalTo: centerYAnchor),
            glyph.widthAnchor.constraint(equalToConstant: Dimensions.Row.iconColumn),
            glyph.heightAnchor.constraint(equalToConstant: Dimensions.Row.iconColumn),

            title.leadingAnchor.constraint(equalTo: glyph.trailingAnchor, constant: Dimensions.Layout.spacious),
            title.trailingAnchor.constraint(equalTo: trailing.leadingAnchor, constant: -Dimensions.Layout.base),
            title.topAnchor.constraint(equalTo: topAnchor, constant: Dimensions.Layout.small),

            subtitle.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            subtitle.trailingAnchor.constraint(equalTo: title.trailingAnchor),
            subtitle.topAnchor.constraint(equalTo: title.bottomAnchor, constant: Dimensions.Row.captionSpacing),

            trailing.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Dimensions.Layout.section),
            trailing.centerYAnchor.constraint(equalTo: centerYAnchor),
            trailing.leadingAnchor.constraint(
                greaterThanOrEqualTo: glyph.trailingAnchor,
                constant: Dimensions.Layout.spacious,
            ),
        ])
    }

    private var contentID: String?
    private var contentQuery = ""
    private var contentShowsKind = false

    func configure(_ hit: SpotlightRow, selected: Bool, query: String, showsKind: Bool) {
        glyph.contentTintColor = selected ? .labelColor : .secondaryLabelColor
        guard contentID != hit.id || contentQuery != query || contentShowsKind != showsKind else {
            return
        }

        contentID = hit.id
        contentQuery = query
        contentShowsKind = showsKind

        glyph.image = Self.symbol(hit.symbol)

        let terms = Self.terms(from: query)
        title.attributedStringValue = Self.highlighted(
            hit.title,
            terms: terms,
            base: .systemFont(ofSize: 13),
            baseColor: .labelColor,
            strong: .systemFont(ofSize: 13, weight: .semibold),
        )
        subtitle.attributedStringValue = Self.highlighted(
            hit.subtitle,
            terms: terms,
            base: .systemFont(ofSize: 11),
            baseColor: .secondaryLabelColor,
            strong: .systemFont(ofSize: 11, weight: .medium),
        )

        keycap.configure(hit.shortcut)
        kindLabel.stringValue = #localized(hit.kind.labelKey)
        kindLabel.isHidden = !showsKind || hit.shortcut != nil

        setAccessibilityLabel(Self.accessibilityLabel(hit))
    }

    private static func accessibilityLabel(_ hit: SpotlightRow) -> String {
        [hit.title, hit.subtitle, hit.shortcut].compactMap(\.self).joined(separator: ", ")
    }

    private static var symbols: [String: NSImage] = [:]

    private static func symbol(_ name: String) -> NSImage? {
        if let image = symbols[name] { return image }

        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(
                NSImage.SymbolConfiguration(pointSize: Dimensions.Row.symbolPointSize, weight: .regular),
            )
        symbols[name] = image
        return image
    }

    private static func terms(from query: String) -> [String] {
        query.split(whereSeparator: \.isWhitespace).prefix(8).map(String.init)
    }

    private static func highlighted(
        _ text: String,
        terms: [String],
        base: NSFont,
        baseColor: NSColor,
        strong: NSFont,
    ) -> NSAttributedString {
        let line = NSMutableAttributedString(
            string: text,
            attributes: [.font: base, .foregroundColor: baseColor],
        )
        guard !text.isEmpty else { return line }

        for term in terms where !term.isEmpty {
            var search = text.startIndex ..< text.endIndex
            while let found = text.range(
                of: term,
                options: [.caseInsensitive, .diacriticInsensitive],
                range: search,
            ) {
                line.addAttribute(.font, value: strong, range: NSRange(found, in: text))
                guard found.upperBound < text.endIndex else { break }

                search = found.upperBound ..< text.endIndex
            }
        }
        return line
    }
}
