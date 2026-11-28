import Testing
import Foundation
@testable import Core

final class ScriptedPiProcess: AgentProcessing, @unchecked Sendable {
    let launch: AgentLaunch

    private let lock = NSLock()
    private var written: [String] = []
    private var running = true
    private var replies: [String: JSONValue] = [:]
    private var failures: [String: String] = [:]
    private var held: Set<String> = []
    private var heralds: [String: [String]] = [:]
    private var terminations = 0
    private var stdinClosed = false

    private let stdoutContinuation: AsyncThrowingStream<String, Error>.Continuation
    private let stderrContinuation: AsyncStream<String>.Continuation

    let lines: AsyncThrowingStream<String, Error>
    let errorLines: AsyncStream<String>

    init(launch: AgentLaunch) {
        self.launch = launch
        var out: AsyncThrowingStream<String, Error>.Continuation!
        lines = AsyncThrowingStream(bufferingPolicy: .unbounded) { out = $0 }
        stdoutContinuation = out
        var err: AsyncStream<String>.Continuation!
        errorLines = AsyncStream(bufferingPolicy: .unbounded) { err = $0 }
        stderrContinuation = err
    }

    func reply(to type: String, with data: JSONValue) {
        lock.lock(); replies[type] = data; failures[type] = nil; held.remove(type); lock.unlock()
    }

    func fail(_ type: String, message: String) {
        lock.lock(); failures[type] = message; lock.unlock()
    }

    func hold(_ type: String) {
        lock.lock(); held.insert(type); lock.unlock()
    }

    func herald(_ type: String, with lines: [String]) {
        lock.lock(); heralds[type] = lines; lock.unlock()
    }

    func emit(_ line: String) {
        stdoutContinuation.yield(line)
    }

    func emit(_ json: JSONValue) {
        emit(json.compactJSON)
    }

    func respond(to type: String, key: String, data: JSONValue = .null, success: Bool = true, error: String = "") {
        var members: [String: JSONValue] = [
            "id": .string(key), "type": .string("response"), "command": .string(type), "success": .bool(success),
        ]
        if !data.isNull { members["data"] = data }
        if !error.isEmpty { members["error"] = .string(error) }
        emit(.object(members))
    }

    func endOutput() {
        lock.lock(); running = false; lock.unlock()
        stdoutContinuation.finish()
        stderrContinuation.finish()
    }

    var stdin: [String] {
        lock.lock(); defer { lock.unlock() }
        return written
    }

    var commands: [JSONValue] { stdin.compactMap(JSONValue.parse) }

    var sentTypes: [String] { commands.compactMap { $0["type"]?.stringValue } }

    func command(_ type: String) -> JSONValue? {
        commands.last { $0["type"]?.stringValue == type }
    }

    var isRunning: Bool {
        lock.lock(); defer { lock.unlock() }
        return running
    }

    var exitStatus: Int32 { get async { 0 } }

    var terminationCount: Int {
        lock.lock(); defer { lock.unlock() }
        return terminations
    }

    var stdinWasClosed: Bool {
        lock.lock(); defer { lock.unlock() }
        return stdinClosed
    }

    func writeLine(_ text: String) {
        lock.lock()
        written.append(text)
        let table = replies
        let refusals = failures
        let silent = held
        let before = heralds
        lock.unlock()

        guard let json = JSONValue.parse(text), let type = json["type"]?.stringValue,
              type != "extension_ui_response", !silent.contains(type) else { return }
        for line in before[type] ?? [] { emit(line) }
        guard let key = json["id"]?.stringValue else { return }
        if let refusal = refusals[type] {
            respond(to: type, key: key, success: false, error: refusal)
            return
        }
        respond(to: type, key: key, data: table[type] ?? .null)
    }

    func closeStdin() {
        lock.lock(); stdinClosed = true; lock.unlock()
    }

    func terminate() {
        lock.lock(); terminations += 1; lock.unlock()
        endOutput()
    }

    func kill() {
        endOutput()
    }
}

final class PiBox: @unchecked Sendable {
    private let lock = NSLock()
    private var started: [ScriptedPiProcess] = []
    private var replies: [String: JSONValue] = [:]
    private var held: [String] = []
    private var heralds: [String: [String]] = [:]

    init(sessionKey: String = "pi-sess-1") {
        reply(to: "get_state", with: .object([
            "sessionId": .string(sessionKey),
            "thinkingLevel": .string("high"),
            "isStreaming": .bool(false),
            "model": .object([
                "id": .string("claude-sonnet-4-5"),
                "provider": .string("anthropic"),
                "contextWindow": .integer(200_000),
            ]),
        ]))
        reply(to: "prompt", with: .object(["disposition": .string("started")]))
        reply(to: "steer", with: .object(["disposition": .string("queued")]))
    }

    func reply(to type: String, with data: JSONValue) {
        lock.lock(); replies[type] = data; held.removeAll { $0 == type }; lock.unlock()
    }

