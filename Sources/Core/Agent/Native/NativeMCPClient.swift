import Foundation

public actor NativeMCPClient: NativeMCPConnection {
    public struct Tool: Sendable, Hashable {
        public let name: String
        public let description: String?
        public let schema: GatewayJSON

        public init(name: String, description: String?, schema: GatewayJSON) {
            self.name = name
            self.description = description
            self.schema = schema
        }

        public var definition: GatewayTool {
            GatewayTool(name: NativeToolKind.bridge(name).modelName, description: description, schema: schema)
        }
    }

    public static let protocolVersion = "2025-06-18"
    public static let requestTimeout = Duration.seconds(120)
    public static let connectDeadline = Duration.seconds(12)
    public static let pageLimit = 20

    private let launch: AgentLaunch
    private let makeProcess: @Sendable (AgentLaunch) -> any AgentProcessing
    private let timeout: Duration
    private let label: String
    private var process: (any AgentProcessing)?
    private var readTask: Task<Void, Never>?
    private var nextRequest = 1
    private var pending: [Int: CheckedContinuation<GatewayJSON, Error>] = [:]
    private var closedReason: String?
    private var started = false

    public init(
        launch: AgentLaunch,
        makeProcess: @escaping @Sendable (AgentLaunch) -> any AgentProcessing = ACPClient.spawn,
        timeout: Duration = NativeMCPClient.requestTimeout,
        label: String = NativeMCPClient.bridgeLabel
    ) {
        self.launch = launch
        self.makeProcess = makeProcess
        self.timeout = timeout
        self.label = label
    }

    public static let bridgeLabel = "The workspace bridge"

    public static func label(forServer name: String) -> String {
        "The MCP server \(name)"
    }

    public static func launch(
        for attachment: BridgeAttachment, cwd: String, environment: [String: String]
    ) -> AgentLaunch {
        AgentLaunch(
            executable: attachment.shimPath,
            arguments: [],
            cwd: cwd,
            environment: AgentAccountEnvironment.apply(launching: .native, as: nil, to: environment)
                .merging(attachment.environment) { _, bridge in bridge }
        )
    }

    public var isAlive: Bool { started && closedReason == nil && (process?.isRunning ?? false) }

    public func start() async throws {
        if let closedReason { throw NativeToolFailure(closedReason) }
        guard !started else { return }
        started = true
        let process = makeProcess(launch)
        self.process = process
        let lines = process.lines
        readTask = Task { [weak self] in await self?.read(lines) }
        _ = try await request("initialize", params: Self.initializeParams)
        write(.fields(["jsonrpc": .string("2.0"), "method": .string("notifications/initialized")]))
    }

    public func tools() async throws -> [Tool] {
        try await start()
        var out: [Tool] = []
        var cursor: String?
        for _ in 0 ..< Self.pageLimit {
            let result = try await request("tools/list", params: cursor.map { .fields(["cursor": .string($0)]) })
            out += Self.tools(in: result)
            guard let next = result["nextCursor"]?.string, !next.isEmpty else { break }
            cursor = next
        }
        return out
    }

    public func call(_ name: String, arguments: GatewayJSON) async throws -> NativeToolOutcome {
        try await start()
        let result = try await request("tools/call", params: .fields([
            "name": .string(name),
            "arguments": arguments,
        ]))
        return Self.outcome(of: result)
    }

    public static let initializeParams = GatewayJSON.fields([
        "protocolVersion": .string(protocolVersion),
        "capabilities": .object([]),
        "clientInfo": .fields(["name": .string("UplinkDev"), "version": .string("1.0")]),
    ])

    public static func tools(in result: GatewayJSON) -> [Tool] {
        (result["tools"]?.items ?? []).compactMap { item in
            guard let name = item["name"]?.string, !name.isEmpty else { return nil }
            return Tool(
                name: name,
                description: item["description"]?.string,
                schema: item["inputSchema"] ?? .fields(["type": .string("object")])
            )
        }
    }

    public static func outcome(of result: GatewayJSON) -> NativeToolOutcome {
        var parts: [String] = []
        for block in result["content"]?.items ?? [] {
            switch block["type"]?.string {
            case "text": parts.append(block["text"]?.string ?? "")
            case "image": parts.append("[an image the tool returned, not shown to text models]")
            case "resource": parts.append(block["resource"]?["text"]?.string ?? block["resource"]?["uri"]?.string ?? "")
            default: parts.append(block.text)
            }
        }
        if parts.isEmpty, let structured = result["structuredContent"] { parts.append(structured.text) }
        return NativeToolOutcome(text: parts.joined(separator: "\n"), isError: result["isError"]?.bool ?? false)
    }

    public func stop() {
        guard let process else { return }
        process.closeStdin()
        process.terminate()
        finish("\(label) was stopped.")
    }

    private func request(_ method: String, params: GatewayJSON?) async throws -> GatewayJSON {
        if let closedReason { throw NativeToolFailure(closedReason) }
        let number = nextRequest
        nextRequest += 1
        let watchdog = Task { [weak self, timeout] in
            try await Task.sleep(for: timeout)
            await self?.abandon(number, method: method)
        }
        defer { watchdog.cancel() }
        return try await withCheckedThrowingContinuation { continuation in
            pending[number] = continuation
            write(.fields([
                "jsonrpc": .string("2.0"),
                "id": .integer(number),
                "method": .string(method),
                "params": params,
            ]))
        }
    }

    private func abandon(_ number: Int, method: String) {
        pending.removeValue(forKey: number)?.resume(throwing: NativeToolFailure(
            "\(label) did not answer \(method) in time."
        ))
    }

    private func write(_ message: GatewayJSON) {
        process?.writeLine(message.text)
    }

    private func read(_ lines: AsyncThrowingStream<String, Error>) async {
        do {
            for try await line in lines { handle(line) }
            finish("\(label) stopped running.")
        } catch {
            finish("\(label) stopped: \(error.readableMessage)")
        }
    }

    private func handle(_ line: String) {
        guard let message = GatewayJSON.parse(line), message.members != nil,
              let number = message["id"]?.int else { return }
        if message["method"] != nil {
            write(.fields([
                "jsonrpc": .string("2.0"),
                "id": .integer(number),
                "error": .fields(["code": .integer(-32_601), "message": .string("UplinkDev does not answer requests from an MCP server.")]),
            ]))
            return
        }
        guard let waiter = pending.removeValue(forKey: number) else { return }
        if let error = message["error"] {
            waiter.resume(throwing: NativeToolFailure(error["message"]?.string ?? "\(label) answered with an error."))
        } else {
            waiter.resume(returning: message["result"] ?? .object([]))
        }
    }

    private func finish(_ reason: String) {
        guard closedReason == nil else { return }
        closedReason = reason
        let waiters = pending
        pending.removeAll()
        for waiter in waiters.values { waiter.resume(throwing: NativeToolFailure(reason)) }
        process = nil
        readTask = nil
    }
}
