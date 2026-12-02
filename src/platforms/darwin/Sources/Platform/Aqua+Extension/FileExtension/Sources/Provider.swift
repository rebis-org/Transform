import Backend
import Dx
import FileProvider
import Foundation

private struct MainActorTransfer<Value>: @unchecked Sendable {
    let value: Value
}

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

        let observer = MainActorTransfer(value: observer)
        FireAndForget.onMain { [repository, containerItemIdentifier, observer] in
            await repository.waitForFirstLoad()
            observer.value.didEnumerate(repository.items(in: containerItemIdentifier))
            observer.value.finishEnumerating(upTo: nil)
        }
    }
}

typealias EmptyEnumerator = Enumerator

final class FileExtension: NSObject, NSFileProviderReplicatedExtension, NSFileProviderThumbnailing {
    private let repository: Repository

    // periphery:ignore
    private var doorbellObserver: Reloader?

    required init(domain: NSFileProviderDomain) {
        let repository = Repository(domain: domain)
        self.repository = repository
        super.init()
        ProcessDiagnostics.startForExtension()
        doorbellObserver = Reloader([.fileExtension, .stdKitExecution]) {
            repository.applyPreferences()
        }
        FireAndForget.onMain {
            await repository.loadArchive()
        }
    }

    func invalidate() {
        performSelector(onMainThread: #selector(invalidateState), with: nil, waitUntilDone: true)
    }

    @MainActor
    @objc
    private func invalidateState() {
        repository.invalidate()
        ProcessDiagnostics.markCleanExit()
    }

    func item(
        for identifier: NSFileProviderItemIdentifier,
        request _: NSFileProviderRequest,
        completionHandler: @escaping (NSFileProviderItem?, any Error?) -> Void,
    ) -> Progress {
        let completionHandler = MainActorTransfer(value: completionHandler)
        FireAndForget.onMain { [repository, completionHandler] in
            do {
                try completionHandler.value(repository.item(for: identifier), nil)
            } catch {
                completionHandler.value(nil, error)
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
        let completionHandler = MainActorTransfer(value: completionHandler)
        FireAndForget.onMain { [repository, completionHandler] in
            do {
                let (url, item) = try await repository.fetchContents(
                    for: itemIdentifier,
                    progress: progress,
                )
                completionHandler.value(url, item, nil)
            } catch {
                Logs.emit(
                    "fileExtension.fetch.failed",
                    category: .extensions,
                    level: .error,
                    message: failure("fetch entry contents"),
                    error: error,
                )
                completionHandler.value(nil, nil, error)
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
        let perThumbnailCompletionHandler = MainActorTransfer(value: perThumbnailCompletionHandler)
        let completionHandler = MainActorTransfer(value: completionHandler)
        FireAndForget.onMain { [repository, perThumbnailCompletionHandler, completionHandler] in
            for identifier in itemIdentifiers {
                do {
                    let data = try await repository.thumbnailData(for: identifier, requestedSize: size)
                    perThumbnailCompletionHandler.value(identifier, data, nil)
                } catch {
                    perThumbnailCompletionHandler.value(identifier, nil, error)
                }
                progress.completedUnitCount += 1
            }
            completionHandler.value(nil)
        }
        return progress
    }
}
