public import Foundation
import Backend
import Observation

#if canImport(AppKit)
    public import AppKit
    import UniformTypeIdentifiers
#elseif canImport(UIKit)
    public import UIKit
#endif

public enum AppIconChoice: String, CaseIterable, Identifiable, Sendable, Equatable {
    case standard = "standard"
    #if canImport(AppKit)
        case custom = "custom"
    #endif

    public var id: String { rawValue }
}

#if canImport(AppKit)
    public enum AppIconError: Error, Equatable {
        case invalidFormat
        case notSquare
        case tooSmall(minimum: Int)
        case decodeFailed
    }

    public enum AppIconNormalizer {
        public static let canvasPixels = 1_024
        public static let contentScale = 0.8
        public static let minimumPixels = 256
        public static let cornerRadius = 224

        public static func validate(_ image: NSImage, sourceURL: URL? = nil) throws(AppIconError) {
            if let sourceURL {
                let type = UTType(filenameExtension: sourceURL.pathExtension)
                let allowed: [UTType] = [.png, .jpeg, .tiff, .heic, .webP, .bmp]
                guard let type, allowed.contains(where: { type.conforms(to: $0) }) else {
                    throw AppIconError.invalidFormat
                }
            }

            guard let cgImage = unsafe image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                throw AppIconError.decodeFailed
            }

            let width = cgImage.width
            let height = cgImage.height
            guard width > 0, height > 0 else {
                throw AppIconError.decodeFailed
            }

            let tolerance = max(1, Int(Double(width) * 0.01))
            guard abs(width - height) <= tolerance else {
                throw AppIconError.notSquare
            }
            guard min(width, height) >= minimumPixels else {
                throw AppIconError.tooSmall(minimum: minimumPixels)
            }
        }

        public static func normalize(_ image: NSImage) -> NSImage {
            guard let sourceCG = unsafe image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                return image
            }

            let canvas = CGSize(width: canvasPixels, height: canvasPixels)
            let sourceSize = CGSize(width: sourceCG.width, height: sourceCG.height)
            let scale = min(
                canvas.width * contentScale / sourceSize.width,
                canvas.height * contentScale / sourceSize.height,
            )
            let drawWidth = sourceSize.width * scale
            let drawHeight = sourceSize.height * scale
            let drawRect = CGRect(
                x: (canvas.width - drawWidth) / 2,
                y: (canvas.height - drawHeight) / 2,
                width: drawWidth,
                height: drawHeight,
            )

            let colorSpace = CGColorSpaceCreateDeviceRGB()
            guard let context = unsafe CGContext(
                data: nil,
                width: canvasPixels,
                height: canvasPixels,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
            ) else {
                return image
            }

            context.interpolationQuality = .high
            let canvasRect = CGRect(origin: .zero, size: canvas)
            let path = unsafe CGPath(
                roundedRect: canvasRect,
                cornerWidth: CGFloat(cornerRadius),
                cornerHeight: CGFloat(cornerRadius),
                transform: nil,
            )
            context.addPath(path)
            context.clip()
            context.draw(sourceCG, in: drawRect)

            guard let outputCG = context.makeImage() else {
                return image
            }

            return NSImage(cgImage: outputCG, size: canvas)
        }

        public static func pngData(from image: NSImage) -> Data? {
            guard let tiff = image.tiffRepresentation,
                  let representation = NSBitmapImageRep(data: tiff) else {
                return nil
            }

            return representation.representation(using: .png, properties: [:])
        }
    }
#endif

@Observable
@MainActor
public final class AppIconController {
    public static let shared: AppIconController = {
        let controller = AppIconController()
        controller.applySelected(persist: false)
        return controller
    }()

    public private(set) var current: AppIconChoice
    public private(set) var customIconIDs: [UUID] = []
    public private(set) var selectedCustomIconID: UUID?

    #if canImport(AppKit)
        private var customImages: [UUID: NSImage] = [:]
        private var customSourceImages: [UUID: NSImage] = [:]
    #endif

    private let defaults: UserDefaults

    #if canImport(AppKit)
        private let baseDirectory: URL?
    #endif

    public init(defaults: UserDefaults = .standard, baseDirectory: URL? = nil) {
        self.defaults = defaults
        #if canImport(AppKit)
            self.baseDirectory = baseDirectory
        #endif
        current = AppIconChoice(rawValue: defaults.string(forKey: Self.storageKey) ?? "") ?? .standard
        #if canImport(AppKit)
            loadCustoms()
            if let stored = defaults.string(forKey: Self.selectedKey),
               let uuid = UUID(uuidString: stored),
               customIconIDs.contains(uuid) {
                selectedCustomIconID = uuid
            } else if current == .custom, let last = customIconIDs.last {
                selectedCustomIconID = last
            }
            if current == .custom, selectedCustomIconID == nil {
                current = .standard
            }
        #endif
    }

    #if canImport(AppKit)
        public func image(for id: UUID) -> NSImage? {
            customImages[id]
        }

