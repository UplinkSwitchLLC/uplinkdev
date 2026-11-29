import Foundation
import Synchronization

public struct UplinkCommandReply: Sendable, Equatable {
    public let text: String
    public let isError: Bool
    public let images: Int

    public init(text: String, isError: Bool, images: Int = 0) {
        self.text = text
        self.isError = isError
        self.images = images
    }

    static func from(_ line: String) -> UplinkCommandReply? {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(line.utf8)) else { return nil }
        if let error = value["error"] {
            return UplinkCommandReply(text: error["message"]?.stringValue ?? "UplinkDev refused the call.", isError: true)
        }
        guard let result = value["result"] else { return nil }
        let blocks = result["content"]?.arrayValue ?? []
        let text = blocks.compactMap { $0["type"]?.stringValue == "text" ? $0["text"]?.stringValue : nil }
            .joined(separator: "\n")
        return UplinkCommandReply(
            text: text,
            isError: result["isError"]?.boolValue ?? false,
            images: blocks.filter { $0["type"]?.stringValue == "image" }.count
        )
    }

    public var payload: String {
        BridgeWorkspaceQuote.json(inside: text)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? text
    }
}

public final class UplinkCommandSession {
    private let connection: UnixSocketConnection
    private var lines: AsyncStream<String>.Iterator

    public static let replyLimit: Duration = .seconds(600)

    private init(connection: UnixSocketConnection) {
        self.connection = connection
        self.lines = connection.lines.makeAsyncIterator()
    }

    public static func open(_ target: UplinkCommandTarget) async throws -> UplinkCommandSession {
        guard let token = target.token else { throw UplinkCommandTrouble.noToken(path: target.tokenPath ?? "") }
        let connection: UnixSocketConnection
        do {
            connection = try UnixSocketConnection.connect(to: target.socketPath)
        } catch {
            throw UplinkCommandTrouble.notRunning(socket: target.socketPath)
        }
        let session = UplinkCommandSession(connection: connection)
        let hello = BridgeHello(token: token, role: target.role, shim: UplinkCommand.name)
        connection.writeLine(String(decoding: try JSONEncoder().encode(hello), as: UTF8.self))
        guard let line = try await session.next(within: .seconds(30)) else {
            connection.close()
            throw UplinkCommandTrouble.closed
        }
        let welcome = try? JSONDecoder().decode(BridgeWelcome.self, from: Data(line.utf8))
        guard let welcome, welcome.accepted else {
            connection.close()
            throw UplinkCommandTrouble.refused(welcome?.problem ?? "UplinkDev refused the connection.")
        }
        return session
    }

    public func tools() async throws -> [JSONValue] {
        let line = try await send("tools/list", params: .object([:]), id: 1)
        let value = try? JSONDecoder().decode(JSONValue.self, from: Data(line.utf8))
        return value?["result"]?["tools"]?.arrayValue ?? []
    }

    public func call(_ tool: String, arguments: JSONValue, id: Int = 2) async throws -> UplinkCommandReply {
        let line = try await send("tools/call", params: .object(["name": .string(tool), "arguments": arguments]), id: id)
        guard let reply = UplinkCommandReply.from(line) else { throw UplinkCommandTrouble.closed }
        return reply
    }

    public func close() {
        connection.close()
    }

    private func send(_ method: String, params: JSONValue, id: Int) async throws -> String {
        let request = JSONValue.object([
            "jsonrpc": .string("2.0"), "id": .integer(id), "method": .string(method), "params": params,
        ])
        connection.writeLine(String(decoding: try JSONEncoder().encode(request), as: UTF8.self))
        while let line = try await next(within: Self.replyLimit) {
            let value = try? JSONDecoder().decode(JSONValue.self, from: Data(line.utf8))
            if value?["id"]?.intValue == id { return line }
        }
        throw UplinkCommandTrouble.closed
    }

    private func next(within limit: Duration) async throws -> String? {
        let fired = Flag()
        let connection = connection
        let watchdog = Task {
            try await Task.sleep(for: limit)
            fired.raise()
            connection.close()
        }
        defer { watchdog.cancel() }
        let line = await lines.next()
        if line == nil, fired.isRaised {
            throw UplinkCommandTrouble.timedOut(seconds: Int(limit.components.seconds))
        }
        return line
    }

    private final class Flag: Sendable {
        private let raised = Mutex(false)

        func raise() { raised.withLock { $0 = true } }

        var isRaised: Bool { raised.withLock { $0 } }
    }
}