    func hold(_ type: String) {
        lock.lock(); held.append(type); let live = started.last; lock.unlock()
        live?.hold(type)
    }

    func herald(_ type: String, with lines: [String]) {
        lock.lock(); heralds[type] = lines; let live = started.last; lock.unlock()
        live?.herald(type, with: lines)
    }

    var factory: @Sendable (AgentLaunch) -> any AgentProcessing {
        { launch in
            let process = ScriptedPiProcess(launch: launch)
            self.lock.lock()
            self.started.append(process)
            let replies = self.replies
            let held = self.held
            let heralds = self.heralds
            self.lock.unlock()
            for (type, data) in replies { process.reply(to: type, with: data) }
            for type in held { process.hold(type) }
            for (type, lines) in heralds { process.herald(type, with: lines) }
            return process
        }
    }

    var process: ScriptedPiProcess {
        lock.lock(); defer { lock.unlock() }
        return started[started.count - 1]
    }

    var processes: [ScriptedPiProcess] {
        lock.lock(); defer { lock.unlock() }
        return started
    }
}

enum PiWire {
    static func line(_ json: JSONValue) -> String { json.compactJSON }

    static func update(_ event: JSONValue, usage: JSONValue = .object([:])) -> String {
        line(.object(["type": .string("message_update"), "usage": usage, "assistantMessageEvent": event]))
    }

    static func textDelta(_ text: String, index: Int = 0) -> String {
        update(.object(["type": .string("text_delta"), "contentIndex": .integer(index), "delta": .string(text)]))
    }

    static func textEnd(_ text: String, index: Int = 0) -> String {
        update(.object(["type": .string("text_end"), "contentIndex": .integer(index), "content": .string(text)]))
    }

    static func thinkingDelta(_ text: String, index: Int = 0) -> String {
        update(.object(["type": .string("thinking_delta"), "contentIndex": .integer(index), "delta": .string(text)]))
    }

    static func thinkingEnd(_ text: String, index: Int = 0) -> String {
        update(.object(["type": .string("thinking_end"), "contentIndex": .integer(index), "content": .string(text)]))
    }

    static func toolCallEnd(key: String, name: String, arguments: JSONValue, index: Int = 1) -> String {
        update(.object([
            "type": .string("toolcall_end"), "contentIndex": .integer(index),
            "toolCall": .object([
                "type": .string("toolCall"), "id": .string(key), "name": .string(name), "arguments": arguments,
            ]),
        ]))
    }

    static func usage(input: Int, output: Int, cacheRead: Int = 0, cacheWrite: Int = 0, cost: Double) -> JSONValue {
        .object([
            "input": .integer(input), "output": .integer(output), "cacheRead": .integer(cacheRead),
            "cacheWrite": .integer(cacheWrite), "totalTokens": .integer(input + output + cacheRead + cacheWrite),
            "cost": .object(["input": .number(0), "output": .number(0), "cacheRead": .number(0),
                             "cacheWrite": .number(0), "total": .number(cost)]),
        ])
    }

    static func assistantEnd(
        text: String = "", toolCalls: [JSONValue] = [], stopReason: String = "stop",
        usage: JSONValue, errorMessage: String? = nil
    ) -> String {
        var content: [JSONValue] = []
        if !text.isEmpty { content.append(.object(["type": .string("text"), "text": .string(text)])) }
        content += toolCalls
        return line(.object(omittingNil: [
            "type": .string("message_end"),
            "message": .object(omittingNil: [
                "role": .string("assistant"), "content": .array(content), "api": .string("anthropic-messages"),
                "provider": .string("anthropic"), "model": .string("claude-sonnet-4-5"), "usage": usage,
                "stopReason": .string(stopReason), "errorMessage": errorMessage.map(JSONValue.string),
                "timestamp": .integer(1_733_234_401_000),
            ]),
        ]))
    }

    static func toolStart(key: String, name: String, args: JSONValue) -> String {
        line(.object([
            "type": .string("tool_execution_start"), "toolCallId": .string(key),
            "toolName": .string(name), "args": args,
        ]))
    }

    static func toolEnd(key: String, name: String, text: String, isError: Bool = false, details: JSONValue = .object([:])) -> String {
        line(.object([
            "type": .string("tool_execution_end"), "toolCallId": .string(key), "toolName": .string(name),
            "result": .object([
                "content": .array([.object(["type": .string("text"), "text": .string(text)])]), "details": details,
            ]),
            "isError": .bool(isError), "durationMs": .integer(12),
        ]))
    }

    static func settled(aborted: Bool = false) -> String {
        line(.object(["type": .string("agent_settled"), "aborted": .bool(aborted)]))
    }

    static func uiRequest(_ key: String, method: String, fields: [String: JSONValue] = [:]) -> String {
        var members = fields
        members["type"] = .string("extension_ui_request")
        members["id"] = .string(key)
        members["method"] = .string(method)
        return line(.object(members))
    }
}
