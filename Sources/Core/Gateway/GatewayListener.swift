import Foundation
import Network
import Synchronization

public typealias GatewayHTTPHandler = @Sendable (GatewayHTTPRequest, GatewayResponder) async -> Void

public enum GatewayListenerError: Error, Equatable, Sendable {
    case noPortAvailable(preferred: UInt16)

    public var readableMessage: String {
        switch self {
        case .noPortAvailable(let preferred):
            "No loopback port could be bound, starting from \(preferred)."
        }
    }
}

public final class GatewayListener: Sendable {
    public static let loopbackHost = "127.0.0.1"
    public static let defaultFallbackSpan = 20

    public let port: UInt16
    public let preferredPort: UInt16

    private let listener: NWListener
    private let connections = Mutex<[ObjectIdentifier: GatewayConnection]>([:])
    private let stopped = Mutex(false)

    public var baseURL: String { "http://\(Self.loopbackHost):\(port)" }

    public var usedFallback: Bool { preferredPort != 0 && port != preferredPort }

    var openConnections: Int { connections.withLock { $0.count } }

    private init(listener: NWListener, port: UInt16, preferredPort: UInt16) {
        self.listener = listener
        self.port = port
        self.preferredPort = preferredPort
    }

    public static func candidates(preferred: UInt16, span: Int) -> [UInt16] {
        guard preferred != 0 else { return [0] }
        var out: [UInt16] = []
        for offset in 0 ... max(span, 0) {
            let candidate = Int(preferred) + offset
            if candidate <= Int(UInt16.max) { out.append(UInt16(candidate)) }
        }
        return out + [0]
    }

    public static func start(
        preferredPort: UInt16,
        fallbackSpan: Int = GatewayListener.defaultFallbackSpan,
        handler: @escaping GatewayHTTPHandler
    ) async throws -> GatewayListener {
        for candidate in candidates(preferred: preferredPort, span: fallbackSpan) {
            let relay = ConnectionRelay()
            guard let bound = await bind(port: candidate, relay: relay) else { continue }
            let gateway = GatewayListener(listener: bound.listener, port: bound.port, preferredPort: preferredPort)
            relay.deliver { [weak gateway] connection in
                guard let gateway else {
                    connection.cancel()
                    return
                }
                gateway.accept(connection, handler: handler)
            }
            return gateway
        }
        throw GatewayListenerError.noPortAvailable(preferred: preferredPort)
    }

    private static func bind(port: UInt16, relay: ConnectionRelay) async -> (listener: NWListener, port: UInt16)? {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = .hostPort(
            host: .ipv4(.loopback),
            port: NWEndpoint.Port(rawValue: port) ?? .any
        )
        guard let listener = try? NWListener(using: parameters) else { return nil }
        listener.newConnectionHandler = { relay.take($0) }
        let ready: Bool = await withCheckedContinuation { continuation in
            let resumed = Mutex(false)
            listener.stateUpdateHandler = { state in
                let outcome: Bool
                switch state {
                case .ready: outcome = true
                case .failed, .waiting, .cancelled: outcome = false
                default: return
                }
                let first = resumed.withLock { done in
                    defer { done = true }
                    return !done
                }
                if first { continuation.resume(returning: outcome) }
            }
            listener.start(queue: GatewayConnection.queue)
        }
        listener.stateUpdateHandler = nil
        guard ready, let bound = listener.port?.rawValue, bound != 0 else {
            listener.cancel()
            return nil
        }
        return (listener, bound)
    }

    private func accept(_ connection: NWConnection, handler: @escaping GatewayHTTPHandler) {
        guard !stopped.withLock({ $0 }) else {
            connection.cancel()
            return
        }
        let served = GatewayConnection(connection)
        let key = ObjectIdentifier(served)
        connections.withLock { $0[key] = served }
        Task { [weak self] in
            await served.serve(handler)
            self?.connections.withLock { $0[key] = nil }
        }
    }

    public func stop() {
        let already = stopped.withLock { done in
            defer { done = true }
            return done
        }
        guard !already else { return }
        listener.cancel()
        let open = connections.withLock { held in
            defer { held.removeAll() }
            return Array(held.values)
        }
        for connection in open { connection.close() }
    }

    deinit {
        listener.cancel()
    }
}

private final class ConnectionRelay: Sendable {
    private struct State {
        var waiting: [NWConnection] = []
        var deliver: (@Sendable (NWConnection) -> Void)?
    }

    private let state = Mutex(State())

    func take(_ connection: NWConnection) {
        let deliver = state.withLock { state -> (@Sendable (NWConnection) -> Void)? in
            if state.deliver == nil { state.waiting.append(connection) }
            return state.deliver
        }
        deliver?(connection)
    }

    func deliver(_ handler: @escaping @Sendable (NWConnection) -> Void) {
        let waiting = state.withLock { state -> [NWConnection] in
            state.deliver = handler
            defer { state.waiting.removeAll() }
            return state.waiting
        }
        for connection in waiting { handler(connection) }
    }
}
