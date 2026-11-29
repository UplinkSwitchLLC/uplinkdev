import Foundation
import Synchronization
import Testing
@testable import Core

@Suite("Native agent adapting to the model", .scratchDirectory, .timeLimit(.minutes(2)))
struct NativeAdaptationTests {
    private static func response(
        _ key: String, parts: [GatewayPart], stop: GatewayStopReason, usage: GatewayUsage = GatewayUsage(freshInput: 10, output: 5)
    ) -> NativeRound {
        .reply(GatewayCanonicalResponse(id: key, model: "test-model", parts: parts, stop: stop, usage: usage))
    }

    private static func loop(
        _ upstream: ScriptedUpstream, directory: String, settings: NativeTurnSettings, log: NativeEventLog,
        notices: NativeNoticeLog, limits: NativeToolLimits = .standard
    ) -> NativeAgentLoop {
        NativeAgentLoop(
            client: NativeModelClient(gateway: NativeFixture.gateway, upstream: upstream),
            toolbox: NativeToolbox(scope: NativeWorktreeScope(workspacePath: directory), limits: limits),
            transcript: NativeTranscript(conversationKey: "k", model: "test-model", cwd: directory),
            settings: settings,
            emit: { log.append($0) },
            approve: { _, _ in .allow },
            notify: { notices.append($0) }
        )
    }

    private static func directory(_ label: String, files: [String: String] = [:]) throws -> String {
        let directory = TestScratch.unique(label)
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        for (name, contents) in files {
            try contents.write(toFile: directory + "/" + name, atomically: true, encoding: .utf8)
        }
        return directory
    }

    private static func start(_ text: String) -> NativeConversation {
        var conversation = NativeConversation()
        conversation.appendUser(text)
        return conversation
    }

