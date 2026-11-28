import Foundation
import Network
import Synchronization

final class GatewayConnection: Sendable {
    static let queue = DispatchQueue(label: "com.uplinkswitch.uplinkdev.gateway", qos: .userInitiated, attributes: .concurrent)

    private let connection: NWConnection
    private let inbound: AsyncStream<Data>
    private let feed: AsyncStream<Data>.Continuation
    private struct Running {
        var task: Task<Void, Never>?
        var peerClosed = false
    }

    private let running = Mutex(Running())

    init(_ connection: NWConnection) {
        self.connection = connection
        (inbound, feed) = AsyncStream<Data>.makeStream()
    }

    func close() {
        feed.finish()
        peerClosed()
        connection.cancel()
    }

    func serve(_ handler: @escaping GatewayHTTPHandler) async {
        connection.start(queue: Self.queue)
        pump()
        defer { close() }

        var parser = GatewayHTTPParser()
        var arrivals = inbound.makeAsyncIterator()
        while true {
            let request: GatewayHTTPRequest?
            do {
                if try parser.needsContinue() {
                    try await send(GatewayHTTPResponse.head(status: 100, headers: .init()))
                }
                request = try parser.next()
            } catch let refusal as GatewayHTTPParseError {
                let body = GatewayJSON.fields(["error": .fields(["message": .string("Malformed HTTP request.")])])
                try? await send(GatewayHTTPResponse.json(refusal.status, body).encoded(keepAlive: false))
                return
            } catch {
                return
            }
            guard let request else {
                guard let data = await arrivals.next() else { return }
                parser.append(data)
                continue
            }
            let responder = GatewayResponder(connection: self, keepAlive: !request.wantsClose)
            let task = Task { await handler(request, responder) }
            let alreadyClosed = running.withLock { running in
                running.task = task
                return running.peerClosed
            }
            if alreadyClosed { task.cancel() }
            await task.value
            running.withLock { $0.task = nil }
            guard await responder.settle() else { return }
        }
    }

    private func pump() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty { feed.yield(data) }
            if error != nil || isComplete {
                feed.finish()
                peerClosed()
                return
            }
            pump()
        }
    }

    private func peerClosed() {
        running.withLock { running in
            running.peerClosed = true
            running.task?.cancel()
        }
    }

    func send(_ data: Data) async throws {
        guard !data.isEmpty else { return }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            })
        }
    }
}

public enum GatewayResponderError: Error, Sendable {
    case alreadyAnswered
    case clientGone
}

public actor GatewayResponder {
    private enum Phase {
        case waiting
        case streaming
        case finished
    }

    private let connection: GatewayConnection
    private let keepAlive: Bool
    private var phase = Phase.waiting
    private var broken = false

    public private(set) var bytesWritten = 0

    init(connection: GatewayConnection, keepAlive: Bool) {
        self.connection = connection
        self.keepAlive = keepAlive
    }

    public var hasStarted: Bool { phase != .waiting }

    public func respond(_ response: GatewayHTTPResponse) async {
        guard phase == .waiting else { return }
        phase = .finished
        await write(response.encoded(keepAlive: keepAlive))
    }

    public func begin(status: Int, headers: GatewayHTTPHeaders) async throws {
        guard phase == .waiting else { throw GatewayResponderError.alreadyAnswered }
        phase = .streaming
        await write(GatewayHTTPResponse.streamHead(status: status, headers: headers, keepAlive: keepAlive))
        if broken { throw GatewayResponderError.clientGone }
    }

    public func send(_ data: Data) async throws {
        guard phase == .streaming else { throw GatewayResponderError.alreadyAnswered }
        await write(GatewayHTTPResponse.chunk(data))
        if broken { throw GatewayResponderError.clientGone }
    }

    public func end() async {
        guard phase == .streaming else { return }
        phase = .finished
        await write(GatewayHTTPResponse.lastChunk)
    }

    func settle() async -> Bool {
        switch phase {
        case .waiting:
            let body = GatewayJSON.fields(["error": .fields(["message": .string("The gateway produced no response.")])])
            await respond(.json(500, body))
        case .streaming:
            broken = true
        case .finished:
            break
        }
        return keepAlive && !broken
    }

    private func write(_ data: Data) async {
        guard !broken else { return }
        do {
            try await connection.send(data)
            bytesWritten += data.count
        } catch {
            broken = true
        }
    }
}
