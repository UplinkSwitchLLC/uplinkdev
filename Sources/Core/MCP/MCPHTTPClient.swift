import Foundation

public actor MCPHTTPClient: NativeMCPConnection {
    public typealias Send = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    public static let urlSession: Send = { request in try await URLSession.shared.data(for: request) }
    public static let sessionHeader = "Mcp-Session-Id"
    public static let versionHeader = "MCP-Protocol-Version"

    private let url: URL
    private let headers: [String: String]
    private let send: Send
    private let timeout: Duration
    private let label: String
    private var session: String?
    private var nextRequest = 1
    private var started = false
    private var stopped = false

    public init(
        url: URL,
        headers: [String: String] = [:],
        label: String,
        timeout: Duration = NativeMCPClient.requestTimeout,
        send: @escaping Send = MCPHTTPClient.urlSession
    ) {
        self.url = url
        self.headers = headers
        self.label = label
        self.timeout = timeout
        self.send = send
    }

    public func start() async throws {
        guard !started else { return }
        _ = try await request("initialize", params: NativeMCPClient.initializeParams)
        started = true
        _ = try await post(.fields(["jsonrpc": .string("2.0"), "method": .string("notifications/initialized")]))
    }

    public func tools() async throws -> [NativeMCPClient.Tool] {
        try await start()
        var out: [NativeMCPClient.Tool] = []
        var cursor: String?
        for _ in 0 ..< NativeMCPClient.pageLimit {
            let result = try await request("tools/list", params: cursor.map { .fields(["cursor": .string($0)]) })
            out += NativeMCPClient.tools(in: result)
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
        return NativeMCPClient.outcome(of: result)
    }

    public func stop() {
        stopped = true
    }

    private func request(_ method: String, params: GatewayJSON?) async throws -> GatewayJSON {
        let number = nextRequest
        nextRequest += 1
        let (data, response) = try await post(.fields([
            "jsonrpc": .string("2.0"),
            "id": .integer(number),
            "method": .string(method),
            "params": params,
        ]))
        if let found = response.value(forHTTPHeaderField: Self.sessionHeader), !found.isEmpty { session = found }
        let contentType = response.value(forHTTPHeaderField: "Content-Type") ?? ""
        let messages = contentType.contains("text/event-stream")
            ? Self.events(in: data)
            : [GatewayJSON.parse(String(decoding: data, as: UTF8.self))].compactMap { $0 }
        guard let answer = messages.first(where: { $0["id"]?.int == number }) else {
            throw NativeToolFailure("\(label) gave no answer to \(method).")
        }
        if let error = answer["error"] {
            throw NativeToolFailure(error["message"]?.string ?? "\(label) answered with an error.")
        }
        return answer["result"] ?? .object([])
    }

    private func post(_ message: GatewayJSON) async throws -> (Data, HTTPURLResponse) {
        if stopped { throw NativeToolFailure("\(label) was stopped.") }
        var request = URLRequest(url: url, timeoutInterval: Double(timeout.components.seconds))
        request.httpMethod = "POST"
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        if let session { request.setValue(session, forHTTPHeaderField: Self.sessionHeader) }
        if started { request.setValue(NativeMCPClient.protocolVersion, forHTTPHeaderField: Self.versionHeader) }
        request.httpBody = message.data
        let (data, response) = try await send(request)
        guard let http = response as? HTTPURLResponse else { throw NativeToolFailure("\(label) did not answer over HTTP.") }
        guard (200 ..< 300).contains(http.statusCode) else {
            throw NativeToolFailure("\(label) answered HTTP \(http.statusCode).")
        }
        return (data, http)
    }

    static func events(in data: Data) -> [GatewayJSON] {
        var messages: [GatewayJSON] = []
        var buffer: [String] = []
        let lines = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
        for line in lines + [""] {
            if line.isEmpty {
                if !buffer.isEmpty, let parsed = GatewayJSON.parse(buffer.joined(separator: "\n")) { messages.append(parsed) }
                buffer = []
            } else if line.hasPrefix("data:") {
                buffer.append(String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces))
            }
        }
        return messages
    }
}
