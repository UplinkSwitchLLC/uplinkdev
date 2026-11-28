import Foundation
import Testing
@testable import Core

@Suite("Native agent conversation and prompt", .scratchDirectory)
struct NativeConversationTests {
    @Test("a tool call with no result gets a synthetic cancelled result so the provider accepts the history")
    func closesOpenCalls() {
        var conversation = NativeConversation()
        conversation.appendUser("go")
        conversation.appendAssistant([.toolCall(id: "a", name: "glob", arguments: "{}"), .toolCall(id: "b", name: "glob", arguments: "{}")])
        conversation.appendResults([("a", NativeToolOutcome(text: "found"))])
        conversation.appendUser("next")
        let sent = conversation.closed
        #expect(sent.count == 4)
        #expect(sent[2] == GatewayMessage(role: .user, parts: [
            .toolResult(id: "a", content: [.text("found")], isError: false),
            .toolResult(id: "b", content: [.text(NativeToolOutcome.cancelledText)], isError: true),
        ]))
        var unanswered = NativeConversation()
        unanswered.appendUser("go")
        unanswered.appendAssistant([.toolCall(id: "c", name: "glob", arguments: "{}")])
        #expect(unanswered.closed.last == GatewayMessage(role: .user, parts: [
            .toolResult(id: "c", content: [.text(NativeToolOutcome.cancelledText)], isError: true),
        ]))
        let body = AnthropicMessagesCodec.encodeRequest(
            conversation.request(model: "m", system: "s", tools: NativeToolKind.builtInDefinitions, reasoning: nil),
            definition: nil
        ).body
        let messages = body["messages"]?.items ?? []
        #expect(messages.map { $0["role"]?.string } == ["user", "assistant", "user"])
        #expect(messages[2]["content"]?.items?.compactMap { $0["tool_use_id"]?.string } == ["a", "b"])
    }

    @Test("the request has three cache breakpoints: system, last tool, last user block")
    func breakpoints() {
        var conversation = NativeConversation()
        conversation.appendUser("one")
        conversation.appendAssistant([.text("reply")])
        conversation.appendUser("two")
        let body = AnthropicMessagesCodec.encodeRequest(
            conversation.request(model: "m", system: "sys", tools: NativeToolKind.builtInDefinitions, reasoning: nil),
            definition: nil
        ).body
        #expect(body.text.components(separatedBy: #""cache_control":{"type":"ephemeral"}"#).count - 1 == 3)
        #expect(body["messages"]?[0]?["content"]?.string == "one")
        #expect(body["messages"]?[2]?["content"]?[0]?["cache_control"]?["type"]?.string == "ephemeral")
        #expect(body["max_tokens"]?.int == AnthropicMessagesCodec.fallbackMaxTokens)
    }

    @Test("a thinking block keeps its signature on the way back, wrapped or not")
    func thinkingRoundTrip() {
        var conversation = NativeConversation()
        conversation.appendUser("q")
        conversation.appendAssistant([
            .thinking(text: "hmm", signature: "udgw:openAIResponses:abc", origin: .anthropicMessages), .text("a"),
        ])
        conversation.appendUser("r")
        let body = AnthropicMessagesCodec.encodeRequest(
            conversation.request(model: "m", system: "s", tools: [], reasoning: nil), definition: nil
        ).body
        #expect(body["messages"]?[1]?["content"]?[0]?["signature"]?.string == "udgw:openAIResponses:abc")
    }

    @Test("rows from another conversation or another agent are not part of this one")
    func rebuildFilters() {
        let transcript = NativeTranscript(conversationKey: "native-1", model: "m", cwd: "/w")
        let other = NativeTranscript(conversationKey: "native-2", model: "m", cwd: "/w")
        let rows = [
            transcript.prompt("mine"),
            other.prompt("theirs"),
            transcript.text("answer", messageKey: "msg_1", usage: .zero),
            .assistantText(AgentTextBlock(text: "claude", raw: Data(#"{"type":"assistant","session_id":"claude-1","message":{"id":"x","content":[{"type":"text","text":"claude"}]}}"#.utf8))),
        ].enumerated().map { index, event in
            Message(sessionID: SessionID("s"), seq: index, kind: event.kind, payload: event.raw)
        }
        let rebuilt = NativeConversation.rebuild(from: rows, conversationKey: "native-1")
        #expect(rebuilt.messages == [
            GatewayMessage(role: .user, parts: [.text("mine")]),
            GatewayMessage(role: .assistant, parts: [.text("answer")]),
        ])
    }

    @Test("a tool call is rebuilt with the model's own name and arguments, byte for byte")
    func rebuildToolCall() {
        let transcript = NativeTranscript(conversationKey: "k", model: "m", cwd: "/w")
        let call = NativeToolCall(callKey: "toolu_1", name: "read_file", arguments: #"{"path":"z.txt","offset":2}"#)
        let rows = [
            transcript.toolUse(call, input: .object(["file_path": .string("/w/z.txt")]), messageKey: "msg_1", usage: .zero),
            transcript.toolResult("toolu_1", outcome: NativeToolOutcome(text: "out")),
        ].enumerated().map { index, event in
            Message(sessionID: SessionID("s"), seq: index, kind: event.kind, payload: event.raw)
        }
        let rebuilt = NativeConversation.rebuild(from: rows, conversationKey: "k")
        #expect(rebuilt.messages == [
            GatewayMessage(role: .assistant, parts: [.toolCall(id: "toolu_1", name: "read_file", arguments: #"{"path":"z.txt","offset":2}"#)]),
            GatewayMessage(role: .user, parts: [.toolResult(id: "toolu_1", content: [.text("out")], isError: false)]),
        ])
    }

    @Test("the system prompt defaults to the short text, saves the owner's own and forgets it when cleared", .tags(.persistence))
    func systemPromptSetting() async throws {
        let store = try makeTestStore("native-prompt")
        #expect(await NativeSystemPrompt.stored(in: store) == NativeSystemPrompt.defaultText)
        #expect(NativeSystemPrompt.defaultText.split(separator: "\n").count <= 10)
        try await NativeSystemPrompt.save("Mine.", in: store)
        #expect(await NativeSystemPrompt.stored(in: store) == "Mine.")
        #expect(try await store.setting(NativeSystemPrompt.settingKey) == "Mine.")
        try await NativeSystemPrompt.save("   ", in: store)
        #expect(try await store.setting(NativeSystemPrompt.settingKey) == nil)
        let line = NativeSystemPrompt.generatedLine(
            workingDirectory: "/w", date: Date(timeIntervalSince1970: 0), timeZone: try #require(TimeZone(identifier: "UTC"))
        )
        #expect(line == "Working directory: /w. Today is 1970-01-01.")
    }

    @Test("the round limit defaults to 200 and is clamped", .tags(.persistence))
    func roundLimitSetting() async throws {
        let store = try makeTestStore("native-rounds")
        #expect(await NativeRoundLimit.stored(in: store) == 200)
        try await NativeRoundLimit.save(0, in: store)
        #expect(await NativeRoundLimit.stored(in: store) == 1)
        try await store.setSetting(NativeRoundLimit.settingKey, "nonsense")
        #expect(await NativeRoundLimit.stored(in: store) == 200)
        try await NativeRoundLimit.save(nil, in: store)
        #expect(try await store.setting(NativeRoundLimit.settingKey) == nil)
    }

    @Test("the loop runs without a store, and a plan-mode write is refused with a sentence the model sees")
    func loopWithoutStore() async throws {
        let directory = TestScratch.unique("native-loop")
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        try "x\n".write(toFile: directory + "/x.txt", atomically: true, encoding: .utf8)
        let upstream = ScriptedUpstream([
            NativeSSE.reply("msg_1", calls: [("t1", "write_file", #"{"path":"y.txt","content":"y"}"#)]),
            NativeSSE.reply("msg_2", text: "Planned."),
        ])
        let log = NativeEventLog()
        let loop = NativeAgentLoop(
            client: NativeModelClient(gateway: NativeFixture.gateway, upstream: upstream),
            toolbox: NativeToolbox(scope: NativeWorktreeScope(workspacePath: directory)),
            transcript: NativeTranscript(conversationKey: "k", model: "test-model", cwd: directory),
            settings: NativeTurnSettings(model: "test-model", system: "s", permissionMode: .plan),
            emit: { log.append($0) },
            approve: { _, _ in .allow }
        )
        var start = NativeConversation()
        start.appendUser("plan it")
        let report = await loop.run(start)
        #expect(report.ending == .finished)
        #expect(report.finalText == "Planned.")
        #expect(FileManager.default.fileExists(atPath: directory + "/y.txt") == false)
        let refused = log.all.compactMap { event -> AgentToolResult? in
            if case .toolResult(let result) = event { return result }
            return nil
        }
        #expect(refused.first?.refusal == .denied)
        #expect(refused.first?.text.contains("plan mode") == true)
        #expect(log.all.contains { if case .streamDelta(.text("Planned.")) = $0 { true } else { false } })
    }
}
