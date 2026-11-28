import Testing
import Foundation
@testable import Core

@Suite
struct PiTranslationTests {
    private func translate(_ lines: [String], into translation: inout PiTranslation) -> [AgentEvent] {
        lines.flatMap { line -> [AgentEvent] in
            guard case .event(let event)? = PiFrame.decode(line: line) else { return [] }
            return translation.translate(event)
        }
    }

    private func rows(_ events: [AgentEvent]) -> [AgentEvent] {
        events.filter(\.isTranscriptRow)
    }

    private func fresh() -> PiTranslation {
        var translation = PiTranslation(context: PiTranslation.Context(
            model: "anthropic/claude-sonnet-4-5", cwd: "/tmp/w", permissionMode: "default", contextWindow: 200_000
        ))
        _ = translation.sessionReady(sessionID: "pi-sess-1")
        translation.beginTurn()
        return translation
    }

    @Test("Pi's built in tools take Claude's names and inputs")
    func toolMapping() {
        let read = PiTranslation.tool(name: "read", arguments: .object(["path": .string("src/a.swift"), "offset": .integer(3)]), cwd: "/tmp/w")
        #expect(read.name == "Read")
        #expect(read.input["file_path"]?.stringValue == "/tmp/w/src/a.swift")
        #expect(read.input["offset"]?.intValue == 3)

        let bash = PiTranslation.tool(name: "bash", arguments: .object(["command": .string("ls")]), cwd: "/tmp/w")
        #expect(bash.name == "Bash")
        #expect(bash.input["command"]?.stringValue == "ls")

        let write = PiTranslation.tool(name: "write", arguments: .object(["path": .string("/abs/b.txt"), "content": .string("hi")]), cwd: "/tmp/w")
        #expect(write.name == "Write")
        #expect(write.input["file_path"]?.stringValue == "/abs/b.txt")
        #expect(write.input["content"]?.stringValue == "hi")

        #expect(PiTranslation.tool(name: "grep", arguments: .object(["pattern": .string("x")]), cwd: "/tmp/w").name == "Grep")
        #expect(PiTranslation.tool(name: "find", arguments: .object(["pattern": .string("*.md")]), cwd: "/tmp/w").name == "Glob")
        #expect(PiTranslation.tool(name: "ls", arguments: .object([:]), cwd: "/tmp/w").input["path"]?.stringValue == "/tmp/w")

        let mcp = PiTranslation.tool(name: "mcp__gitlab__list", arguments: .object(["q": .string("a")]), cwd: "/tmp/w")
        #expect(mcp.name == "mcp__gitlab__list")
        #expect(mcp.input["q"]?.stringValue == "a")
    }

    @Test("an edit with one replacement is an Edit, and with several a MultiEdit")
    func editShapes() {
        let one = PiTranslation.tool(name: "edit", arguments: .object([
            "path": .string("a.txt"),
            "edits": .array([.object(["oldText": .string("old"), "newText": .string("new")])]),
        ]), cwd: "/tmp/w")
        #expect(one.name == "Edit")
        #expect(one.input["file_path"]?.stringValue == "/tmp/w/a.txt")
        #expect(one.input["old_string"]?.stringValue == "old")
        #expect(one.input["new_string"]?.stringValue == "new")

        let two = PiTranslation.tool(name: "edit", arguments: .object([
            "path": .string("a.txt"),
            "edits": .array([
                .object(["oldText": .string("a"), "newText": .string("b")]),
                .object(["oldText": .string("c"), "newText": .string("d")]),
            ]),
        ]), cwd: "/tmp/w")
        #expect(two.name == "MultiEdit")
        #expect(two.input["edits"]?[1]?["old_string"]?.stringValue == "c")
        #expect(two.input["edits"]?[1]?["new_string"]?.stringValue == "d")
    }

