import Foundation
import Testing
@testable import Core

actor DeliveryCounter {
    private(set) var sent: [WorkspaceMessage] = []

    func deliver(_ message: WorkspaceMessage) async -> WorkspaceMessageDeliveryOutcome {
        sent.append(message)
        try? await Task.sleep(for: .milliseconds(20))
        return .sent(message)
    }
}

@Suite("decisions", .tags(.persistence), .scratchDirectory)
struct DecisionTests {
    private static let two = [DecisionOption(label: "Ship now"), DecisionOption(label: "Wait for review")]
    private let workspace = WorkspaceID("w-1")
    private let chat = SessionID("s-1")

    private func ask(_ request: DecisionRequest, at now: Date = Date()) -> Result<Decision, DecisionRefusal> {
        request.decision(in: workspace, chat: chat, at: now)
    }

    @Test("a question, two to six options with labels, and an expiry of at most seven days")
    func bounds() throws {
        let made = try ask(DecisionRequest(question: "  Ship it?  ", options: Self.two)).get()
        #expect(made.question == "Ship it?")
        #expect(made.isOpen)
        #expect(made.expiresAt == nil)
        #expect(ask(DecisionRequest(question: " ", options: Self.two)) == .failure(.noQuestion))
        #expect(ask(DecisionRequest(question: String(repeating: "a", count: 501), options: Self.two))
            == .failure(.tooLong(field: "question", limit: 500)))
        #expect(ask(DecisionRequest(question: "q", detail: String(repeating: "d", count: 4_001), options: Self.two))
            == .failure(.tooLong(field: "detail", limit: 4_000)))
        #expect(ask(DecisionRequest(question: "q", options: [DecisionOption(label: "only")])) == .failure(.optionCount(1)))
        let seven = (1...7).map { DecisionOption(label: "o\($0)") }
        #expect(ask(DecisionRequest(question: "q", options: seven)) == .failure(.optionCount(7)))
        #expect(ask(DecisionRequest(question: "q", options: [DecisionOption(label: "a"), DecisionOption(label: " ")]))
            == .failure(.emptyLabel(2)))
        #expect(ask(DecisionRequest(question: "q", options: [DecisionOption(label: "Yes"), DecisionOption(label: "yes")]))
            == .failure(.repeatedLabel("yes")))
        #expect(ask(DecisionRequest(question: "q", options: [DecisionOption(label: String(repeating: "l", count: 81)), DecisionOption(label: "b")]))
            == .failure(.tooLong(field: "options[0].label", limit: 80)))
        #expect(ask(DecisionRequest(question: "q", options: [DecisionOption(label: "a\nb"), DecisionOption(label: "c")]))
            == .failure(.lineBreak(field: "options[0].label")))
        #expect(ask(DecisionRequest(question: "q\u{202E}evil", options: Self.two)) == .failure(.hiddenCharacters(field: "question")))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let week = try ask(DecisionRequest(question: "q", options: Self.two, expiresInMinutes: 10_080), at: now).get()
        #expect(week.expiresAt == now.addingTimeInterval(7 * 24 * 3600))
        #expect(ask(DecisionRequest(question: "q", options: Self.two, expiresInMinutes: 10_081)) == .failure(.badExpiry))
        #expect(ask(DecisionRequest(question: "q", options: Self.two, expiresInMinutes: 0)) == .failure(.badExpiry))
    }

    @Test("an answer is an option by number or label, with text only where it is allowed")
    func choices() throws {
        let plain = try ask(DecisionRequest(question: "q", options: Self.two)).get()
        #expect(DecisionChoice.read(option: "2", text: nil, for: plain) == .success(DecisionChoice(option: 1)))
        #expect(DecisionChoice.read(option: "ship NOW", text: nil, for: plain) == .success(DecisionChoice(option: 0)))
        #expect(DecisionChoice.read(option: "3", text: nil, for: plain) == .failure(.noSuchOption("3", count: 2)))
        #expect(DecisionChoice.read(option: nil, text: nil, for: plain) == .failure(.noChoice(allowsText: false)))
        #expect(DecisionChoice.read(option: "1", text: "and tag it", for: plain) == .failure(.textNotAllowed))
        let open = try ask(DecisionRequest(question: "q", options: Self.two, allowsText: true)).get()
        #expect(DecisionChoice.read(option: nil, text: " neither ", for: open) == .success(DecisionChoice(text: "neither")))
        #expect(DecisionChoice.read(option: "1", text: "then tag", for: open) == .success(DecisionChoice(option: 0, text: "then tag")))
    }

    @Test("decisions round trip through the one settings key, with three open per chat and ten per workspace")
    func persistence() async throws {
        let store = try makeTestStore("decisions-caps")
        for index in 0..<3 {
            let made = try ask(DecisionRequest(question: "q\(index)", detail: "why", options: Self.two, allowsText: true)).get()
            #expect(try await DecisionBook.add(made, in: store).get() == made)
        }
        let fourth = try ask(DecisionRequest(question: "q3", options: Self.two)).get()
        #expect(try await DecisionBook.add(fourth, in: store) == .failure(.chatFull))
        let stored = await DecisionBook.all(in: store)
        #expect(stored.count == 3)
        #expect(stored.first?.detail == "why")
        #expect(try await store.setting(DecisionBook.key) != nil)

        for index in 0..<7 {
            let made = try DecisionRequest(question: "o\(index)", options: Self.two)
                .decision(in: workspace, chat: SessionID("s-\(index + 2)")).get()
            _ = try await DecisionBook.add(made, in: store).get()
        }
        let eleventh = try DecisionRequest(question: "too many", options: Self.two).decision(in: workspace, chat: SessionID("s-x")).get()
        #expect(try await DecisionBook.add(eleventh, in: store) == .failure(.workspaceFull))
        let elsewhere = try DecisionRequest(question: "other", options: Self.two).decision(in: WorkspaceID("w-2"), chat: SessionID("s-y")).get()
        #expect(try await DecisionBook.add(elsewhere, in: store).get() == elsewhere)

        let first = try #require(stored.first)
        _ = try await DecisionBook.withdraw(first.id, in: store).get()
        let freed = try ask(DecisionRequest(question: "room again", options: Self.two)).get()
        #expect(try await DecisionBook.add(freed, in: store).get() == freed)
    }

    @Test("closed decisions are pruned after thirty days and open ones are kept")
    func pruning() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let old = Decision(workspaceID: workspace, sessionID: chat, question: "old", options: Self.two,
                           state: .withdrawn(at: now.addingTimeInterval(-31 * 24 * 3600)))
        let recent = Decision(workspaceID: workspace, sessionID: chat, question: "recent", options: Self.two,
                              state: .expired(at: now.addingTimeInterval(-29 * 24 * 3600)))
        let open = Decision(workspaceID: workspace, sessionID: chat, question: "open", options: Self.two,
                            createdAt: now.addingTimeInterval(-90 * 24 * 3600))
        #expect(DecisionBook.pruned([old, recent, open], now: now).map(\.question) == ["recent", "open"])
    }

    @Test("two answers racing deliver once, and the loser is told it is already answered")
    func race() async throws {
        let fixture = try await OrchestrationFixture.make("decisions-race")
        let store = fixture.store
        let made = try DecisionRequest(question: "Which way?", options: Self.two)
            .decision(in: fixture.worker.id, chat: fixture.workerChat.id).get()
        _ = try await DecisionBook.add(made, in: store).get()
        let counter = DeliveryCounter()
        let deliver: WorkspaceMessageDelivering = { await counter.deliver($0) }
        async let first = DecisionDesk.answer(made.id, option: "1", text: nil, by: .owner, from: .ownerClient, store: store, deliver: deliver)
        async let second = DecisionDesk.answer(made.id, option: "2", text: nil, by: .owner, from: .ownerClient, store: store, deliver: deliver)
        let outcomes = await [first, second]
        #expect(await counter.sent.count == 1)
        #expect(outcomes.count { if case .success = $0 { true } else { false } } == 1)
        #expect(outcomes.contains(.failure(.notOpen(made.id.rawValue, state: "answered"))))
        let settled = try #require(await DecisionBook.decision(made.id, in: store))
        #expect(settled.delivery?.deliveredAt != nil)
        let sent = try #require(await counter.sent.first)
        #expect(sent.replySessionID == fixture.workerChat.id)
        #expect(sent.target.workspaceID == fixture.worker.id)
        #expect(sent.text.contains("option"))
        #expect(!sent.text.contains("Which way?"))
        #expect(sent.id == settled.delivery?.message)
    }

    @Test("a refused delivery leaves the decision open to answer again")
    func refusedDelivery() async throws {
        let store = try makeTestStore("decisions-refused")
        let made = try ask(DecisionRequest(question: "q", options: Self.two)).get()
        _ = try await DecisionBook.add(made, in: store).get()
        let refused = await DecisionDesk.answer(
            made.id, option: "1", text: nil, by: .owner, from: .ownerClient, store: store, deliver: { _ in .refused("gone") }
        )
        guard case .failure(.notDelivered) = refused else {
            Issue.record("a refused delivery was reported as answered")
            return
        }
        #expect(await DecisionBook.decision(made.id, in: store)?.isOpen == true)
    }

    @Test("withdrawing closes an open decision once, and an expired one is told to its chat once")
    func withdrawAndExpiry() async throws {
        let fixture = try await OrchestrationFixture.make("decisions-expire")
        let store = fixture.store
        let now = Date()
        let gone = try DecisionRequest(question: "never mind", options: Self.two)
            .decision(in: fixture.worker.id, chat: fixture.workerChat.id).get()
        _ = try await DecisionBook.add(gone, in: store).get()
        #expect(try await DecisionBook.withdraw(gone.id, in: store).get().state.word == "withdrawn")
        #expect(try await DecisionBook.withdraw(gone.id, in: store) == .failure(.notOpen(gone.id.rawValue, state: "withdrawn")))

        let soon = try DecisionRequest(question: "by lunch?", options: Self.two, expiresInMinutes: 1)
            .decision(in: fixture.worker.id, chat: fixture.workerChat.id, at: now).get()
        _ = try await DecisionBook.add(soon, in: store).get()
        let counter = DeliveryCounter()
        let early = await DecisionDesk.expireDue(store: store, now: now, deliver: { await counter.deliver($0) })
        #expect(early.isEmpty)
        let later = now.addingTimeInterval(120)
        let answer = await DecisionDesk.answer(
            soon.id, option: "1", text: nil, by: .owner, from: .ownerClient, store: store, now: later, deliver: { await counter.deliver($0) }
        )
        #expect(answer == .failure(.expired(soon.id.rawValue)))
        let expired = await DecisionDesk.expireDue(store: store, now: later, deliver: { await counter.deliver($0) })
        #expect(expired.map(\.id) == [soon.id])
        #expect(await DecisionDesk.expireDue(store: store, now: later, deliver: { await counter.deliver($0) }).isEmpty)
        #expect(await counter.sent.count == 1)
        #expect(await counter.sent.first?.text.contains("expired") == true)
    }

    @Test("a claim left undelivered by a quit is settled from whether its message exists")
    func recovery() async throws {
        let store = try makeTestStore("decisions-recover")
        let made = try ask(DecisionRequest(question: "q", options: Self.two)).get()
        _ = try await DecisionBook.add(made, in: store).get()
        let then = Date().addingTimeInterval(-60)
        let answer = DecisionAnswer(option: 0, text: nil, at: then, by: .owner)
        _ = try await DecisionBook.claim(made.id, as: .answered(answer), message: .new(), in: store, now: then).get()
        #expect(await DecisionBook.holdsChat(chat, in: store)?.isDelivering == true)
        try await DecisionBook.recover(claimedBefore: Date(), in: store)
        let reopened = try #require(await DecisionBook.decision(made.id, in: store))
        #expect(reopened.isOpen)
        #expect(reopened.delivery == nil)
    }

    @Test("an open decision makes the chat wait on the owner, and an answer in flight keeps it busy")
    func rest() async throws {
        let fixture = try await OrchestrationFixture.make("decisions-rest")
        let store = fixture.store
        try await store.appendNext(sessionID: fixture.workerChat.id, kind: .result, payload: OrchestrationRows.result())
        let idle = await ChatRest.read(fixture.workerChat.id, after: nil, delivery: nil, needsResult: true, store: store)
        #expect(idle == .atRest)
        let made = try DecisionRequest(question: "Delete the old table?", options: Self.two)
            .decision(in: fixture.worker.id, chat: fixture.workerChat.id).get()
        _ = try await DecisionBook.add(made, in: store).get()
        #expect(await ChatRest.read(fixture.workerChat.id, after: nil, delivery: nil, needsResult: true, store: store) == .waitingOnOwner)

        let status = try await WorkspaceStatusReport.chat(fixture.workerChat, in: fixture.worker, store: store)
        #expect(status["waiting_on"]?["kind"] == .string("decision"))
        #expect(status["waiting_on"]?["decision_id"] == .string(made.id.rawValue))
        let verdict = UplinkCommandWait.verdict(status: .object(["state": .string("active"), "chats": .array([status])]))
        guard case .blocked(let why) = verdict else {
            Issue.record("an open decision did not stop the wait")
            return
        }
        #expect(why.contains("Delete the old table?"))

        let answer = DecisionAnswer(option: 1, text: nil, at: Date(), by: .owner)
        _ = try await DecisionBook.claim(made.id, as: .answered(answer), message: .new(), in: store, now: Date()).get()
        #expect(await ChatRest.read(fixture.workerChat.id, after: nil, delivery: nil, needsResult: true, store: store) == .busy)
    }

    @Test("the decide verbs name their tools, and the longest words win")
    func verbs() throws {
        #expect(try UplinkCommandParser.parse(["decide", "list"]).get().command
            == .call(tool: "decision_list", tokens: [], positional: []))
        #expect(try UplinkCommandParser.parse(["decide", "show", "abc123"]).get().command
            == .call(tool: "decision_list", tokens: ["abc123"], positional: ["decision"]))
        #expect(try UplinkCommandParser.parse(["decide", "abc123", "Wait", "for", "review"]).get().command
            == .call(tool: "decision_answer", tokens: ["abc123", "Wait", "for", "review"], positional: ["decision", "option"]))
        let schema = DecisionAnswerTool { _ in .refused("") }.tool.inputSchema
        let built = try UplinkCommandArguments.build(
            tool: "decision_answer", tokens: ["abc123", "2", "--text", "and tag it"], positional: ["decision", "option"], schema: schema
        ).get()
        #expect(built == .object(["decision": .string("abc123"), "option": .string("2"), "text": .string("and tag it")]))
        let written = try UplinkCommandArguments.build(
            tool: "decision_answer", tokens: ["--text", "neither", "abc123"], positional: ["decision", "option"], schema: schema
        ).get()
        #expect(written == .object(["decision": .string("abc123"), "text": .string("neither")]))
    }

    @Test("an id is found whole or by a unique prefix of six characters or more")
    func lookup() {
        let first = Decision(id: DecisionID("abcdef12-0000"), workspaceID: workspace, sessionID: chat, question: "a", options: Self.two)
        let second = Decision(id: DecisionID("abcdef99-0000"), workspaceID: workspace, sessionID: chat, question: "b", options: Self.two)
        #expect(DecisionBook.find("ABCDEF12", among: [first, second]) == first)
        #expect(DecisionBook.find("abcdef", among: [first, second]) == nil)
        #expect(DecisionBook.find("abc", among: [first]) == nil)
        #expect(DecisionBook.find("abcdef99-0000", among: [first, second]) == second)
    }
}
