#if canImport(AppKit)
    import AppKit

    extension NSView {
        static func firstTable(in view: NSView) -> NSTableView? {
            if let table = view as? NSTableView {
                return table
            }

            for subview in view.subviews {
                if let found = firstTable(in: subview) {
                    return found
                }
            }
            return nil
        }

        var isHostingView: Bool {
            String(describing: type(of: self)).hasPrefix("NSHostingView")
        }
    }
#endif
