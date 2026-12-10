public import Backend
public import Foundation
public import Shared
import Macros

@Client
public struct ArchiveProbe: Sendable {
    public var probe: @Sendable (_ format: Format, _ url: URL, _ rules: [Exclusions.Rule]) -> ArchiveEncryption?
}

extension ArchiveProbe {
    public static let unknown = Self { _, _, _ in nil }

    public static func live(_ backend: ArchiveBackendClient) -> Self {
        Self { format, url, rules in
            classify(format: format, rules: rules) { password in
                try backend.listArchive(format, url, password)
            }
        }
    }

    static func classify(
        format: Format,
        rules: [Exclusions.Rule],
        list: (_ password: String?) throws -> [StdKitListedEntry],
    ) -> ArchiveEncryption? {
        do {
            return try answer(for: format, entries: list(nil), rules: rules)
        } catch let error as StdKitError {
            guard error.code == .unsupportedOperation,
                  headerHidesEntries(format: format, list: list)
            else { return nil }

            return .encrypted(readableEntries: false)
        } catch {
            return nil
        }
    }

    private static func answer(
        for format: Format,
        entries: [StdKitListedEntry],
        rules: [Exclusions.Rule],
    ) -> ArchiveEncryption? {
        let evaluator = Exclusions.evaluator(for: rules)
        let considered = entries.filter {
            $0.kind != .directory && !evaluator.isExcluded(path: $0.name)
        }
        if considered.contains(where: \.isEncrypted) {
            return .encrypted(readableEntries: considered.contains { !$0.isEncrypted })
        }
        return format.listingReportsEntryEncryption ? .clear : nil
    }

    private static func headerHidesEntries(
        format: Format,
        list: (_ password: String?) throws -> [StdKitListedEntry],
    ) -> Bool {
        guard format == .sevenZip else { return false }

        do {
            _ = try list(unacceptableCredential)
            return false
        } catch let error as StdKitError {
            return error.code == .wrongPassword
        } catch {
            return false
        }
    }

    private static let unacceptableCredential = "__transform-probe__"
}
