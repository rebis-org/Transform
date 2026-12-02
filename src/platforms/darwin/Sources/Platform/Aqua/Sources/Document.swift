import AppKit

@MainActor
final class Document: NSDocumentController {
    var onOpenURLs: (([URL]) -> Void)?

    func routeOpenURLs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }

        onOpenURLs?(urls)
    }

    override func noteNewRecentDocumentURL(_ url: URL) {
        _ = url
    }
}
