public import Backend
public import Foundation
import Macros

@MemberwiseInit
public struct CompletionInput: Sendable {
    public var kind: OperationKind
    public var revealURLs: [URL]
    public var source: URL?

    public var extraction: ExtractionPreferences
    public var revealsInFinderAfterCompletion: Bool
}

public enum OperationCompletionEffect {
    public static func run(
        _ input: CompletionInput,
        workspace: WorkspaceClient,
        clock: ClockClient,
    ) async {
        if input.kind == .unarchive {
            if input.extraction.openAfterExtractionDelay > 0 {
                try? await clock.sleep(.seconds(input.extraction.openAfterExtractionDelay))
            }
            switch input.extraction.openAfterExtractionBehavior {
            case .reveal:
                await workspace.revealInFinder(input.revealURLs)

            case .open:
                for url in input.revealURLs {
                    await workspace.openURL(url)
                }

            case .doNothing:
                break
            }
            if input.extraction.movesArchiveToTrashAfterExtraction, let source = input.source {
                _ = await workspace.moveToTrash(source)
            }
        } else if input.revealsInFinderAfterCompletion {
            await workspace.revealInFinder(input.revealURLs)
        }
    }
}