    @Test("a whole turn becomes Claude shaped rows in order, ending in a priced result")
    func wholeTurn() throws {
        var translation = fresh()
        let editArgs = JSONValue.object([
            "path": .string("a.txt"),
            "edits": .array([.object(["oldText": .string("hello"), "newText": .string("goodbye")])]),
        ])
        let events = translate([
            #"{"type":"agent_start"}"#,
            #"{"type":"turn_start"}"#,
            #"{"type":"message_start","message":{"role":"assistant","content":[],"stopReason":"pending"}}"#,
            PiWire.thinkingDelta("Look at "),
            PiWire.thinkingDelta("the file."),
            PiWire.thinkingEnd("Look at the file."),
            PiWire.textDelta("Reading it."),
            PiWire.textEnd("Reading it.", index: 1),
            PiWire.toolCallEnd(key: "call_read", name: "read", arguments: .object(["path": .string("a.txt")]), index: 2),
            PiWire.assistantEnd(text: "Reading it.", stopReason: "toolUse", usage: PiWire.usage(input: 100, output: 20, cost: 0.01)),
            PiWire.toolStart(key: "call_read", name: "read", args: .object(["path": .string("a.txt")])),
            PiWire.toolEnd(key: "call_read", name: "read", text: "hello"),
            #"{"type":"message_start","message":{"role":"assistant","content":[],"stopReason":"pending"}}"#,
            PiWire.toolCallEnd(key: "call_edit", name: "edit", arguments: editArgs, index: 0),
            PiWire.toolCallEnd(key: "call_bash", name: "bash", arguments: .object(["command": .string("git diff")]), index: 1),
            PiWire.assistantEnd(stopReason: "toolUse", usage: PiWire.usage(input: 150, output: 30, cacheRead: 50, cost: 0.02)),
            PiWire.toolStart(key: "call_edit", name: "edit", args: editArgs),
            PiWire.toolEnd(key: "call_edit", name: "edit", text: "Successfully replaced text in a.txt.",
                           details: .object(["diff": .string("-hello\n+goodbye")])),
            PiWire.toolStart(key: "call_bash", name: "bash", args: .object(["command": .string("git diff")])),
            PiWire.toolEnd(key: "call_bash", name: "bash", text: "diff --git a/a.txt"),
            #"{"type":"message_start","message":{"role":"assistant","content":[],"stopReason":"pending"}}"#,
            PiWire.textDelta("Done."),
            PiWire.assistantEnd(text: "Done.", usage: PiWire.usage(input: 200, output: 5, cost: 0.03)),
            #"{"type":"turn_end","message":{"role":"assistant","content":[]},"toolResults":[]}"#,
            #"{"type":"agent_end","messages":[],"willRetry":false}"#,
            PiWire.settled(),
        ], into: &translation)

        let shaped = rows(events)
        let kinds = shaped.map(\.kind)
        #expect(kinds == [
            .thinking, .assistantText, .toolUse, .toolResult, .toolUse, .toolUse, .toolResult, .toolResult,
            .assistantText, .result,
        ])

        guard case .toolUse(let edit) = shaped[4] else { Issue.record("no edit"); return }
        #expect(edit.name == "Edit")
        #expect(edit.input["file_path"]?.stringValue == "/tmp/w/a.txt")
        #expect(edit.input["old_string"]?.stringValue == "hello")
        let editLine = try #require(JSONValue.parse(edit.raw))
        #expect(editLine["type"]?.stringValue == "assistant")
        #expect(editLine["message"]?["content"]?[0]?["name"]?.stringValue == "Edit")

        guard case .toolUse(let bash) = shaped[5] else { Issue.record("no bash"); return }
        #expect(bash.name == "Bash")
        guard case .toolResult(let bashResult) = shaped[7] else { Issue.record("no bash result"); return }
        #expect(bashResult.toolUseID == "call_bash")
        #expect(bashResult.text == "diff --git a/a.txt")

        guard case .assistantText(let done) = shaped[8] else { Issue.record("no reply"); return }
        #expect(done.text == "Done.")

        guard case .result(let result) = shaped[9] else { Issue.record("no result"); return }
        #expect(result.succeeded)
        #expect(result.usage.inputTokens == 450)
        #expect(result.usage.outputTokens == 55)
        #expect(result.usage.cacheReadTokens == 50)
        #expect(abs(result.usage.costUSD - 0.06) < 0.000_001)
        #expect(result.usage.contextTokens == 200_000)
        let line = try #require(JSONValue.parse(result.raw))
        #expect(line["type"]?.stringValue == "result")
        #expect(line["session_id"]?.stringValue == "pi-sess-1")
        #expect(abs((line["total_cost_usd"]?.doubleValue ?? 0) - 0.06) < 0.000_001)

        guard case .result(let decoded)? = AgentEvent.decode(line: String(decoding: result.raw, as: UTF8.self)) else { Issue.record("Claude's decoder disagrees"); return }
        #expect(decoded.usage.inputTokens == 450)
        #expect(abs(decoded.usage.costUSD - 0.06) < 0.000_001)
        #expect(decoded.usage.contextTokens == 200_000)
    }

    @Test("streamed text is shown as deltas before its row")
    func deltas() {
        var translation = fresh()
        let events = translate([PiWire.textDelta("Hel"), PiWire.textDelta("lo")], into: &translation)
        #expect(events.count == 2)
        guard case .streamDelta(.text(let chunk)) = events[1] else { Issue.record("no delta"); return }
        #expect(chunk == "lo")
    }

    @Test("text that never streamed is taken from the final message")
    func unstreamedText() {
        var translation = fresh()
        let events = rows(translate([
            #"{"type":"message_start","message":{"role":"assistant","content":[],"stopReason":"pending"}}"#,
            PiWire.assistantEnd(text: "All at once.", usage: PiWire.usage(input: 1, output: 1, cost: 0)),
        ], into: &translation))
        guard case .assistantText(let text) = events.first else { Issue.record("no text"); return }
        #expect(text.text == "All at once.")
    }

    @Test("a provider error ends the turn as a failed result with Pi's words")
    func providerError() {
        var translation = fresh()
        let events = rows(translate([
            PiWire.assistantEnd(stopReason: "error", usage: PiWire.usage(input: 1, output: 0, cost: 0), errorMessage: "529 overloaded"),
            PiWire.settled(),
        ], into: &translation))
        guard case .result(let result) = events.last else { Issue.record("no result"); return }
        #expect(result.isError)
        #expect(result.summary == "529 overloaded")
    }

    @Test("an aborted run settles as a cancelled result that is not an error")
    func aborted() {
        var translation = fresh()
        let events = rows(translate([PiWire.textDelta("partial"), PiWire.settled(aborted: true)], into: &translation))
        #expect(events.map(\.kind) == [.assistantText, .result])
        guard case .result(let result) = events.last else { Issue.record("no result"); return }
        #expect(!result.isError)
        #expect(result.subtype == "error_during_execution")
        #expect(result.stopReason == "cancelled")
    }

    @Test("automatic compaction is a status and a Compact row, and a manual one is left to the runner")
    func compaction() {
        var translation = fresh()
        let automatic = translate([
            #"{"type":"compaction_start","reason":"threshold"}"#,
            #"{"type":"compaction_end","reason":"threshold","result":{"summary":"s","firstKeptEntryId":"a","tokensBefore":150000,"estimatedTokensAfter":32000,"details":{}},"aborted":false,"willRetry":false}"#,
        ], into: &translation)
        guard case .status(let status) = automatic.first else { Issue.record("no status"); return }
        #expect(status == "compacting")
        let shaped = rows(automatic)
        guard case .toolUse(let use) = shaped.first, case .toolResult(let done) = shaped.last else {
            Issue.record("no compaction rows"); return
        }
        #expect(use.name == "Compact")
        #expect(done.toolUseID == use.id)
        #expect(done.text == "Compacted the conversation from 150000 tokens to about 32000.")

        let manual = translate([
            #"{"type":"compaction_start","reason":"manual"}"#,
            #"{"type":"compaction_end","reason":"manual","aborted":true,"willRetry":false}"#,
        ], into: &translation)
        #expect(manual.isEmpty)
    }

    @Test("a retry becomes a retry signal")
    func retry() {
        var translation = fresh()
        let events = translate([#"{"type":"auto_retry_start","attempt":1,"maxAttempts":3,"delayMs":2000,"errorMessage":"529 overloaded"}"#], into: &translation)
        guard case .retrying(let retry) = events.first else { Issue.record("no retry"); return }
        #expect(retry.attempt == 1)
        #expect(retry.maxAttempts == 3)
        #expect(retry.delay == 2)
    }

    @Test("the session start is a Claude init line naming Pi")
    func initLine() throws {
        var translation = PiTranslation(context: PiTranslation.Context(model: "anthropic/x", cwd: "/tmp/w"))
        guard case .initialized(let info) = translation.sessionReady(sessionID: "s1").first else {
            Issue.record("no init"); return
        }
        #expect(info.agentKind == .pi)
        let line = try #require(JSONValue.parse(info.raw))
        #expect(line["subtype"]?.stringValue == "init")
        #expect(line["agent_kind"]?.stringValue == "pi")
    }

    @Test("the compact command is recognised with and without instructions")
    func compactCommand() {
        #expect(PiCompactCommand.instructions(in: "/compact") == "")
        #expect(PiCompactCommand.instructions(in: "  /compact keep the API notes ") == "keep the API notes")
        #expect(PiCompactCommand.instructions(in: "/compactly") == nil)
        #expect(PiCompactCommand.instructions(in: "please /compact") == nil)
    }
}
