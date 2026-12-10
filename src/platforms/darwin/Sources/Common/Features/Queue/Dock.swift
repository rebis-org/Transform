#if canImport(AppKit)
    package import Shared
    import AppKit
    import Backend

    @MainActor
    package final class DockProgressController {
        package static let shared = DockProgressController()

        private static let canvasSize = NSSize(width: 128, height: 128)

        private var renderedPercent: Int?
        private let tileView = NSImageView()
        private var systemProgressMirror: Any?

        private init() {}

        nonisolated private static func clamped01(_ fraction: Double) -> Double {
            min(max(fraction, 0), 1)
        }

        package func update(for tasks: [TaskProgressSnapshot]) {
            guard let percent = Self.renderKey(for: tasks) else {
                reset()
                return
            }

            if #available(macOS 27.0, *) {
                let active = tasks.filter { $0.isActive && $0.fractionCompleted != nil }
                let mirror = (systemProgressMirror as? SystemProgressMirror) ?? SystemProgressMirror()
                systemProgressMirror = mirror
                mirror.update(for: active)
            } else {
                render(percent: percent)
            }
        }

        package static func renderKey(for tasks: [TaskProgressSnapshot]) -> Int? {
            let determinate = tasks.filter { $0.isActive && $0.fractionCompleted != nil }
            guard !determinate.isEmpty else { return nil }

            return Int((clamped01(aggregateFraction(for: determinate)) * 100).rounded())
        }

        func reset() {
            renderedPercent = nil
            systemProgressMirror = nil
            NSApp.dockTile.contentView = nil
            NSApp.dockTile.display()
        }

        @available(macOS 27.0, *)
        private final class SystemProgressMirror {
            private var manager: ProgressManager?
            private var taskProgress: [TaskID: ProgressManager] = [:]

            func update(for running: [TaskProgressSnapshot]) {
                let manager = manager ?? ProgressManager(totalCount: nil)
                self.manager = manager

                let runningIDs = Set(running.map(\.id))
                taskProgress = taskProgress.filter { runningIDs.contains($0.key) }
                for task in running where taskProgress[task.id] == nil {
                    let child = manager.subprogress(assigningCount: 1_000).start(totalCount: 1_000)
                    taskProgress[task.id] = child
                }
                for task in running {
                    guard let fraction = task.fractionCompleted,
                          let child = taskProgress[task.id]
                    else {
                        continue
                    }

                    manager.assign(
                        count: Int((DockProgressController.clamped01(fraction) * 1_000).rounded()),
                        to: child.reporter,
                    )
                }
            }
        }

        private static func aggregateFraction(for tasks: [TaskProgressSnapshot]) -> Double {
            let unitCount: Int64 = 100
            let root = Progress(totalUnitCount: unitCount * Int64(tasks.count))
            for task in tasks {
                let child = Progress(totalUnitCount: unitCount)
                if let fraction = task.fractionCompleted {
                    child.completedUnitCount = Int64((clamped01(fraction) * Double(unitCount)).rounded())
                }
                root.addChild(child, withPendingUnitCount: unitCount)
            }
            return root.fractionCompleted
        }

        private func render(percent: Int) {
            guard percent != renderedPercent else { return }

            renderedPercent = percent
            tileView.image = makeTileImage(fraction: Double(percent) / 100)
            NSApp.dockTile.contentView = tileView
            NSApp.dockTile.display()
        }

        private func makeTileImage(fraction: Double) -> NSImage {
            let size = Self.canvasSize
            let bounds = NSRect(origin: .zero, size: size)
            let image = NSImage(size: size)

            image.lockFocus()
            NSApp.applicationIconImage?.draw(in: bounds)
            Self.drawProgressBar(in: bounds, fraction: fraction)
            image.unlockFocus()

            return image
        }

        private static func drawProgressBar(in bounds: NSRect, fraction: Double) {
            let barHeight = bounds.height * 0.17
            let horizontalInset = bounds.width * 0.17
            let track = NSRect(
                x: horizontalInset,
                y: bounds.height * 0.14,
                width: bounds.width - horizontalInset * 2,
                height: barHeight,
            )
            let radius = barHeight / 2

            NSGraphicsContext.current?.saveGraphicsState()
            defer { NSGraphicsContext.current?.restoreGraphicsState() }

            let trackPath = NSBezierPath(roundedRect: track, xRadius: radius, yRadius: radius)
            Self.trackFillColor.setFill()
            trackPath.fill()
            Self.trackStrokeColor.setStroke()
            trackPath.lineWidth = 1
            trackPath.stroke()

            let progress = Self.clamped01(fraction)
            guard progress > 0 else { return }

            let inset = track.insetBy(dx: 2.5, dy: 2.5)
            let fillWidth = max(inset.width * progress, inset.height)
            let fill = NSRect(
                x: inset.minX,
                y: inset.minY,
                width: fillWidth,
                height: inset.height,
            )
            Self.progressFillColor.setFill()
            NSBezierPath(
                roundedRect: fill,
                xRadius: inset.height / 2,
                yRadius: inset.height / 2,
            ).fill()
        }

        private static var highContrast: Bool {
            AccessibilitySettings.increasesContrast
        }

        private static var trackFillColor: NSColor {
            if highContrast {
                .labelColor.withAlphaComponent(0.6)
            } else {
                .separatorColor.withAlphaComponent(0.55)
            }
        }

        private static var trackStrokeColor: NSColor {
            if highContrast {
                .labelColor
            } else {
                .separatorColor.withAlphaComponent(0.6)
            }
        }

        private static var progressFillColor: NSColor {
            .controlAccentColor
        }
    }

#endif