        public var showsLowResolutionWarning: Bool {
            guard let id = selectedCustomIconID,
                  let source = customSourceImages[id],
                  let cgImage = unsafe source.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                return false
            }

            return min(cgImage.width, cgImage.height) < 512
        }
    #endif

    public func select(_ choice: AppIconChoice) {
        #if canImport(AppKit)
            if choice == .standard {
                selectedCustomIconID = nil
            } else if selectedCustomIconID == nil, let last = customIconIDs.last {
                selectedCustomIconID = last
            }
        #endif
        applySelected(persist: true)
    }

    #if canImport(AppKit)
        public func selectCustom(id: UUID) {
            guard customIconIDs.contains(id) else { return }

            selectedCustomIconID = id
            applySelected(persist: true)
        }

        public func addCustom(_ image: NSImage, sourceURL: URL? = nil) throws -> UUID {
            try AppIconNormalizer.validate(image, sourceURL: sourceURL)

            let id = UUID()
            let directory = iconsDirectory()?.appending(path: id.uuidString, directoryHint: .isDirectory)
            if let directory {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            }

            let normalized = AppIconNormalizer.normalize(image)
            if let directory {
                if let sourceData = AppIconNormalizer.pngData(from: image) {
                    try? sourceData.write(to: directory.appending(path: "source.png", directoryHint: .notDirectory), options: .atomic)
                }
                if let iconData = AppIconNormalizer.pngData(from: normalized) {
                    try? iconData.write(to: directory.appending(path: "icon.png", directoryHint: .notDirectory), options: .atomic)
                }
            }

            customSourceImages[id] = image
            customImages[id] = normalized
            customIconIDs.append(id)
            customIconIDs.sort { $0.uuidString < $1.uuidString }
            selectedCustomIconID = id
            applySelected(persist: true)
            return id
        }

        public func removeCustom(id: UUID) {
            if let directory = iconsDirectory()?.appending(path: id.uuidString, directoryHint: .isDirectory) {
                try? FileManager.default.removeItem(at: directory)
            }
            customSourceImages.removeValue(forKey: id)
            customImages.removeValue(forKey: id)
            customIconIDs.removeAll { $0 == id }
            if selectedCustomIconID == id {
                selectedCustomIconID = customIconIDs.last
            }
            applySelected(persist: true)
        }

        public func removeAllCustoms() {
            if let directory = iconsDirectory() {
                try? FileManager.default.removeItem(at: directory)
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            }
            customSourceImages.removeAll()
            customImages.removeAll()
            customIconIDs.removeAll()
            selectedCustomIconID = nil
            applySelected(persist: true)
        }
    #endif

    private func applySelected(persist: Bool) {
        #if canImport(AppKit)
            if let id = selectedCustomIconID, let image = customImages[id] {
                NSApplication.shared.applicationIconImage = image
                current = .custom
            } else {
                selectedCustomIconID = nil
                NSApplication.shared.applicationIconImage = nil
                current = .standard
            }
        #endif
        if persist {
            defaults.set(current.rawValue, forKey: Self.storageKey)
            #if canImport(AppKit)
                if let id = selectedCustomIconID {
                    defaults.set(id.uuidString, forKey: Self.selectedKey)
                } else {
                    defaults.removeObject(forKey: Self.selectedKey)
                }
            #endif
        }
    }

    #if canImport(AppKit)
        private func loadCustoms() {
            guard let directory = iconsDirectory(), let contents = try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: nil,
            ) else {
                return
            }

            for subdir in contents where subdir.hasDirectoryPath {
                guard let id = UUID(uuidString: subdir.lastPathComponent) else { continue }

                let sourceURL = subdir.appending(path: "source.png", directoryHint: .notDirectory)
                let iconURL = subdir.appending(path: "icon.png", directoryHint: .notDirectory)
                guard let source = NSImage(contentsOf: sourceURL),
                      let icon = NSImage(contentsOf: iconURL) else {
                    continue
                }

                customSourceImages[id] = source
                customImages[id] = icon
                customIconIDs.append(id)
            }
            customIconIDs.sort { $0.uuidString < $1.uuidString }
        }

        private func iconsDirectory() -> URL? {
            guard let base = baseDirectory ?? Self.applicationSupportDirectory() else { return nil }

            let url = base.appending(path: "CustomAppIcons", directoryHint: .isDirectory)
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }

        private static func applicationSupportDirectory() -> URL? {
            guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
                return nil
            }

            let url = base.appending(path: Bundle.main.bundleIdentifier ?? "Transform", directoryHint: .isDirectory)
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
    #endif

    private static let storageKey = AppSettingsModel.Key.appIconChoice.name

    #if canImport(AppKit)
        private static let selectedKey = AppSettingsModel.Key.appIconSelection.name
    #endif
}

#if canImport(AppKit)
    public typealias PlatformIcon = NSImage
#else
    public typealias PlatformIcon = UIImage
#endif
