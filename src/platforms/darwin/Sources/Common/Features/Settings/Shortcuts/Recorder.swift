#if canImport(AppKit)
    import AppKit
    import Backend
    import Shared
    import SwiftUI

    struct ShortcutRecorder: NSViewRepresentable {
        let key: CommandKey?
        let isForced: Bool
        let onChange: (CommandKey?) -> Void

        func makeNSView(context _: Context) -> RecorderButton {
            let button = RecorderButton()
            button.onCapture = onChange
            return button
        }

        func updateNSView(_ button: RecorderButton, context _: Context) {
            button.key = key
            button.isEnabled = !isForced
        }
    }

    final class RecorderButton: NSButton {
        var key: CommandKey? {
            didSet {
                guard !isRecording else { return }

                updateTitle()
            }
        }

        var onCapture: ((CommandKey?) -> Void)?

        private var isRecording = false {
            didSet { updateTitle() }
        }

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            bezelStyle = .rounded
            setButtonType(.momentaryPushIn)
            target = self
            action = #selector(toggleRecording)
            font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
            updateTitle()
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        @objc
        private func toggleRecording() {
            if isRecording {
                stopRecording()
            } else {
                startRecording()
            }
        }

        override var acceptsFirstResponder: Bool { isRecording }

        private func startRecording() {
            isRecording = true

            unsafe window?.makeFirstResponder(self)
        }

        private func stopRecording() {
            isRecording = false
            unsafe window?.makeFirstResponder(nil)
        }

        override func keyDown(with event: NSEvent) {
            guard isRecording else {
                super.keyDown(with: event)
                return
            }

            if event.keyCode == 53 {
                stopRecording()
                return
            }
            guard let captured = CommandKey(event: event) else {
                NSSound.beep()
                return
            }

            stopRecording()
            key = captured
            onCapture?(captured)
        }

        private func updateTitle() {
            let text = isRecording ? "…" : (key?.displayText ?? "—")
            attributedTitle = NSAttributedString(
                string: text,
                attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium),
                    .foregroundColor: isRecording
                        ? NSColor.controlAccentColor
                        : (key == nil ? NSColor.placeholderTextColor : NSColor.labelColor),
                ],
            )

            setAccessibilityValue(text)
        }
    }
#endif
