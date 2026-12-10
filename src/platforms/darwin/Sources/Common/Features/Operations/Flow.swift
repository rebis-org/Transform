public import Backend
public import Foundation
public import Shared
import Macros

@MemberwiseInit
@MemberwiseEquatable
public struct ExtensionFlow: Sendable, Equatable {
    public let presentation: OperationPresentation
    public let sourceBatches: [[URL]]
    public let destination: URL?
    public let runsAutomatically: Bool
}

extension ExtensionFlow {
    public static func flows(for request: ActionExtensionRequest) -> [ExtensionFlow] {
        switch request.action {
        case .open:
            []

        case .compress, .decompress:
            request.resolvedSourceURLs.map { url in
                ExtensionFlow(
                    presentation: request.action == .compress ? .compress : .decompress,
                    sourceBatches: [[url]],
                    destination: request.resolvedDestinationURL,
                    runsAutomatically: true,
                )
            }

        case .unarchive:
            request.resolvedSourceURLs.map { url in
                ExtensionFlow(
                    presentation: .unarchive,
                    sourceBatches: [[url]],
                    destination: request.resolvedDestinationURL,
                    runsAutomatically: true,
                )
            }

        case .archive:
            [
                ExtensionFlow(
                    presentation: .archive,
                    sourceBatches: [request.resolvedSourceURLs],
                    destination: request.resolvedDestinationURL,
                    runsAutomatically: true,
                ),
            ]
        }
    }

    public static func nextInstallable(
        in queue: inout [ExtensionFlow],
        occupied: Set<OperationKind>,
    ) -> ExtensionFlow? {
        while let flow = queue.first {
            let sources = flow.sourceBatches.flatMap(\.self)
            guard !sources.isEmpty else {
                queue.removeFirst()
                continue
            }

            if let kind = flow.presentation.operationKind, occupied.contains(kind) {
                return nil
            }
            queue.removeFirst()
            return flow
        }
        return nil
    }
}
