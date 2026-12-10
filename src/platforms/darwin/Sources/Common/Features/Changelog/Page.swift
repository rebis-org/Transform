public import SwiftUI
import Design
import Foundation
import Shared

public struct ChangelogBrowser: View {
    @State private var loader = ChangelogLoader()

    public init() {}

    public var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task {
                loader.load()
            }
    }

    private var content: some View {
        LoadableContent(
            loader.state,
            retryTitleKey: "changelog.retry",
            retryIdentifier: "changelog.retry",
            failureTitle: { _ in #localized("changelog.loadFailed") },
            onRetry: { loader.load() },
        ) { releases in
            ChangelogListView(releases: releases)
        }
    }
}
