public import Foundation
public import ModsABI
import Darwin

public final class ModsHelperServer {
    public let input: FileHandle
    public let output: FileHandle
    public let hostVersion: String
    public private(set) var shouldExit = false

    private let frames: FrameReader
    private let reducer: Reducer

    public init(
        input: FileHandle,
        output: FileHandle,
        hostVersion: String = ModsHostVersion.host,
        environment: [String: String] = ProcessInfo.processInfo.environment,
    ) {
        self.input = input
        self.output = output
        self.hostVersion = hostVersion
        let cancellation = ModsCancellation()
        let frames = FrameReader(input: input, cancellation: cancellation)
        self.frames = frames
        reducer = Reducer(
            cancellation: cancellation,
            frames: frames,
            output: output,
            environment: environment,
            hostVersion: hostVersion,
        )
    }

    public func handle(_ request: ModsRequest) -> ModsResponse {
        reducer.handle(request)
    }

    public func run() {
        ModsSignals.ignorePeerClosure()
        frames.start()

        while !shouldExit {
            guard let read = frames.take(matching: { _ in true }, until: .infinity) else { return }

            let effects: [Effect]
            switch read {
            case let .frame(kind, payload):
                effects = reducer.reduce(kind, payload)

            case let .refused(status, diagnostic):
                effects = [.respond(ModsResponse(id: 0, status: status, diagnostic: diagnostic)), .exit]

            case .end:
                return
            }
            perform(effects)
            enforceBudget()
        }
    }

    package func reduce(_ kind: ModsFrameKind, _ payload: [UInt8]) -> [Effect] {
        reducer.reduce(kind, payload)
    }

    private func enforceBudget() {
        guard let limits = reducer.installedLimits,
              limits[.processMemoryBytes] > 0,
              let footprint = Footprint.current(),
              footprint > UInt64(limits[.processMemoryBytes]) else { return }

        shouldExit = true
        exit(ModsHelperExit.processBudget)
    }

    private func perform(_ effects: [Effect]) {
        for effect in effects {
            switch effect {
            case let .respond(response):
                let payload = ModsCodec.emit(response.tree)
                let bytes: [UInt8]
                if payload.count > ModsWire.maxPayloadBytes {
                    let refusal = ModsResponse(
                        id: response.id,
                        status: .resourceLimit,
                        diagnostic: "The response exceeds the frame bound.",
                    )
                    bytes = ModsCodec.emit(refusal.tree)
                } else {
                    bytes = payload
                }
                if ModsFrame.write(kind: .response, payload: bytes, to: output) != nil {
                    shouldExit = true
                }

            case .exit:
                shouldExit = true
            }
        }
    }
}
