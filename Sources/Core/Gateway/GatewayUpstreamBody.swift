import Foundation
import Synchronization

final class GatewayUpstreamBody: Sendable {
    static let highWater = 1_048_576
    static let lowWater = 262_144

    private struct State {
        var chunks: [Data] = []
        var head = 0
        var buffered = 0
        var paused = false
        var ended = false
        var failure: (any Error)?
        var waiter: CheckedContinuation<Data?, any Error>?
    }

    private enum Arrival {
        case handed(CheckedContinuation<Data?, any Error>)
        case pause
        case kept
    }

    private enum Taking {
        case chunk(Data, resumes: Bool)
        case end((any Error)?)
        case wait
    }

    private let state = Mutex(State())
    private let highWater: Int
    private let lowWater: Int
    private let pause: @Sendable () -> Void
    private let resume: @Sendable () -> Void
    private let cancel: @Sendable () -> Void

    init(
        highWater: Int = GatewayUpstreamBody.highWater,
        lowWater: Int = GatewayUpstreamBody.lowWater,
        pause: @escaping @Sendable () -> Void,
        resume: @escaping @Sendable () -> Void,
        cancel: @escaping @Sendable () -> Void
    ) {
        self.highWater = highWater
        self.lowWater = min(lowWater, highWater)
        self.pause = pause
        self.resume = resume
        self.cancel = cancel
    }

    var stream: AsyncThrowingStream<Data, any Error> {
        AsyncThrowingStream(unfolding: { [self] in try await next() })
    }

    var bufferedBytes: Int { state.withLock { $0.buffered } }

    var isPaused: Bool { state.withLock { $0.paused } }

    func push(_ data: Data) {
        let arrival = state.withLock { state -> Arrival in
            guard !state.ended else { return .kept }
            if let waiter = state.waiter {
                state.waiter = nil
                return .handed(waiter)
            }
            state.chunks.append(data)
            state.buffered += data.count
            guard !state.paused, state.buffered > highWater else { return .kept }
            state.paused = true
            return .pause
        }
        switch arrival {
        case .handed(let waiter): waiter.resume(returning: data)
        case .pause: pause()
        case .kept: break
        }
    }

    func end(_ failure: (any Error)? = nil) {
        let waiter = state.withLock { state -> CheckedContinuation<Data?, any Error>? in
            guard !state.ended else { return nil }
            state.ended = true
            state.failure = failure
            defer { state.waiter = nil }
            return state.waiter
        }
        if let failure { waiter?.resume(throwing: failure) } else { waiter?.resume(returning: nil) }
    }

    private func abandon() {
        let waiter = state.withLock { state -> CheckedContinuation<Data?, any Error>? in
            state.ended = true
            state.failure = nil
            state.chunks = []
            state.head = 0
            state.buffered = 0
            defer { state.waiter = nil }
            return state.waiter
        }
        cancel()
        waiter?.resume(returning: nil)
    }

    func next() async throws -> Data? {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data?, any Error>) in
                let taking = state.withLock { state -> Taking in
                    if state.head < state.chunks.count {
                        let chunk = state.chunks[state.head]
                        state.head += 1
                        state.buffered -= chunk.count
                        if state.head == state.chunks.count {
                            state.chunks.removeAll(keepingCapacity: true)
                            state.head = 0
                        }
                        let resumes = state.paused && state.buffered <= lowWater
                        if resumes { state.paused = false }
                        return .chunk(chunk, resumes: resumes)
                    }
                    if state.ended {
                        defer { state.failure = nil }
                        return .end(state.failure)
                    }
                    state.waiter = continuation
                    return .wait
                }
                switch taking {
                case .chunk(let chunk, let resumes):
                    if resumes { resume() }
                    continuation.resume(returning: chunk)
                case .end(let failure):
                    if let failure { continuation.resume(throwing: failure) } else { continuation.resume(returning: nil) }
                case .wait:
                    break
                }
            }
        } onCancel: {
            abandon()
        }
    }
}
