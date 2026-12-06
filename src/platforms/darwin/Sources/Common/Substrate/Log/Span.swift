import os

public struct LogSpan: Sendable {
    public let ref: SpanRef

    let start: ContinuousClock.Instant

    init(id: String, name: String) {
        ref = SpanRef(id: id, name: name)
        start = .now
    }

    var elapsedSeconds: Double {
        (ContinuousClock.now - start).secondsValue
    }
}

enum SpanOutcome: String, Sendable {
    case ok = "ok"
    case failed = "failed"
}

extension Log {
    public func withSpan<T>(
        _ name: String,
        category: LogCategory,
        location: Location = Location(),
        _ body: (LogSpan) throws -> T,
    ) rethrows -> T {
        let scope = beginSpan(name, category: category, location: location)
        do {
            let value = try SpanRef.$current.withValue(scope.span.ref) {
                try body(scope.span)
            }
            scope.end(on: self, outcome: .ok, error: nil)
            return value
        } catch {
            scope.end(on: self, outcome: .failed, error: error)
            throw error
        }
    }

    public func withSpan<T: Sendable>(
        _ name: String,
        category: LogCategory,
        location: Location = Location(),
        _ body: @Sendable (LogSpan) async throws -> T,
    ) async rethrows -> T {
        let scope = beginSpan(name, category: category, location: location)
        do {
            let value = try await SpanRef.$current.withValue(scope.span.ref) {
                try await body(scope.span)
            }
            scope.end(on: self, outcome: .ok, error: nil)
            return value
        } catch {
            scope.end(on: self, outcome: .failed, error: error)
            throw error
        }
    }

    func beginSpan(
        _ name: String,
        category: LogCategory,
        location: Location,
    ) -> Scope {
        let span = LogSpan(id: nextSpanID(), name: name)
        let signposter = Signposts.shared(for: category, subsystem: subsystem)
        emit(
            Event(
                name: SpanRef.beginName,
                level: .debug,
                fields: [SpanRef.Key.name: .text(name)],
                location: location,
                span: span.ref,
            ),
            category: category,
        )
        return Scope(
            span: span,
            signposter: signposter,
            signpost: signposter.beginInterval("Span"),
            category: category,
            location: location,
        )
    }
}

extension Log {
    struct Scope: ~Copyable {
        let span: LogSpan
        let signposter: OSSignposter
        let signpost: OSSignpostIntervalState
        let category: LogCategory
        let location: Location

        consuming func end(on log: Log, outcome: SpanOutcome, error: any Error?) {
            signposter.endInterval("Span", signpost)

            let seconds = span.elapsedSeconds
            var fields: Fields = [
                SpanRef.Key.name: .text(span.ref.name),
                SpanRef.Key.outcome: .text(outcome.rawValue),
                SpanRef.Key.seconds: .real(seconds),
            ]
            if let error {
                fields.merge(ErrorSnapshot(error: error).facts) { _, new in new }
            }
            log.emit(
                Event(
                    name: SpanRef.endName,
                    level: outcome == .ok ? .debug : .error,
                    fields: fields,
                    location: location,
                    span: span.ref,
                ),
                category: category,
            )
            log.meters.timer("span.\(span.ref.name)").record(seconds: seconds)
        }
    }
}

private let spanSequence = Locked(UInt64(0))

private func nextSpanID() -> String {
    spanSequence.withLock { sequence in
        sequence &+= 1
        return String(sequence, radix: 16, uppercase: true)
    }
}

enum Signposts {
    private static let signposters = Locked([Identity: OSSignposter]())

    static func shared(for category: LogCategory, subsystem: String) -> OSSignposter {
        signposters.cached(Identity(subsystem: subsystem, category: category.rawValue)) { _ in
            OSSignposter(subsystem: subsystem, category: category.rawValue)
        }
    }
}
