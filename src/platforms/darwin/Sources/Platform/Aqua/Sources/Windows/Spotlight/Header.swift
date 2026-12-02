import AppKit
import Backend
import Design
import Shared

@MainActor
final class AquaSpotlightHeaderView: NSView, NSTextFieldDelegate {
    static let height = Dimensions.Spotlight.fieldHeight + 1

    var onQueryChange: ((String) -> Void)?
    var onMoveSelection: ((Int) -> Void)?
    var onJumpSelection: ((Bool) -> Void)?
    var onActivate: (() -> Void)?
    var onScopeChange: ((SpotlightScope) -> Void)?
    var onCycleScope: ((Int) -> Void)?
    weak var hostPanel: NSPanel?

    private let glyph = NSImageView()
    private let field = NSTextField()
    private let clearButton = NSButton()
    private let scopeButton = NSButton()
    private let scopeMenu = NSMenu()
    private let separator = NSBox()
    private let stack = NSStackView()
    private var scope: SpotlightScope = .all

    private enum Command {
        case move(Int)
        case jump(Bool)
        case activate
        case cycle(Int)
        case escape
    }

    private static let commands: [Selector: Command] = [
        #selector(NSResponder.moveDown(_:)): .move(1),
        #selector(NSResponder.moveUp(_:)): .move(-1),
        #selector(NSResponder.moveToBeginningOfDocument(_:)): .jump(false),
        #selector(NSResponder.moveToEndOfDocument(_:)): .jump(true),
        #selector(NSResponder.insertNewline(_:)): .activate,
        #selector(NSResponder.insertTab(_:)): .cycle(1),
        #selector(NSResponder.insertBacktab(_:)): .cycle(-1),
        #selector(NSResponder.cancelOperation(_:)): .escape,
    ]

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureGlyph()
        configureField()
        configureClear()
        configureScope()
        configureSeparator()
        configureStack()
        activateLayout()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func prepare(scope: SpotlightScope) {
        field.stringValue = ""
        clearButton.isHidden = true
        setScope(scope)
    }

    func focusField() {
        hostPanel?.makeFirstResponder(field)
    }

    func setClearVisible(_ visible: Bool) {
        clearButton.isHidden = !visible
    }

    func setScope(_ scope: SpotlightScope) {
        self.scope = scope
        scopeButton.title = #localized(scope.titleKey)
        scopeButton.setAccessibilityValue(#localized(scope.titleKey))
        for item in scopeMenu.items {
            item.state = item.tag == scope.rawValue ? .on : .off
        }
    }

    private func configureGlyph() {
        glyph.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
        glyph.contentTintColor = .secondaryLabelColor
        glyph.imageScaling = .scaleProportionallyDown
        glyph.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            glyph.widthAnchor.constraint(equalToConstant: Dimensions.Row.iconColumn),
            glyph.heightAnchor.constraint(equalToConstant: Dimensions.Row.iconColumn),
        ])
    }

    private func configureField() {
        field.font = .systemFont(ofSize: 18, weight: .regular)
        field.focusRingType = .none
        field.drawsBackground = false
        field.isBezeled = false
        field.placeholderString = #localized("spotlight.placeholder")
        field.setAccessibilityLabel(#localized("spotlight.placeholder"))
        field.delegate = self
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    private func configureClear() {
        clearButton.image = NSImage(
            systemSymbolName: "xmark.circle.fill",
            accessibilityDescription: nil,
        )
        clearButton.isBordered = false
        clearButton.imagePosition = .imageOnly
        clearButton.contentTintColor = .tertiaryLabelColor
        clearButton.target = self
        clearButton.action = #selector(clearQuery)
        clearButton.refusesFirstResponder = true
        clearButton.setAccessibilityLabel(#localized("common.clear"))
        clearButton.isHidden = true
        clearButton.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            clearButton.widthAnchor.constraint(equalToConstant: Dimensions.Layout.section),
            clearButton.heightAnchor.constraint(equalToConstant: Dimensions.Layout.section),
        ])
    }

    private func configureScope() {
        scopeButton.title = #localized(scope.titleKey)
        scopeButton.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)
        scopeButton.imagePosition = .imageTrailing
        scopeButton.isBordered = false
        scopeButton.font = .systemFont(ofSize: 11, weight: .medium)
        scopeButton.contentTintColor = .secondaryLabelColor
        scopeButton.target = self
        scopeButton.action = #selector(showScopeMenu)
        scopeButton.refusesFirstResponder = true
        scopeButton.setAccessibilityLabel(#localized("spotlight.scope"))
        scopeButton.setAccessibilityValue(#localized(scope.titleKey))
        configureScopeMenu()
    }

    private func configureSeparator() {
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        addSubview(separator)
    }

    private func configureStack() {
        stack.setViews([glyph, field, clearButton, scopeButton], in: .leading)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = Dimensions.Layout.base
        stack.setCustomSpacing(Dimensions.Layout.spacious, after: glyph)
        stack.edgeInsets = NSEdgeInsets(
            top: 0,
            left: Dimensions.Layout.section,
            bottom: 0,
            right: Dimensions.Layout.section,
        )
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
    }

    private func activateLayout() {
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.heightAnchor.constraint(equalToConstant: Dimensions.Spotlight.fieldHeight),

            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: bottomAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1),
        ])
    }

    private func configureScopeMenu() {
        scopeMenu.title = #localized("spotlight.scope")
        scopeMenu.autoenablesItems = false
        for scope in SpotlightScope.allCases {
            let item = NSMenuItem(
                title: #localized(scope.titleKey),
                action: #selector(selectScope(_:)),
                keyEquivalent: String(scope.digit),
            )
            item.target = self
            item.tag = scope.rawValue
            item.state = scope == self.scope ? .on : .off
            item.keyEquivalentModifierMask = .control
            scopeMenu.addItem(item)
        }
    }

    @objc
    private func showScopeMenu() {
        for item in scopeMenu.items {
            item.state = item.tag == scope.rawValue ? .on : .off
        }

        let anchor = scopeButton.convert(scopeButton.bounds, to: self)
        scopeMenu.update()
        let width = scopeMenu.size.width
        _ = scopeMenu.popUp(
            positioning: nil,
            at: NSPoint(
                x: width > 0 ? anchor.maxX - width : anchor.minX,
                y: anchor.minY - Dimensions.Layout.compact,
            ),
            in: self,
        )
        hostPanel?.makeFirstResponder(field)
    }

    @objc
    private func selectScope(_ sender: NSMenuItem) {
        guard let scope = SpotlightScope(rawValue: sender.tag) else { return }

        onScopeChange?(scope)
    }

    @objc
    private func clearQuery() {
        guard !field.stringValue.isEmpty else { return }

        field.stringValue = ""
        hostPanel?.makeFirstResponder(field)
        onQueryChange?("")
    }

    func controlTextDidChange(_: Notification) {
        guard (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }

        onQueryChange?(field.stringValue)
    }

    func control(_: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard !textView.hasMarkedText(), let command = Self.commands[selector] else { return false }

        switch command {
        case let .move(offset):
            onMoveSelection?(offset)

        case let .jump(toLast):
            onJumpSelection?(toLast)

        case .activate:
            onActivate?()

        case let .cycle(step):
            onCycleScope?(step)

        case .escape:
            escape()
        }
        return true
    }

    private func escape() {
        if field.stringValue.isEmpty {
            hostPanel?.orderOut(nil)
        } else {
            clearQuery()
        }
    }
}
