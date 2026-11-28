import Foundation
import Synchronization
import Testing
@testable import Core

enum NativeRound: Sendable {
    case reply(GatewayCanonicalResponse)
    case status(Int, String)
    case hang
}

final class ScriptedUpstream: GatewayUpstream, Sendable {
    private struct State {
        var rounds: [NativeRound]
        var requests: [GatewayUpstreamRequest] = []
    }

    private let state: Mutex<State>

    init(_ rounds: [NativeRound]) {
        state = Mutex(State(rounds: rounds))
    }

    var requests: [GatewayUpstreamRequest] { state.withLock(\.requests) }

    var bodies: [GatewayJSON] { requests.compactMap { GatewayJSON.parse($0.body) } }

    func queue(_ round: NativeRound) {
        state.withLock { $0.rounds.append(round) }
    }

    func send(_ request: GatewayUpstreamRequest) async throws -> GatewayUpstreamResponse {
        let round = state.withLock { state -> NativeRound? in
            state.requests.append(request)
            return state.rounds.isEmpty ? nil : state.rounds.removeFirst()
        }
        switch round {
        case .reply(let response)?:
            let (body, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
            for chunk in NativeSSE.chunks(for: response) { continuation.yield(chunk) }
            continuation.finish()
            return GatewayUpstreamResponse(status: 200, headers: GatewayHTTPHeaders(), body: body)
        case .status(let status, let text)?:
            let (body, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
            continuation.yield(Data(text.utf8))
            continuation.finish()
            return GatewayUpstreamResponse(status: status, headers: GatewayHTTPHeaders(), body: body)
        case .hang?:
            let (body, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
            continuation.yield(NativeSSE.data(["type": .string("message_start"), "message": .fields(["id": .string("msg_hang")])]))
            continuation.yield(NativeSSE.data([
                "type": .string("content_block_start"), "index": .integer(0),
                "content_block": .fields(["type": .string("text"), "text": .string("")]),
            ]))
            continuation.yield(NativeSSE.data([
                "type": .string("content_block_delta"), "index": .integer(0),
                "delta": .fields(["type": .string("text_delta"), "text": .string("Half a thou")]),
            ]))
            return GatewayUpstreamResponse(status: 200, headers: GatewayHTTPHeaders(), body: body)
        case nil:
            Issue.record("the model was asked for more rounds than the script holds")
            throw URLError(.badServerResponse)
        }
    }
}

enum NativeSSE {
    static func chunks(for response: GatewayCanonicalResponse) -> [Data] {
        var encoder = AnthropicMessagesCodec.makeStreamEncoder(request: GatewayCanonicalRequest(model: response.model))
        var out: [Data] = []
        for event in GatewayResponseAssembler.events(for: response) {
            out += encoder.encode(event).map(\.encoded)
        }
        out += encoder.finish().map(\.encoded)
        return out
    }

    static func data(_ pairs: KeyValuePairs<String, GatewayJSON?>) -> Data {
        ServerSentEvent(data: GatewayJSON.fields(pairs).text).encoded
    }

    static func reply(
        _ key: String,
        text: String? = nil,
        thinking: (String, String)? = nil,
        calls: [(String, String, String)] = [],
        usage: GatewayUsage = GatewayUsage(freshInput: 100, cacheRead: 20, cacheWrite: 10, output: 50)
    ) -> NativeRound {
        var parts: [GatewayPart] = []
        if let thinking { parts.append(.thinking(text: thinking.0, signature: thinking.1, origin: .anthropicMessages)) }
        if let text { parts.append(.text(text)) }
        for call in calls { parts.append(.toolCall(id: call.0, name: call.1, arguments: call.2)) }
        return .reply(GatewayCanonicalResponse(
            id: key, model: "test-model", parts: parts, stop: calls.isEmpty ? .endTurn : .toolUse, usage: usage
        ))
    }
}

struct NativeFixture {
    let store: Store
    let session: Session
    let directory: String
    let upstream: ScriptedUpstream

    static let gateway = GatewayLaunch(
        environment: GatewayEnvironment(baseURL: "http://127.0.0.1:9", token: "test-token"), model: "test-model"
    )

    static let price = ModelPrice(input: 3, cacheWriteShort: 3.75, cacheWriteLong: 6, cacheRead: 0.3, output: 15)

    static let day = Date(timeIntervalSince1970: 1_795_000_000)

    init(
        _ label: String,
        rounds: [NativeRound],
        permissionMode: PermissionMode = .bypassPermissions,
        agentSessionID: String? = nil,
        files: [String: String] = [:]
    ) async throws {
        store = try makeTestStore(label)
        directory = TestScratch.unique("native-\(label)")
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        for (name, contents) in files {
            let path = (directory as NSString).appendingPathComponent(name)
            try FileManager.default.createDirectory(
                atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true
            )
            try contents.write(toFile: path, atomically: true, encoding: .utf8)
        }
        let repo = try await store.upsert(Repo(name: "r", path: directory))
        let workspace = try await store.upsert(Workspace(
            repoID: repo.id, name: "w", branch: "b", path: directory, baseBranch: "main"
        ))
        session = try await store.upsert(Session(
            workspaceID: workspace.id,
            agentSessionID: agentSessionID,
            model: "gateway:test-model",
            effort: "",
            agentKind: .native,
            permissionMode: permissionMode
        ))
        upstream = ScriptedUpstream(rounds)
    }

    func runner(gateway: GatewayLaunch? = NativeFixture.gateway, session given: Session? = nil) async throws -> NativeAgentRunner {
        let session = given ?? self.session
        return NativeAgentRunner(
            workspacePath: directory,
            session: session,
            store: store,
            segmentID: try await activeSegmentID(store, session),
            gateway: gateway,
            upstream: upstream,
            price: { $0 == "test-model" ? NativeFixture.price : nil },
            searchBackend: .swift,
            clock: { NativeFixture.day }
        )
    }

    func rows() async throws -> [Message] {
        try await store.messages(sessionID: session.id)
    }

    func json(_ rows: [Message]) -> [JSONValue] {
        rows.compactMap { JSONValue.parse($0.payload) }
    }

    func waitForResults(_ count: Int = 1, sourceLocation: SourceLocation = #_sourceLocation) async {
        let store = store
        let sessionID = session.id
        await waitUntil("\(count) result rows", within: .seconds(20), sourceLocation: sourceLocation) {
            let rows = (try? await store.messages(sessionID: sessionID)) ?? []
            return rows.filter { $0.kind == .result }.count >= count
        }
    }

    func waitForAsk(sourceLocation: SourceLocation = #_sourceLocation) async -> PermissionAsk? {
        let store = store
        let sessionID = session.id
        await waitUntil("a permission question", within: .seconds(20), sourceLocation: sourceLocation) {
            ((try? await store.pendingPermissionAsks(sessionID: sessionID)) ?? []).isEmpty == false
        }
        return try? await store.pendingPermissionAsks(sessionID: sessionID).first?.ask
    }

    func read(_ name: String) -> String? {
        try? String(contentsOfFile: (directory as NSString).appendingPathComponent(name), encoding: .utf8)
    }
}

final class ScriptedMCPProcess: AgentProcessing, Sendable {
    private struct State {
        var answers: [String: String] = [:]
        var written: [String] = []
        var running = true
        var launches: [AgentLaunch] = []
    }

    private let state = Mutex(State())
    private let output: AsyncThrowingStream<String, Error>.Continuation
    let lines: AsyncThrowingStream<String, Error>
    let errorLines: AsyncStream<String> = AsyncStream { $0.finish() }

    init() {
        (lines, output) = AsyncThrowingStream.makeStream()
    }

    var factory: @Sendable (AgentLaunch) -> any AgentProcessing {
        { launch in
            self.state.withLock { $0.launches.append(launch) }
            return self
        }
    }

    var launches: [AgentLaunch] { state.withLock(\.launches) }

    var written: [String] { state.withLock(\.written) }

    func answer(_ method: String, result: String) {
        state.withLock { $0.answers[method] = "\"result\":" + result }
    }

    func fail(_ method: String, message: String) {
        state.withLock { $0.answers[method] = "\"error\":{\"code\":-32000,\"message\":\"\(message)\"}" }
    }

    func die() {
        state.withLock { $0.running = false }
        output.finish()
    }

    var isRunning: Bool { state.withLock(\.running) }
    var exitStatus: Int32 { get async { 0 } }

    func writeLine(_ text: String) {
        let reply = state.withLock { state -> String? in
            state.written.append(text)
            guard let json = JSONValue.parse(text), let method = json["method"]?.stringValue,
                  let number = json["id"]?.intValue, let answer = state.answers[method] else { return nil }
            return "{\"jsonrpc\":\"2.0\",\"id\":\(number),\(answer)}"
        }
        if let reply { output.yield(reply) }
    }

    func closeStdin() {}
    func terminate() { die() }
    func kill() { die() }
}

final class NativeEventLog: Sendable {
    private let events = Mutex<[AgentEvent]>([])

    var all: [AgentEvent] { events.withLock { $0 } }

    func append(_ event: AgentEvent) {
        events.withLock { $0.append(event) }
    }
}
