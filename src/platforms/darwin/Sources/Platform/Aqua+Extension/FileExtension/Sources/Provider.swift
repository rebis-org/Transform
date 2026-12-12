import Backend
import Dx
import FileProvider
import Foundation

@MainActor
final class Enumerator: NSObject, NSFileProviderEnumerator {
    private let repository: Repository?
    private let containerItemIdentifier: NSFileProviderItemIdentifier

    init(
        repository: Repository?,
        containerItemIdentifier: NSFileProviderItemIdentifier,
    ) {
        self.repository = repository
        self.containerItemIdentifier = containerItemIdentifier
        super.init()
    }

    override convenience init() {
        self.init(repository: nil, containerItemIdentifier: .workingSet)
    }

    func invalidate() {}

    func enumerateItems(
        for observer: any NSFileProviderEnumerationObserver,
        startingAt _: NSFileProviderPage,
    ) {
        guard let repository else {
            observer.finishEnumerating(upTo: nil)
            return
        }

        FireAndForget.onMain { [repository, containerItemIdentifier] in
            await repository.waitForFirstLoad()
            observer.didEnumerate(repository.items(in: containerItemIdentifier))
            observer.finishEnumerating(upTo: nil)
        }
    }

    func enumerateChanges(
        for observer: any NSFileProviderChangeObserver,
        from syncAnchor: NSFileProviderSyncAnchor,
    ) {
        observer.finishEnumeratingChanges(upTo: syncAnchor, moreComing: false)
    }

    func currentSyncAnchor(completionHandler: (NSFileProviderSyncAnchor?) -> Void) {
        completionHandler(nil)
    }
}

typealias EmptyEnumerator = Enumerator

@MainActor
final class FileExtension: NSObject, NSFileProviderReplicatedExtension, NSFileProviderThumbnailing {
    private let repository: Repository

    // periphery:ignore
    private var doorbellObserver: Reloader?

    required init(domain: NSFileProviderDomain) {
        repository = Repository(domain: domain)
        super.init()
        ProcessDiagnostics.startForExtension()
        doorbellObserver = Reloader([.fileExtension, .stdKitExecution]) { [weak self] in
            self?.repository.applyPreferences()
        }
        FireAndForget.onMain {
            await self.repository.loadArchive()
        }
    }

    func invalidate() {
        repository.invalidate()
        ProcessDiagnostics.markCleanExit()
    }

    func item(
        for identifier: NSFileProviderItemIdentifier,
        request _: NSFileProviderRequest,
        completionHandler: @escaping (NSFileProviderItem?, any Error?) -> Void,
    ) -> Progress {
        FireAndForget.onMain {
            do {
                try completionHandler(self.repository.item(for: identifier), nil)
            } catch {
                completionHandler(nil, error)
            }
        }
        return Progress()
    }

    func fetchContents(
        for itemIdentifier: NSFileProviderItemIdentifier,
        version _: NSFileProviderItemVersion?,
        request _: NSFileProviderRequest,
        completionHandler: @escaping (URL?, NSFileProviderItem?, any Error?) -> Void,
    ) -> Progress {
        let progress = Progress()
        FireAndForget.onMain {
            do {
                let (url, item) = try await self.repository.fetchContents(
                    for: itemIdentifier,
                    progress: progress,
                )
                completionHandler(url, item, nil)
            } catch {
                Logs.emit(
                    "fileExtension.fetch.failed",
                    category: .extensions,
                    level: .error,
                    message: failure("fetch entry contents"),
                    error: error,
                )
                completionHandler(nil, nil, error)
            }
        }
        return progress
    }

    func createItem(
        basedOn itemTemplate: any NSFileProviderItem,
        fields _: NSFileProviderItemFields,
        contents _: URL?,
        options _: NSFileProviderCreateItemOptions,
        request _: NSFileProviderRequest,
        completionHandler: (NSFileProviderItem?, NSFileProviderItemFields, Bool, any Error?) -> Void,
    ) -> Progress {
        completionHandler(nil, [], false, NSError.fileProviderErrorForCollision(with: itemTemplate))
        return Progress()
    }

    func modifyItem(
        _: any NSFileProviderItem,
        baseVersion _: NSFileProviderItemVersion,
        changedFields _: NSFileProviderItemFields,
        contents _: URL?,
        options _: NSFileProviderModifyItemOptions,
        request _: NSFileProviderRequest,
        completionHandler: (NSFileProviderItem?, NSFileProviderItemFields, Bool, any Error?) -> Void,
    ) -> Progress {
        completionHandler(nil, [], false, NSError.fileProvider(.noSuchItem))
        return Progress()
    }

    func deleteItem(
        identifier _: NSFileProviderItemIdentifier,
        baseVersion _: NSFileProviderItemVersion,
        options _: NSFileProviderDeleteItemOptions,
        request _: NSFileProviderRequest,
        completionHandler: (any Error?) -> Void,
    ) -> Progress {
        completionHandler(NSError.fileProvider(.deletionRejected))
        return Progress()
    }

    func enumerator(
        for containerItemIdentifier: NSFileProviderItemIdentifier,
        request _: NSFileProviderRequest,
    ) throws -> any NSFileProviderEnumerator {
        if containerItemIdentifier == .workingSet {
            return EmptyEnumerator()
        }
        guard containerItemIdentifier != .trashContainer else {
            throw NSError.fileProvider(.noSuchItem)
        }

        return Enumerator(
            repository: repository,
            containerItemIdentifier: containerItemIdentifier,
        )
    }

    func fetchThumbnails(
        for itemIdentifiers: [NSFileProviderItemIdentifier],
        requestedSize size: CGSize,
        perThumbnailCompletionHandler: @escaping (NSFileProviderItemIdentifier, Data?, any Error?) -> Void,
        completionHandler: @escaping (any Error?) -> Void,
    ) -> Progress {
        let progress = Progress(totalUnitCount: Int64(itemIdentifiers.count))
        FireAndForget.onMain {
            for identifier in itemIdentifiers {
                do {
                    let data = try await self.repository.thumbnailData(for: identifier, requestedSize: size)
                    perThumbnailCompletionHandler(identifier, data, nil)
                } catch {
                    perThumbnailCompletionHandler(identifier, nil, error)
                }
                progress.completedUnitCount += 1
            }
            completionHandler(nil)
        }
        return progress
    }
}