    @Test("tool limits stay as they are for a large or unknown window and shrink for a small one")
    func toolLimits() {
        #expect(NativeToolLimits.fitting(contextWindow: nil) == .standard)
        #expect(NativeToolLimits.fitting(contextWindow: 1_000_000) == .standard)
        let tiny = NativeToolLimits.fitting(contextWindow: 1_000)
        #expect(tiny.readBytes <= 1_000)
        #expect(tiny.readLines >= 1)
        #expect(tiny.grepBytes <= 1_000)
        let small = NativeToolLimits.fitting(contextWindow: 32_000)
        #expect(small == NativeToolLimits(
            readLines: 500, readBytes: 32_000, globPaths: 250, grepLines: 200, grepBytes: 8_000, shellCharacters: 8_000
        ))
        let described = NativeToolKind.builtInDefinitions(limits: small).compactMap(\.description).joined(separator: " ")
        #expect(described.contains("At most 500 lines and 32000 bytes"))
        #expect(described.contains("At most 250 paths"))
        #expect(described.contains("200 lines and 8000 bytes"))
        #expect(described.contains("beyond 8000 characters"))
    }

    @Test("a small window's read limit is the one the tool keeps to")
    func smallRead() throws {
        let directory = try Self.directory("native-small-read", files: [
            "big.txt": (1 ... 2_000).map { "line number \($0) with some words on it" }.joined(separator: "\n"),
        ])
        let limits = NativeToolLimits.fitting(contextWindow: 8_000)
        let outcome = try NativeFileTools.read(
            .object(["path": .string("big.txt")]), in: NativeWorktreeScope(workspacePath: directory), limits: limits
        )
        #expect(outcome.text.utf8.count <= limits.readBytes + 200)
        #expect(outcome.text.contains("Read on with offset"))
    }

    @Test("the output limit is the model's own, with the thinking budget fitted inside it")
    func outputBudget() {
        let known = NativeOutputBudget.initial(thinking: 24_000, ceiling: 64_000)
        #expect(known.maxTokens == 64_000)
        #expect(known.thinkingBudget == 24_000)
        let tight = NativeOutputBudget.initial(thinking: 24_000, ceiling: 8_000)
        #expect(tight.maxTokens == 8_000)
        #expect(tight.thinkingBudget == 4_000)
        let unknown = NativeOutputBudget.initial(thinking: 24_000, ceiling: nil)
        #expect(unknown.maxTokens == 28_096)
        #expect(unknown.thinkingBudget == 24_000)
        let plain = NativeOutputBudget.initial(thinking: 0, ceiling: nil)
        #expect(plain.maxTokens == AnthropicMessagesCodec.fallbackMaxTokens)
        #expect(plain.thinkingBudget == nil)
        #expect(NativeOutputBudget.initial(thinking: 0, ceiling: 1_500).thinkingBudget == nil)
    }

    @Test("raising the limit goes to the model's most, then gives the answer more room by halving the thinking")
    func raisedBudget() {
        let requested = NativeOutputBudget.initial(thinking: 0, ceiling: 4_096, requested: 64)
        #expect(requested.maxTokens == 64)
        #expect(requested.raised()?.maxTokens == 4_096)
        let unknownRaised = NativeOutputBudget.initial(thinking: 24_000, ceiling: nil).raised()
        #expect(unknownRaised?.maxTokens == NativeOutputBudget.initial(thinking: 24_000, ceiling: nil).maxTokens)
        #expect(unknownRaised?.thinkingBudget == 12_000)
        let atMost = NativeOutputBudget.initial(thinking: 10_000, ceiling: 16_000)
        #expect(atMost.raised()?.maxTokens == 16_000)
        #expect(atMost.raised()?.thinkingBudget == 5_000)
        #expect(NativeOutputBudget.initial(thinking: 0, ceiling: 16_000).raised() == nil)
    }

    @Test("a reply is read as complete, empty, cut off in its text or cut off in a tool call")
    func shapes() {
        func shape(_ parts: [GatewayPart], _ stop: GatewayStopReason) -> NativeReplyShape {
            NativeReplyShape(GatewayCanonicalResponse(id: "m", model: "x", parts: parts, stop: stop, usage: GatewayUsage()))
        }
        #expect(shape([.text("done")], .endTurn) == .complete)
        #expect(shape([.toolCall(id: "t", name: "glob", arguments: "{}")], .toolUse) == .complete)
        #expect(shape([], .endTurn) == .empty)
        #expect(shape([.thinking(text: "hmm", signature: nil, origin: .anthropicMessages), .text("  ")], .maxTokens) == .empty)
        #expect(shape([.text("half an ans")], .maxTokens) == .cutText)
        #expect(shape([.text("ok"), .toolCall(id: "t", name: "write_file", arguments: #"{"path":"#)], .maxTokens) == .cutCall)
    }

    @Test("the context gauge warns from 80 per cent and spots a provider saying the prompt is too long")
    func gauge() {
        #expect(NativeContextGauge.warning(used: 79_000, window: 100_000) == nil)
        #expect(NativeContextGauge.warning(used: 90_000, window: nil) == nil)
        let warning = NativeContextGauge.warning(used: 85_000, window: 100_000)
        #expect(warning?.hasPrefix("The conversation fills 85 per cent") == true)
        #expect(warning?.hasSuffix(NativeContextGauge.compactAdvice) == true)
        #expect(NativeContextGauge.isOverflow("prompt is too long: 210000 tokens > 200000 maximum"))
        #expect(NativeContextGauge.isOverflow("This model's maximum context length is 32768 tokens."))
        #expect(!NativeContextGauge.isOverflow("Invalid API key."))
        #expect(NativeContextGauge.failure("Invalid API key.") == "Invalid API key.")
        #expect(NativeContextGauge.failure("prompt is too long") == "prompt is too long " + NativeContextGauge.compactAdvice)
    }

    @Test("calls on different files run together, while one that touches the same file, a command or a delete waits its turn")
    func schedule() throws {
        let directory = try Self.directory("native-schedule")
        let scope = NativeWorktreeScope(workspacePath: directory)
        func call(_ key: String, _ name: String, _ arguments: String) -> NativeToolCall {
            NativeToolCall(callKey: key, name: name, arguments: arguments)
        }
        let distinct = [
            call("1", "read_file", #"{"path":"a.txt"}"#),
            call("2", "edit_file", #"{"path":"b.txt","old_string":"x","new_string":"y"}"#),
            call("3", "write_file", #"{"path":"c.txt","content":"c"}"#),
        ]
        #expect(NativeToolSchedule.batches(distinct, mode: .bypassPermissions, scope: scope) == [[0, 1, 2]])
        #expect(NativeToolSchedule.batches(distinct, mode: .auto, scope: scope) == [[0], [1], [2]])
        let same = [
            call("1", "read_file", #"{"path":"a.txt"}"#),
            call("2", "write_file", #"{"path":"./a.txt","content":"a"}"#),
            call("3", "read_file", #"{"path":"b.txt"}"#),
        ]
        #expect(NativeToolSchedule.batches(same, mode: .acceptEdits, scope: scope) == [[0], [1, 2]])
        let barriers = [
            call("1", "write_file", #"{"path":"a.txt","content":"a"}"#),
            call("2", "shell_exec", #"{"command":"ls"}"#),
            call("3", "read_file", #"{"path":"b.txt"}"#),
            call("4", "delete_file", #"{"path":"b.txt"}"#),
            call("5", "grep", #"{"pattern":"x"}"#),
            call("6", "write_file", #"{"path":"sub/d.txt","content":"d"}"#),
        ]
        #expect(NativeToolSchedule.batches(barriers, mode: .bypassPermissions, scope: scope) == [[0], [1], [2], [3], [4], [5]])
        _ = FileManager.default.createFile(atPath: directory + "/real.txt", contents: Data())
        try FileManager.default.createSymbolicLink(atPath: directory + "/alias.txt", withDestinationPath: directory + "/real.txt")
        let symlinked = [
            call("1", "read_file", #"{"path":"alias.txt"}"#),
            call("2", "write_file", #"{"path":"real.txt","content":"x"}"#),
        ]
        #expect(NativeToolSchedule.batches(symlinked, mode: .bypassPermissions, scope: scope) == [[0], [1]])
        let searched = [
            call("1", "grep", #"{"pattern":"x","path":"Sources"}"#),
            call("2", "write_file", #"{"path":"Sources/file.swift","content":"x"}"#),
        ]
        #expect(NativeToolSchedule.batches(searched, mode: .bypassPermissions, scope: scope) == [[0], [1]])
        let wholeWorktree = [
            call("1", "grep", #"{"pattern":"x"}"#),
            call("2", "write_file", #"{"path":"any.txt","content":"x"}"#),
        ]
        #expect(NativeToolSchedule.batches(wholeWorktree, mode: .bypassPermissions, scope: scope) == [[0], [1]])
        let newTools = [
            call("1", "todo_write", #"{"todos":[]}"#),
            call("2", "write_file", #"{"path":"e.txt","content":"e"}"#),
            call("3", "git_status", #"{}"#),
            call("4", "run_tests", #"{}"#),
        ]
        #expect(NativeToolSchedule.batches(newTools, mode: .bypassPermissions, scope: scope) == [[0, 1], [2], [3]])
        let outside = [call("1", "read_file", #"{"path":"../x"}"#), call("2", "read_file", #"{"path":"a.txt"}"#)]
        #expect(NativeToolSchedule.batches(outside, mode: .bypassPermissions, scope: scope) == [[0], [1]])
    }

    @Test("writes to two files in one round both land and their results go back in the model's order")
    func concurrentWrites() async throws {
        let directory = try Self.directory("native-concurrent")
        let upstream = ScriptedUpstream([
            NativeSSE.reply("msg_1", calls: [
                ("t1", "write_file", #"{"path":"one.txt","content":"1"}"#),
                ("t2", "write_file", #"{"path":"two.txt","content":"2"}"#),
                ("t3", "read_file", #"{"path":"three.txt"}"#),
            ]),
            NativeSSE.reply("msg_2", text: "Done."),
        ])
        let log = NativeEventLog()
        let loop = Self.loop(
            upstream, directory: directory, settings: NativeTurnSettings(model: "test-model", system: "s"), log: log,
            notices: NativeNoticeLog()
        )
        let report = await loop.run(Self.start("write them"))
        #expect(report.ending == .finished)
        #expect(try String(contentsOfFile: directory + "/one.txt", encoding: .utf8) == "1")
        #expect(try String(contentsOfFile: directory + "/two.txt", encoding: .utf8) == "2")
        let order = log.all.compactMap { event -> String? in
            if case .toolResult(let result) = event { return result.toolUseID }
            return nil
        }
        #expect(order == ["t1", "t2", "t3"])
        let sent = upstream.bodies.last?["messages"]?.items?.last?["content"]?.items?.compactMap { $0["tool_use_id"]?.string }
        #expect(sent == ["t1", "t2", "t3"])
    }

    @Test("an empty reply is asked again once with a larger output limit, and the chat is told")
    func emptyRetried() async throws {
        let directory = try Self.directory("native-empty")
        let upstream = ScriptedUpstream([
            Self.response("msg_1", parts: [], stop: .maxTokens, usage: GatewayUsage(freshInput: 10, output: 64, reasoning: 64)),
            NativeSSE.reply("msg_2", text: "pong"),
        ])
        let notices = NativeNoticeLog()
        let loop = Self.loop(
            upstream, directory: directory,
            settings: NativeTurnSettings(model: "test-model", system: "s", maxOutputTokens: 64, outputCeiling: 4_096),
            log: NativeEventLog(), notices: notices
        )
        let report = await loop.run(Self.start("ping"))
        #expect(report.ending == .finished)
        #expect(report.finalText == "pong")
        #expect(report.rounds == 1)
        #expect(report.requests == 2)
        #expect(upstream.bodies.map { $0["max_tokens"]?.int } == [64, 4_096])
        #expect(notices.all.map(\.subject) == [.retry])
        #expect(notices.all.first?.message.contains("Asking again with an output limit of 4,096 tokens") == true)
        #expect(report.conversation.messages.count == 2)
    }

    @Test("an empty reply again after the retry ends the turn saying so")
    func emptyTwice() async throws {
        let directory = try Self.directory("native-empty-twice")
        let upstream = ScriptedUpstream([
            Self.response("msg_1", parts: [], stop: .maxTokens),
            Self.response("msg_2", parts: [], stop: .maxTokens),
        ])
        let loop = Self.loop(
            upstream, directory: directory,
            settings: NativeTurnSettings(model: "test-model", system: "s", maxOutputTokens: 64, outputCeiling: 128),
            log: NativeEventLog(), notices: NativeNoticeLog()
        )
        let report = await loop.run(Self.start("ping"))
        guard case .failed(let sentence) = report.ending else {
            Issue.record("the turn did not fail: \(report.ending)")
            return
        }
        #expect(sentence.hasPrefix("The model sent an empty reply again, with an output limit of 128 tokens"))
        #expect(upstream.requests.count == 2)
    }

    @Test("a tool call cut off by the output limit is not run, and the round is asked again")
    func cutCall() async throws {
        let directory = try Self.directory("native-cut-call")
        let upstream = ScriptedUpstream([
            Self.response("msg_1", parts: [.toolCall(id: "t1", name: "write_file", arguments: #"{"path":"cut.txt","content":"par"#)], stop: .maxTokens),
            NativeSSE.reply("msg_2", calls: [("t2", "write_file", #"{"path":"cut.txt","content":"whole"}"#)]),
            NativeSSE.reply("msg_3", text: "Written."),
        ])
        let notices = NativeNoticeLog()
        let log = NativeEventLog()
        let loop = Self.loop(
            upstream, directory: directory,
            settings: NativeTurnSettings(model: "test-model", system: "s", maxOutputTokens: 8_000, outputCeiling: 32_000),
            log: log, notices: notices
        )
        let report = await loop.run(Self.start("write it"))
        #expect(report.ending == .finished)
        #expect(try String(contentsOfFile: directory + "/cut.txt", encoding: .utf8) == "whole")
        let uses = log.all.compactMap { event -> String? in
            if case .toolUse(let use) = event { return use.id }
            return nil
        }
        #expect(uses == ["t2"])
        #expect(notices.all.first?.message.hasPrefix("A tool call was cut off by an output limit of 8,000 tokens") == true)
        #expect(upstream.bodies.map { $0["max_tokens"]?.int } == [8_000, 32_000, 32_000])
    }

    @Test("past 80 per cent of the window the chat is told once how full it is")
    func contextWarning() async throws {
        let directory = try Self.directory("native-context")
        let heavy = GatewayUsage(freshInput: 9_000, output: 100)
        let upstream = ScriptedUpstream([
            NativeSSE.reply("msg_1", calls: [("t1", "glob", #"{"pattern":"*"}"#)], usage: heavy),
            NativeSSE.reply("msg_2", text: "Done.", usage: heavy),
        ])
        let notices = NativeNoticeLog()
        let loop = Self.loop(
            upstream, directory: directory,
            settings: NativeTurnSettings(model: "test-model", system: "s", contextWindow: 10_000), log: NativeEventLog(),
            notices: notices
        )
        let report = await loop.run(Self.start("look"))
        #expect(report.ending == .finished)
        #expect(notices.all.map(\.subject) == [.context])
        #expect(notices.all.first?.message.contains("91 per cent") == true)
        #expect(upstream.requests.count == 2)
    }

    @Test("the model family is read from its name and picks the prompt variant, unless the owner wrote their own")
    func variants() async throws {
        #expect(NativeSystemPrompt.family(forModel: "claude-haiku-4-5-20251001") == .claude)
        #expect(NativeSystemPrompt.family(forModel: "gpt-6-luna") == .gpt)
        #expect(NativeSystemPrompt.family(forModel: "openai/o3-mini") == .gpt)
        #expect(NativeSystemPrompt.family(forModel: "deepseek-v4.1-flash") == .deepseek)
        #expect(NativeSystemPrompt.family(forModel: "glm-5.3-flash") == .glm)
        #expect(NativeSystemPrompt.family(forModel: "kimi-k3") == .kimi)
        #expect(NativeSystemPrompt.family(forModel: "qwen3.8-max") == .qwen)
        #expect(NativeSystemPrompt.family(forModel: "mistralai/devstral-medium") == .mistral)
        #expect(NativeSystemPrompt.family(forModel: "google/gemini-3-flash") == .gemini)
        #expect(NativeSystemPrompt.family(forModel: "my-finetune") == .other)

        #expect(NativeSystemPrompt.defaultVariant(for: .claude) == NativeSystemPrompt.defaultText)
        #expect(NativeSystemPrompt.defaultVariant(for: .qwen).hasSuffix(NativeSystemPrompt.toolFieldLine))
        #expect(NativeSystemPrompt.resolved(model: "qwen3.8-max", owner: nil, variants: [:]) == NativeSystemPrompt.defaultVariant(for: .qwen))
        #expect(NativeSystemPrompt.resolved(model: "kimi-k3", owner: nil, variants: ["kimi": "Be brief."]) == "Be brief.")
        #expect(NativeSystemPrompt.resolved(model: "kimi-k3", owner: "Mine.", variants: ["kimi": "Be brief."]) == "Mine.")

        let store = try makeTestStore("native-variants")
        try await NativeSystemPrompt.saveVariant("Be brief.", for: .kimi, in: store)
        #expect(await NativeSystemPrompt.variant(for: .kimi, in: store) == "Be brief.")
        #expect(await NativeSystemPrompt.active(forModel: "kimi-k3", in: store) == "Be brief.")
        #expect(try await store.setting(NativeSystemPrompt.variantsKey) == #"{"kimi":"Be brief."}"#)
        try await NativeSystemPrompt.saveVariant("  \(NativeSystemPrompt.defaultVariant(for: .kimi))  ", for: .kimi, in: store)
        #expect(try await store.setting(NativeSystemPrompt.variantsKey) == nil)
        try await NativeSystemPrompt.save("Mine.", in: store)
        #expect(await NativeSystemPrompt.active(forModel: "kimi-k3", in: store) == "Mine.")
    }

    @Test("a cut text reply still produces the context notice")
    func contextWarningOnCutText() async throws {
        let directory = try Self.directory("native-context-cut")
        let usage = GatewayUsage(freshInput: 9_000, output: 100)
        let upstream = ScriptedUpstream([Self.response("msg_1", parts: [.text("half")], stop: .maxTokens, usage: usage)])
        let notices = NativeNoticeLog()
        let loop = Self.loop(
            upstream, directory: directory,
            settings: NativeTurnSettings(model: "test-model", system: "s", contextWindow: 10_000), log: NativeEventLog(), notices: notices
        )
        _ = await loop.run(Self.start("look"))
        #expect(notices.all.map(\.subject) == [.context])
    }

    @Test("a notice is a row of its own that the conversation never sends to the model")
    func noticeRow() {
        let notice = NativeNotice(.servers, "Not available for this message: notes (still starting).")
        #expect(NativeNotice.decode(notice.payload) == notice)
        #expect(PiNotice.decode(notice.payload) == nil)
        let row = Message(sessionID: SessionID("s"), seq: 1, kind: .notice, payload: notice.payload)
        #expect(NativeConversation.rebuild(from: [row], conversationKey: "k").isEmpty)
    }
}

final class NativeNoticeLog: Sendable {
    private let notices = Mutex<[NativeNotice]>([])

    var all: [NativeNotice] { notices.withLock { $0 } }

    func append(_ notice: NativeNotice) {
        notices.withLock { $0.append(notice) }
    }
}
