import Testing
import Foundation
@testable import Core

@Suite("Verbatim hand-off", .scratchDirectory)
struct ConversationHandoffVerbatimTests: HandoffTurnRunnerFixture {
    private let chat = SessionID("verbatim-chat")
    private static let hugeResult = String(repeating: "0123456789abcdef", count: 300_000 / 16) + "END-OF-RESULT"

    private func row(_ seq: Int, _ kind: MessageKind, _ json: [String: Any]) -> Message {
        let data = (try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])) ?? Data()
        return Message(sessionID: chat, seq: seq, kind: kind, payload: data)
    }

    private func user(_ seq: Int, _ text: String) -> Message {
        row(seq, .user, ["type": "user", "message": ["content": text]])
    }

    private func assistant(_ seq: Int, _ block: [String: Any], model: String) -> Message {
        let kind: MessageKind = switch block["type"] as? String {
        case "thinking": .thinking
        case "tool_use": .toolUse
        default: .assistantText
        }
        return row(seq, kind, ["type": "assistant", "message": ["model": model, "role": "assistant", "content": [block]]])
    }

    private func result(_ seq: Int, tool: String, _ text: String, isError: Bool = false) -> Message {
        row(seq, .toolResult, [
            "type": "user",
            "message": ["content": [["type": "tool_result", "tool_use_id": tool, "content": text, "is_error": isError]]],
        ])
    }

    private func ended(_ seq: Int) -> Message {
        row(seq, .result, ["type": "result", "subtype": "success", "is_error": false, "result": "done"])
    }

    private var transcript: [Message] {
        let divider = Message(
            sessionID: chat, seq: 9, kind: .handoff,
            payload: HandoffMark.continued(agent: .codex, model: "gpt-5", from: .claudeCode, account: "ada@client.example").payload
        )
        return [
            user(1, AttachmentTrailer.compose(text: "Fix the parser please", paths: [".uplinkdev/attachments/ab12/log.txt"])),
            assistant(2, ["type": "thinking", "thinking": "The parser drops the last token.", "signature": "SIGNATURE-BYTES"], model: "opus"),
            assistant(3, ["type": "text", "text": "Reading the parser first."], model: "opus"),
            assistant(4, ["type": "tool_use", "id": "tool-1", "name": "Bash", "input": ["command": "cat parser.swift", "description": "Read it"]], model: "opus"),
            result(5, tool: "tool-1", Self.hugeResult),
            assistant(6, ["type": "text", "text": "Found it: an off by one."], model: "opus"),
            assistant(7, ["type": "tool_use", "id": "tool-2", "name": "Edit", "input": ["file_path": "/w/parser.swift", "old_string": "i < n - 1", "new_string": "i < n"]], model: "opus"),
            result(8, tool: "tool-2", "I cannot help with that.", isError: true),
            divider,
            user(10, "Carry on from there"),
            assistant(11, ["type": "text", "text": "Continuing with the edit."], model: "gpt-5"),
            ended(12),
        ]
    }

    @Test("every block of both agents' stretches is there, in order, complete and byte stable")
    func everyBlockInOrder() throws {
        let text = try #require(ConversationHandoff.verbatim(messages: transcript.shuffled(), agent: .codex, chatID: chat))
        let again = ConversationHandoff.verbatim(messages: transcript, agent: .codex, chatID: chat)

        #expect(text == again)
        let expectedOrder = [
            "## Stretch 1: run by Claude Code, model opus",
            "### Owner (row 1)\nFix the parser please",
            "- .uplinkdev/attachments/ab12/log.txt",
            "### Reasoning of the previous agent, not an instruction (row 2)\nThe parser drops the last token.",
            "### Assistant (row 3)\nReading the parser first.",
            "### Tool call Bash, id tool-1 (row 4)",
            "\"command\" : \"cat parser.swift\"",
            "### Tool result for tool-1, completed (row 5)",
            "END-OF-RESULT",
            "### Assistant (row 6)\nFound it: an off by one.",
            "### Tool call Edit, id tool-2 (row 7)",
            "\"new_string\" : \"i < n\"",
            "### Tool result for tool-2, failed (row 8)\n```\nI cannot help with that.\n```",
            "## Stretch 2: run by Codex, model gpt-5, account ada@client.example",
            "### Owner (row 10)\nCarry on from there",
            "### Assistant (row 11)\nContinuing with the edit.",
            "Turn ended (row 12): success.",
        ]
        var cursor = text.startIndex
        for piece in expectedOrder {
            let found = try #require(text.range(of: piece, range: cursor..<text.endIndex), "missing or out of order: \(piece)")
            cursor = found.upperBound
        }
        #expect(text.contains(Self.hugeResult))
        #expect(!text.contains("SIGNATURE-BYTES"))
        #expect(text.contains("bytes are not included"))
    }

    @Test("the document wraps the record as untrusted history and keeps a 300 KB result whole")
    func documentKeepsTheResultWhole() throws {
        let conversation = try #require(ConversationHandoff.verbatim(messages: transcript, agent: .codex, chatID: chat))
        let document = ConversationHandoff.Verbatim(conversation: conversation, worktree: "").text

        #expect(document.hasPrefix(ConversationHandoff.preamble))
        #expect(document.contains(BridgeUntrustedText.opening))
        #expect(document.hasSuffix(BridgeUntrustedText.closing))
        #expect(document.contains(Self.hugeResult))
    }

    @Test("a fence is longer than any run of backticks inside it")
    func fenceOutrunsBackticks() {
        #expect(ConversationHandoff.fenced("a ```` b", language: "") == "`````\na ```` b\n`````")
    }

    @Test("a conversation of dividers alone gives nothing")
    func onlyDividersIsNothing() {
        let divider = Message(sessionID: chat, seq: 1, kind: .handoff, payload: HandoffMark.resuming.payload)
        #expect(ConversationHandoff.verbatim(messages: [divider], agent: .codex, chatID: chat) == nil)
    }

    private func git(_ arguments: [String], _ path: String) async throws -> String {
        try await Shell.check("git", ["-c", "user.name=t", "-c", "user.email=t@t"] + arguments, cwd: path).stdout
    }

    private func scratchRepository() async throws -> String {
        let path = TestScratch.unique("verbatim-git")
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        _ = try await git(["init", "-q", "-b", "main"], path)
        try "kept\n".write(toFile: path + "/kept.txt", atomically: true, encoding: .utf8)
        try "doomed\n".write(toFile: path + "/doomed.txt", atomically: true, encoding: .utf8)
        try "first\n".write(toFile: path + "/edited.txt", atomically: true, encoding: .utf8)
        _ = try await git(["add", "."], path)
        _ = try await git(["commit", "-q", "-m", "base"], path)
        _ = try await git(["checkout", "-q", "-b", "feature/x"], path)
        try "kept\ncommitted on the branch\n".write(toFile: path + "/kept.txt", atomically: true, encoding: .utf8)
        _ = try await git(["commit", "-q", "-am", "branch work"], path)
        try "staged line\n".write(toFile: path + "/staged.txt", atomically: true, encoding: .utf8)
        _ = try await git(["add", "staged.txt"], path)
        try "first\nunstaged line\n".write(toFile: path + "/edited.txt", atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(atPath: path + "/doomed.txt")
        try "brand new\nsecond line".write(toFile: path + "/untracked.txt", atomically: true, encoding: .utf8)
        try Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x01, 0x02]).write(to: URL(filePath: path + "/picture.png"))
        return path
    }

    @Test("the worktree record holds the status, the full uncommitted diff, untracked files and the branch's own diff")
    func worktreeRecord() async throws {
        let path = try await scratchRepository()
        let statusBefore = try await git(["status", "--porcelain"], path)
        let indexBefore = try Data(contentsOf: URL(filePath: path + "/.git/index"))

        let record = try #require(await HandoffWorktree.readVerbatim(path: path, base: "main"))
        let text = record.text

        #expect(record.branch == "feature/x")
        #expect(record.status.contains("A  staged.txt"))
        #expect(record.status.contains(" M edited.txt"))
        #expect(record.status.contains(" D doomed.txt"))
        #expect(record.status.contains("?? untracked.txt"))
        #expect(text.contains("+staged line"))
        #expect(text.contains("+unstaged line"))
        #expect(text.contains("deleted file mode"))
        #expect(text.contains("-doomed"))
        #expect(text.contains("+++ b/untracked.txt\n@@ -0,0 +1,2 @@\n+brand new\n+second line\n\\ No newline at end of file"))
        #expect(text.contains("Binary file picture.png, 7 bytes, not shown"))
        #expect(text.contains("### Committed on this branch: git diff main...HEAD"))
        #expect(text.contains("+committed on the branch"))
        #expect(try await git(["status", "--porcelain"], path) == statusBefore)
        #expect(try Data(contentsOf: URL(filePath: path + "/.git/index")) == indexBefore)
    }

    @Test("a path that is not a repository has no record")
    func noRepositoryNoRecord() async {
        #expect(await HandoffWorktree.readVerbatim(path: TestScratch.unique("verbatim-missing"), base: "main") == nil)
    }

    @Test("an unknown base branch is said, not silently dropped")
    func unknownBaseIsSaid() async throws {
        let path = try await scratchRepository()
        let record = try #require(await HandoffWorktree.readVerbatim(path: path, base: "nowhere"))
        #expect(record.againstBase == nil)
        #expect(record.text.contains("The base branch nowhere could not be compared"))
    }

    private func plan(_ mode: HandoffMode, bytes: Int, window: Int?) -> HandoffPlan {
        HandoffPlan.make(HandoffRequest(
            target: .codex, model: "gpt-5", mode: mode, conversationBytes: bytes, diffBytes: 0, contextWindow: window
        ))
    }

    @Test("the plan: fits or not, against each choice", arguments: [
        (HandoffMode.verbatim, 400_000, true, HandoffPlan.Choice.sendAnyway, HandoffMode?.some(.verbatim)),
        (.verbatim, 400_000, true, .writeFile, .verbatimFile),
        (.verbatim, 400_000, true, .cancel, nil),
        (.verbatim, 4_000_000, false, .sendAnyway, .verbatim),
        (.verbatim, 4_000_000, false, .writeFile, .verbatimFile),
        (.verbatim, 4_000_000, false, .cancel, nil),
        (.verbatimFile, 4_000_000, true, .writeFile, .verbatimFile),
        (.digest, 4_000_000, true, .cancel, nil),
    ])
    func planTable(mode: HandoffMode, bytes: Int, fits: Bool, choice: HandoffPlan.Choice, chosen: HandoffMode?) {
        let made = plan(mode, bytes: bytes, window: 272_000)

        #expect(made.fits == fits)
        #expect(made.needsChoice == !fits)
        #expect(made.choices == (fits ? [] : HandoffPlan.Choice.allCases))
        #expect(made.mode == (fits ? mode : nil))
        #expect((made.warning != nil) == !fits)
        #expect(made.resolve(choice) == chosen)
    }

    @Test("the warning gives the numbers before anything is sent")
    func warningGivesNumbers() throws {
        let warning = try #require(plan(.verbatim, bytes: 4_000_000, window: 272_000).warning)
        #expect(warning.contains("1,000,000 tokens"))
        #expect(warning.contains("272,000 tokens"))
        #expect(warning.contains("217,600 tokens"))
        #expect(warning.contains("Nothing has been sent"))
    }

    @Test("an unknown window is the stated default, and says so")
    func unknownWindowIsTheStatedDefault() {
        let made = plan(.verbatim, bytes: 400_000, window: nil)
        #expect(made.window == HandoffPlan.statedWindow)
        #expect(made.windowIsStated)
        #expect(made.figures.last?.value.contains("stated default") == true)
        #expect(plan(.verbatim, bytes: 400_000, window: 0).windowIsStated)
        #expect(made.tokens == 100_000)
        #expect(made.fits)
    }

    @Test("a hand-off is refused for a chat that has not spoken, one in a terminal, or with no other agent")
    func refusals() {
        #expect(HandoffPlan.refusal(hasSpoken: false, isInteractiveTerminal: false, targets: 3) == HandoffPlan.notSpoken)
        #expect(HandoffPlan.refusal(hasSpoken: true, isInteractiveTerminal: true, targets: 3) == HandoffPlan.inTerminal)
        #expect(HandoffPlan.refusal(hasSpoken: true, isInteractiveTerminal: false, targets: 0) == HandoffPlan.noTarget)
        #expect(HandoffPlan.refusal(hasSpoken: true, isInteractiveTerminal: false, targets: 1) == nil)
    }

    @Test("a window comes from the gateway's model definition or from a [1m] model name")
    func windowSources() {
        var configuration = GatewayConfiguration()
        configuration.providers = [GatewayProvider(
            id: GatewayProviderID("p"), displayName: "P", wire: .openAIChat,
            baseURL: GatewayWireProtocol.openAIChat.defaultBaseURL,
            models: [GatewayModelDefinition(model: "big", contextWindow: 400_000)]
        )]
        #expect(HandoffPlan.contextWindow(model: "gateway:p/big", gateway: configuration) == 400_000)
        #expect(HandoffPlan.contextWindow(model: "gateway:unknown", gateway: configuration) == nil)
        #expect(HandoffPlan.contextWindow(model: "opus[1m]", gateway: configuration) == 1_000_000)
        #expect(HandoffPlan.contextWindow(model: "gpt-5", gateway: configuration) == nil)
    }

    private func worktreeSession(_ store: Store) async throws -> (Session, String) {
        let path = try await scratchRepository()
        let repo = try await store.upsert(Repo(name: "r", path: path))
        let workspace = try await store.upsert(Workspace(
            repoID: repo.id, name: "w", branch: "feature/x", path: path, baseBranch: "main"
        ))
        let session = try await store.upsert(Session(workspaceID: workspace.id, model: "opus", agentKind: .claudeCode))
        try await store.appendNext(sessionID: session.id, kind: .user, payload: user(0, "the owner's first words").payload)
        try await store.appendNext(
            sessionID: session.id, kind: .toolResult, payload: result(0, tool: "t", Self.hugeResult).payload
        )
        return (session, path)
    }

    @Test("the file form writes inside the worktree's ignored scratch and the prompt names the path")
    func fileFormWritesIntoIgnoredScratch() async throws {
        let store = try makeTestStore("verbatim-file")
        let (session, path) = try await worktreeSession(store)
        let statusBefore = try await git(["status", "--porcelain"], path)

        let form = try await HandoffPlan.delivery(
            .verbatimFile, store: store, sessionID: session.id, workspacePath: path,
            at: Date(timeIntervalSince1970: 1_790_000_000)
        )
        guard case .file(let relative)? = form else {
            Issue.record("expected a file, got \(String(describing: form))")
            return
        }
        let switched = try await AgentSwitch.retireAndSwitch(
            runner: nil, store: store, sessionID: session.id,
            controls: ComposerControls(model: "gpt-5", agentKind: .codex), account: nil, standings: [],
            delivering: form
        )
        let prompt = try await store.handoffPrompt(
            "NEXT", session: switched, deliveredSeq: nil, workspacePath: path, contextWindow: nil
        )

        #expect(relative.hasPrefix(WorktreeScratch.generated + "/handoff/"))
        #expect(relative.hasSuffix(".md"))
        let written = try String(contentsOfFile: path + "/" + relative, encoding: .utf8)
        #expect(written.contains(Self.hugeResult))
        #expect(written.contains("+staged line"))
        #expect(try await git(["status", "--porcelain"], path) == statusBefore)
        #expect(prompt.hasPrefix(HandoffFile.pointer(to: relative)))
        #expect(prompt.contains("the owner's first words"))
        #expect(!prompt.contains(Self.hugeResult))
        #expect(prompt.hasSuffix("\n\nNEXT"))
    }

    @Test("the verbatim form is sent whole, with the diff, from the store's own rows")
    func verbatimFormFromTheStore() async throws {
        let store = try makeTestStore("verbatim-store")
        let (session, path) = try await worktreeSession(store)
        let switched = try await AgentSwitch.retireAndSwitch(
            runner: nil, store: store, sessionID: session.id,
            controls: ComposerControls(model: "gpt-5", agentKind: .codex), account: nil, standings: [],
            delivering: .verbatim
        )

        let prompt = try await store.handoffPrompt(
            "NEXT", session: switched, deliveredSeq: nil, workspacePath: path, contextWindow: 1_000
        )

        #expect(prompt.contains(ConversationHandoff.verbatimHeading))
        #expect(prompt.contains(Self.hugeResult))
        #expect(prompt.contains("+unstaged line"))
        #expect(prompt.hasSuffix("\n\nNEXT"))
    }

    @Test("the override is the new segment's first prompt, and the cursor waits for a real reply")
    func overrideIsTheFirstPromptAndTheCursorWaits() async throws {
        let store = try makeTestStore("verbatim-switch")
        let session = try await makeSession(store, agent: .claudeCode, model: "opus")
        try await store.appendNext(sessionID: session.id, kind: .user, payload: user(0, "before the switch").payload)
        try await store.appendNext(
            sessionID: session.id, kind: .toolResult, payload: result(0, tool: "t", Self.hugeResult).payload
        )

        let switched = try await AgentSwitch.retireAndSwitch(
            runner: nil, store: store, sessionID: session.id,
            controls: ComposerControls(model: "gpt-5", agentKind: .codex), account: nil, standings: [],
            delivering: .verbatim
        )
        #expect(try await store.owedHandoffDelivery(sessionID: session.id)?.form == .verbatim)
        let delivery = try await claimed(store, switched, "WORDS FOR CODEX")
        let box = codexBox()
        let codex = try await codexRunner(store, switched, box)
        try await codex.sendDelivery(delivery)

        let sent = try #require(codexText("turn/start", box))
        #expect(sent.contains(ConversationHandoff.verbatimHeading))
        #expect(sent.contains(Self.hugeResult))
        #expect(sent.hasSuffix("\n\nWORDS FOR CODEX"))
        #expect(try await cursor(store, switched) == -1)
        #expect(try await store.owedHandoffDelivery(sessionID: session.id) != nil)

        emitCodexReply(box)
        await waitUntil("the reply to move the cursor", within: .seconds(60)) {
            ((try? await store.activeSegment(sessionID: session.id))??.cursorSeq ?? -1) > -1
        }
        #expect(try await store.owedHandoffDelivery(sessionID: session.id) == nil)
        await codex.shutdown()
    }

    @Test("a switch without an override keeps the digest, and clears an override another switch left owed")
    func noOverrideKeepsTheDigest() async throws {
        let store = try makeTestStore("verbatim-none")
        let session = try await makeSession(store, agent: .claudeCode, model: "opus")
        try await store.appendNext(sessionID: session.id, kind: .user, payload: user(0, "before the switch").payload)
        let switched = try await AgentSwitch.retireAndSwitch(
            runner: nil, store: store, sessionID: session.id,
            controls: ComposerControls(model: "gpt-5", agentKind: .codex), account: nil, standings: []
        )

        let prompt = try await store.handoffPrompt(
            "NEXT", session: switched, deliveredSeq: nil, workspacePath: "/nowhere", contextWindow: nil
        )

        #expect(try await store.owedHandoffDelivery(sessionID: session.id) == nil)
        #expect(!prompt.contains(ConversationHandoff.verbatimHeading))

        _ = try await AgentSwitch.retireAndSwitch(
            runner: nil, store: store, sessionID: session.id,
            controls: ComposerControls(model: "pi", agentKind: .pi), account: nil, standings: [], delivering: .verbatim
        )
        _ = try await AgentSwitch.retireAndSwitch(
            runner: nil, store: store, sessionID: session.id,
            controls: ComposerControls(model: "gpt-5", agentKind: .codex), account: nil, standings: []
        )
        #expect(try await store.owedHandoffDelivery(sessionID: session.id) == nil)
        #expect(prompt.contains("Conversation record: 1 turn"))
    }
}
