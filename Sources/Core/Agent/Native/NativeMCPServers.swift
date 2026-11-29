import Foundation

public actor NativeMCPServers {
    public struct Source: Sendable {
        public static let loginShellReadiness: @Sendable () async -> Void = { await LoginShellPath.ready() }

        public let name: String
        public let isBridge: Bool
        public let waitsForLoginPath: Bool
        public let readiness: @Sendable () async -> Void
        public let connect: @Sendable () -> (any NativeMCPConnection)?

        public init(
            name: String, isBridge: Bool = false, waitsForLoginPath: Bool = false,
            readiness: @escaping @Sendable () async -> Void = Source.loginShellReadiness,
            connect: @escaping @Sendable () -> (any NativeMCPConnection)?
        ) {
            self.name = name
            self.isBridge = isBridge
            self.waitsForLoginPath = waitsForLoginPath
            self.readiness = readiness
            self.connect = connect
        }
    }

    public struct Snapshot: Sendable {
        public var bridge: (any NativeMCPConnection)?
        public var bridgeTools: [NativeMCPClient.Tool] = []
        public var hubTools: [NativeHubTool] = []
        public var notice: String?
    }

    private enum Outcome {
        case pending
        case ready([NativeMCPClient.Tool])
        case failed(String)
    }

    private struct Server {
        let source: Source
        var generation = 0
        var turn = 0
        var began = ContinuousClock.now
        var connection: (any NativeMCPConnection)?
        var attempt: Task<Void, Never>?
        var outcome: Outcome?
    }

    public static let cannotStart = "it could not be started"

    private let deadline: Duration
    private var servers: [Server]
    private var turn = 0
    private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var lastNotice: String?

    public init(_ sources: [Source], deadline: Duration = NativeMCPClient.connectDeadline) {
        self.deadline = deadline
        self.servers = sources.map { Server(source: $0) }
    }

    public var isEmpty: Bool { servers.isEmpty }

    public func start() {
        for index in servers.indices where servers[index].outcome == nil {
            begin(index, forTurn: max(turn, 1))
        }
    }

    public func snapshot() async -> Snapshot {
        let waitingSince = ContinuousClock.now
        turn += 1
        for index in servers.indices {
            switch servers[index].outcome {
            case nil: begin(index, forTurn: turn)
            case .failed? where servers[index].turn < turn: begin(index, forTurn: turn)
            default: break
            }
        }
        await waitForPending(since: waitingSince)
        var out = Snapshot()
        var missing: [String] = []
        for server in servers {
            switch server.outcome {
            case .ready(let tools)?:
                guard let connection = server.connection else { continue }
                if server.source.isBridge {
                    out.bridge = connection
                    out.bridgeTools = tools
                } else {
                    out.hubTools += tools.map { NativeHubTool(server: server.source.name, tool: $0, connection: connection) }
                        .filter(\.isOfferable)
                }
            case .failed(let reason)?:
                missing.append("\(server.source.name) (\(Self.trimmed(reason)))")
            case .pending?, nil:
                missing.append("\(server.source.name) (still starting; its tools join from the next message)")
            }
        }
        let notice = missing.isEmpty ? nil : Self.sentence(missing)
        out.notice = notice == lastNotice ? nil : notice
        lastNotice = notice
        return out
    }

    public func stop() async {
        let running = servers.compactMap(\.connection)
        for index in servers.indices {
            servers[index].attempt?.cancel()
            servers[index].attempt = nil
            servers[index].connection = nil
            servers[index].outcome = nil
            servers[index].generation += 1
        }
        lastNotice = nil
        release()
        for connection in running { await connection.stop() }
    }

    static func sentence(_ missing: [String]) -> String {
        "Not available for this message: " + missing.joined(separator: ", ")
            + ". A server that failed is tried again with the next message."
    }

    private static func trimmed(_ reason: String) -> String {
        var text = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix(".") { text.removeLast() }
        return text.isEmpty ? "it gave no reason" : text
    }

    private func begin(_ index: Int, forTurn turn: Int) {
        let old = servers[index].connection
        servers[index].attempt?.cancel()
        servers[index].generation += 1
        servers[index].turn = turn
        servers[index].began = .now
        servers[index].connection = nil
        servers[index].outcome = .pending
        let generation = servers[index].generation
        let source = servers[index].source
        servers[index].attempt = Task { [weak self] in
            if let old { await old.stop() }
            if source.waitsForLoginPath { await source.readiness() }
            guard let connection = source.connect() else {
                await self?.settle(index, generation, connection: nil, .failed(Self.cannotStart))
                return
            }
            await self?.adopt(index, generation, connection)
            do {
                let tools = try await connection.tools()
                await self?.settle(index, generation, connection: connection, .ready(tools))
            } catch {
                await self?.settle(index, generation, connection: connection, .failed(error.readableMessage))
            }
        }
    }

    private func adopt(_ index: Int, _ generation: Int, _ connection: any NativeMCPConnection) async {
        guard servers[index].generation == generation else {
            await connection.stop()
            return
        }
        servers[index].connection = connection
    }

    private func settle(_ index: Int, _ generation: Int, connection: (any NativeMCPConnection)?, _ outcome: Outcome) async {
        guard servers[index].generation == generation else {
            await connection?.stop()
            return
        }
        servers[index].outcome = outcome
        servers[index].attempt = nil
        if case .failed = outcome {
            servers[index].connection = nil
            await connection?.stop()
        }
        if !hasPending { release() }
    }

    private var hasPending: Bool {
        servers.contains { if case .pending? = $0.outcome { true } else { false } }
    }

    private func waitForPending(since waitingSince: ContinuousClock.Instant) async {
        guard hasPending else { return }
        let until = waitingSince.advanced(by: deadline)
        let id = UUID()
        let timer = Task { [weak self] in
            try? await Task.sleep(until: until, clock: .continuous)
            await self?.release(id)
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if hasPending { waiters[id] = continuation } else { continuation.resume() }
            }
        } onCancel: {
            Task { [weak self] in await self?.release(id) }
        }
        timer.cancel()
    }

    private func release(_ id: UUID) {
        waiters.removeValue(forKey: id)?.resume()
    }

    private func release() {
        let all = waiters.values
        waiters.removeAll()
        for waiter in all { waiter.resume() }
    }
}
