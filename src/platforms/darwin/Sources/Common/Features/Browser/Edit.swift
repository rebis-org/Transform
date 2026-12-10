public import Backend
import Shared

extension BrowserModel {
    public func requestDeletion(_ entry: Entry) {
        BrowserTransition.requestDeletion(entry, &state)
    }

    public func cancelDeletion() {
        BrowserTransition.cancelDeletion(&state)
    }

    public func requestRename(_ entry: Entry) {
        BrowserTransition.requestRename(entry, &state)
    }

    public func cancelRename() {
        BrowserTransition.cancelRename(&state)
    }

    public func deleteEntry(_ entry: Entry) {
        performEdit(.delete(path: entry.path))
    }

    public func renameEntry(_ entry: Entry, to path: String) {
        performEdit(.rename(path: entry.path, to: path))
    }

    private func performEdit(_ edit: ArchiveEdit) {
        guard !state.isRewriting,
              let archiveURL = state.archiveURL,
              let format = state.format
        else { return }

        let editArchive = archiveBackend.editArchive
        let password = state.password
        BrowserTransition.beginRewrite(&state)
        resetPreview()
        let revision = listingRevision
        registry.spawn(.rewrite, priority: .userInitiated) { [weak self] in
            do {
                let listing = try await Logs.withSpan("browser.edit", category: .browser) { _ in
                    try await editArchive(format, archiveURL, password, [edit])
                }
                await self?.receiveEditedEntries(listing, revision: revision)
            } catch {
                Logs.emit(
                    "browser.edit.failed",
                    category: .browser,
                    level: .error,
                    message: failure("edit archive"),
                    error: error,
                )
                await self?.receiveEditFailed(error, revision: revision)
            }
        }
    }

    private func receiveEditedEntries(_ entries: [StdKitListedEntry], revision: Int) {
        guard revision == listingRevision else { return }

        BrowserTransition.endRewrite(&state)
        receiveEntries(entries)
    }

    private func receiveEditFailed(_ error: any Error, revision: Int) {
        guard revision == listingRevision else { return }

        BrowserTransition.endRewrite(&state)
        BrowserTransition.noteEditFailed(error, &state)
    }
}
