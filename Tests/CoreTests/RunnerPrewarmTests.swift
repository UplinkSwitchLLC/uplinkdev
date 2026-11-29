import Foundation
import Synchronization
import Testing
@testable import Core

private final class HeldProcess: AgentProcessing, Sendable {
    private let written = Mutex<[String]>([])
    private let running = Mutex(true)
    private let out: AsyncThrowingStream<String, Error>.Continuation
    private let err: AsyncStream<String>.Continuation
    let lines: AsyncThrowingStream<String, Error>
    let errorLines: AsyncStream<String>

    init() {
        (lines, out) = AsyncThrowingStream.makeStream(of: String.self, throwing: Error.self, bufferingPolicy: .unbounded)
        (errorLines, err) = AsyncStream.makeStream(of: String.self, bufferingPolicy: .unbounded)
    }

    var isRunning: Bool { running.withLock { $0 } }
    var exitStatus: Int32 { get async { 0 } }
    var stdin: [String] { written.withLock { $0 } }

    func writeLine(_ text: String) { written.withLock { $0.append(text) } }
    func closeStdin() {}
    func terminate() {
        running.withLock { $0 = false }
        out.finish()
        err.finish()
    }
    func kill() { terminate() }
}

private final class Spawns: Sendable {
    private let made = Mutex<[HeldProcess]>([])

    var all: [HeldProcess] { made.withLock { $0 } }

    var factory: @Sendable (AgentLaunch) -> any AgentProcessing {
        { _ in
            let process = HeldProcess()
            self.made.withLock { $0.append(process) }
            return process
        }
    }
}

@Suite("Starting a chat's agent while the owner is still typing")
struct RunnerPrewarmTests {
    @Test("the first words in an empty composer start the agent, and nothing else does")
    func decision() {
        #expect(RunnerPrewarm.starts(.init(previousDraft: "", draft: "R")))
        #expect(RunnerPrewarm.starts(.init(previousDraft: " \n", draft: " \nRe")))
        #expect(!RunnerPrewarm.starts(.init(previousDraft: "Re", draft: "Ren")))
        #expect(!RunnerPrewarm.starts(.init(previousDraft: "", draft: "   ")))
        #expect(!RunnerPrewarm.starts(.init(previousDraft: "", draft: "R", isRunning: true)))
        #expect(!RunnerPrewarm.starts(.init(previousDraft: "", draft: "R", isSending: true)))
        #expect(!RunnerPrewarm.starts(.init(previousDraft: "", draft: "R", hasQueuedMessages: true)))
        #expect(!RunnerPrewarm.starts(.init(previousDraft: "", draft: "R", isClosing: true)))
        #expect(!RunnerPrewarm.starts(.init(previousDraft: "", draft: "R", runsInTerminal: true)))
    }

    private func runner(_ spawns: Spawns, label: String) async throws -> (AgentRunner, Store) {
        let store = try makeTestStore(label)
        let repo = try await store.upsert(Repo(name: "r", path: "/tmp/r-\(UUID().uuidString)"))
        let workspace = try await store.upsert(Workspace(
            repoID: repo.id, name: "w", branch: "b", path: "/tmp/w", baseBranch: "main"
        ))
        let session = try await store.upsert(Session(
            workspaceID: workspace.id, model: "opus", permissionMode: .bypassPermissions
        ))
        let runner = AgentRunner(
            workspacePath: TestScratch.unique(label), session: session, store: store,
            segmentID: try await activeSegmentID(store, session), inheritedEnvironment: ["PATH": "/usr/bin:/bin"],
            makeProcess: spawns.factory
        )
        return (runner, store)
    }

    @Test("a prewarmed agent is started without a prompt, and the send that follows uses that same process")
    func prewarmThenSend() async throws {
        let spawns = Spawns()
        let (runner, _) = try await runner(spawns, label: "prewarm-send")
        defer { runner.terminateNow() }

        try await runner.prewarm()
        #expect(spawns.all.count == 1)
        #expect(spawns.all.first?.stdin.isEmpty == true)

        try await runner.send("hello", recording: nil)
        #expect(spawns.all.count == 1)
        #expect(spawns.all.first?.stdin.count == 1)
        #expect(spawns.all.first?.stdin.first?.contains("hello") == true)
    }

    @Test("prewarming a live agent, or twice, starts nothing more")
    func prewarmIsIdempotent() async throws {
        let spawns = Spawns()
        let (runner, _) = try await runner(spawns, label: "prewarm-twice")
        defer { runner.terminateNow() }

        try await runner.prewarm()
        try await runner.prewarm()
        try await runner.send("one", recording: nil)
        try await runner.prewarm()
        #expect(spawns.all.count == 1)
    }

    @Test("a send that arrives while the agent is being prewarmed uses one process and its prompt reaches it")
    func sendDuringPrewarm() async throws {
        let spawns = Spawns()
        let (runner, _) = try await runner(spawns, label: "prewarm-race")
        defer { runner.terminateNow() }

        async let warming: Void = runner.prewarm()
        async let sending: Void = runner.send("hello", recording: nil)
        _ = try await (warming, sending)
        #expect(spawns.all.count == 1)
        #expect(spawns.all.first?.stdin.count == 1)
    }

    @Test("an agent retired for idleness says so when prewarmed, so the chat builds a new one")
    func retiredRunnerRefuses() async throws {
        let spawns = Spawns()
        let (runner, _) = try await runner(spawns, label: "prewarm-retired")
        try await runner.prewarm()
        #expect(await runner.evictIfIdle(for: .zero))
        await #expect(throws: ProviderIdleError.self) { try await runner.prewarm() }
    }
}
