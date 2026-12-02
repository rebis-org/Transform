import AppKit
import Backend
import UniformTypeIdentifiers

@MainActor
struct Icons {
    private enum Key: Hashable {
        case folder
        case fileExtension(String)
    }

    private var images: [Key: NSImage] = [:]

    mutating func icon(forPath name: String, isDirectory: Bool) -> NSImage {
        let key: Key = isDirectory
            ? .folder
            : .fileExtension(URL(filePath: name, directoryHint: .notDirectory).pathExtension.lowercased())
        if let cached = images[key] { return cached }

        let type: UTType = isDirectory ? .folder : .content(forFilename: name)
        let image = NSWorkspace.shared.icon(for: type)
        images[key] = image
        return image
    }
}

@MainActor
final class Cell: NSTableCellView {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("Cell")
    private let label = NSTextField(labelWithString: "")
    private let iconImageView = NSImageView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.reuseIdentifier
        configureSubviews()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        identifier = Self.reuseIdentifier
        configureSubviews()
    }

    func configure(text: String, icon: NSImage?, isHidden: Bool) {
        label.stringValue = text
        label.textColor = isHidden ? .secondaryLabelColor : .labelColor
        label.alphaValue = isHidden ? 0.7 : 1.0
        iconImageView.image = icon
        iconImageView.isHidden = icon == nil
        iconImageView.alphaValue = icon != nil && isHidden ? 0.5 : 1.0
    }

    private func configureSubviews() {
        iconImageView.translatesAutoresizingMaskIntoConstraints = false
        iconImageView.imageScaling = .scaleProportionallyDown
        unsafe imageView = iconImageView
        addSubview(iconImageView)

        label.lineBreakMode = .byTruncatingMiddle
        label.translatesAutoresizingMaskIntoConstraints = false
        unsafe textField = label
        addSubview(label)

        NSLayoutConstraint.activate([
            iconImageView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            iconImageView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconImageView.widthAnchor.constraint(equalToConstant: 16),
            iconImageView.heightAnchor.constraint(equalToConstant: 16),

            label.leadingAnchor.constraint(equalTo: iconImageView.trailingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
}
