import Foundation
import Testing
@testable import Core

private func speedNumber(_ value: Double) -> GatewayJSON { .number(String(value)) }

private func loadAverage() -> Double {
    var samples = [0.0, 0.0, 0.0]
    return getloadavg(&samples, 3) > 0 ? samples[0] : -1
}

private let speedEnabled = ProcessInfo.processInfo.environment["UD_LIVE_SPEED"] == "1"

@Suite(
    "Speed tasks through the app's own launch path (UD_LIVE_SPEED=1, spends tokens)",
    .tags(.agentProtocol, .subprocess),
    .enabled(if: speedEnabled),
    .serialized
)
struct SpeedLiveTests {
    private struct SpeedTask: Decodable {
        let id: String
        let prompt: String
    }

    private struct Setting {
        let environment = ProcessInfo.processInfo.environment
        var tools: String { environment["UD_SPEED_TOOLS"] ?? FileManager.default.currentDirectoryPath + "/Tools/speed" }
        var base: String { environment["UD_SPEED_BASE"] ?? "http://127.0.0.1:14420" }
        var model: String { environment["UD_SPEED_MODEL"] ?? "claude-haiku-4-5-20251001" }
        var throughGateway: Bool { environment["UD_SPEED_GATEWAY"] == "1" }
        var harness: String { environment["UD_SPEED_HARNESS"] ?? "claude" }
        var wanted: Set<String> { Set((environment["UD_SPEED_TASKS"] ?? "").split(separator: ",").map(String.init)) }

        func key() throws -> String {
            let file = try #require(environment["UD_SPEED_KEY_FILE"], "name a file holding the provider's key")
            return try String(contentsOfFile: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        func out() throws -> String { try #require(environment["UD_SPEED_OUT"], "name a file for the traces") }
    }

    private func tasks(_ setting: Setting) throws -> [SpeedTask] {
        let data = try Data(contentsOf: URL(filePath: setting.tools + "/tasks.json"))
        return try JSONDecoder().decode([SpeedTask].self, from: data).filter { setting.wanted.isEmpty || setting.wanted.contains($0.id) }
    }

    private func setup(_ store: Store) async throws -> [MCPServerLaunch] {
        guard let path = ProcessInfo.processInfo.environment["UD_SPEED_SETUP"] else { return [] }
        let setup = try WorkspaceSetup.read(Data(contentsOf: URL(filePath: path)))
        if let claude = setup.claudeCode, let encoded = claude.encoded() {
            try await store.setSetting(ClaudeLaunchSettings.key, encoded)
        }
        return (setup.mcpServers ?? []).compactMap { server in
            server.transport.map {
                MCPServerLaunch.resolve(MCPServerDefinition(name: server.name, transport: $0), secrets: .inMemory())
            }
        }
    }

    private func fixture(_ setting: Setting, _ task: SpeedTask) async throws -> String {
        let directory = try setting.out() + ".repos/\(task.id)-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(
            atPath: (directory as NSString).deletingLastPathComponent, withIntermediateDirectories: true
        )
        try FileManager.default.copyItem(atPath: setting.tools + "/fixture", toPath: directory)
        for arguments in [["init", "-q", "-b", "main"], ["add", "-A"],
                          ["-c", "user.name=bench", "-c", "user.email=bench@example.invalid", "commit", "-qm", "fixture"]] {
            let result = try await Shell.run("/usr/bin/git", arguments, cwd: directory)
            try #require(result.ok, "\(result.stderr)")
        }
        return directory
    }

    private func gateway(_ setting: Setting, key: String) async -> GatewayService {
        let provider = GatewayFixtures.provider("speed", wire: .anthropicMessages, base: setting.base)
        let alias = GatewayModelAlias(alias: "speed", primary: GatewayRouteTarget(provider: provider.id, model: setting.model))
        return await GatewayFixtures.service(
            GatewayConfiguration(providers: [provider], aliases: [alias]),
            secrets: [GatewaySecrets.reference(for: provider.id): key]
        )
    }

    @Test("a turn's checkpoint snapshot is timed on a copy of a real worktree")
    func snapshot() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let worktree = environment["UD_SPEED_SNAPSHOT_REPO"] else { return }
        let out = try Setting().out()
        var seconds: [Double] = []
        for _ in 0..<3 {
            let started = ContinuousClock.now
            let snapshot = try await Git.captureSnapshot(in: worktree, sessionID: SessionID("speed"))
            let taken = started.duration(to: .now)
            seconds.append(Double(taken.components.seconds) + Double(taken.components.attoseconds) / 1e18)
            try await Git.deleteSnapshot(snapshot, in: worktree)
        }
        let line = GatewayJSON.fields([
            "snapshot": .string(worktree), "load": speedNumber(loadAverage()), "seconds": .array(seconds.map(speedNumber)),
        ]).text
        let handle = try FileHandle(forWritingTo: URL(filePath: out))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((line + "\n").utf8))
        try handle.close()
    }

    @Test("each speed task runs to its result through the runner the app uses, and its trace is kept")
    func run() async throws {
        let setting = Setting()
        let key = try setting.key()
        let out = try setting.out()
        for task in try tasks(setting) {
            let store = try makeTestStore("speed-\(task.id)")
            let servers = try await setup(store)
            let directory = try await fixture(setting, task)
            let repo = try await store.upsert(Repo(name: "speed", path: directory))
            let workspace = try await store.upsert(Workspace(
                repoID: repo.id, name: "speed", branch: "main", path: directory, baseBranch: "main"
            ))
            let service = setting.throughGateway || setting.harness == "native" ? await gateway(setting, key: key) : nil
            defer { service?.stop() }
            let kind: AgentKind = setting.harness == "native" ? .native : .claudeCode
            let session = try await store.upsert(Session(
                workspaceID: workspace.id,
                model: service == nil ? setting.model : GatewayModelName.model(for: "speed"),
                effort: "", agentKind: kind, permissionMode: .bypassPermissions
            ))
            let segment = try await activeSegmentID(store, session)
            let launch = service?.launch(for: session)
            let trace = "\(out).\(task.id).\(UUID().uuidString.prefix(8)).trace"
            let tee = setting.tools + "/tee.py"
            let runner: any SessionRunner
            if kind == .native {
                runner = NativeAgentRunner(
                    workspacePath: directory, session: session, store: store, segmentID: segment,
                    gateway: try #require(launch)
                )
            } else {
                var inherited = Shell.environment()
                if launch == nil {
                    inherited["ANTHROPIC_BASE_URL"] = setting.base
                    inherited["ANTHROPIC_AUTH_TOKEN"] = key
                }
                runner = AgentRunner(
                    workspacePath: directory, session: session, store: store, segmentID: segment,
                    mcpServers: servers, gateway: launch, inheritedEnvironment: inherited
                ) { launch in
                    StreamingProcess(
                        executable: "/usr/bin/python3", arguments: [tee, trace, launch.executable] + launch.arguments,
                        cwd: launch.cwd, environment: launch.environment, mergeStderr: false
                    )
                }
            }
            if let typing = ProcessInfo.processInfo.environment["UD_SPEED_PREWARM"].flatMap(Double.init) {
                try await runner.prewarm()
                try await Task.sleep(for: .seconds(typing))
            }
            let began = Date().timeIntervalSince1970
            try await runner.send(task.prompt, recording: nil)
            await waitUntil("the \(task.id) turn ended", within: .seconds(600)) {
                ((try? await store.messages(sessionID: session.id)) ?? []).contains { $0.kind == .result }
            }
            let ended = Date().timeIntervalSince1970
            runner.terminateNow()
            let rows = try await store.messages(sessionID: session.id)
            let result = rows.last { $0.kind == .result }.map { String(decoding: $0.payload, as: UTF8.self) } ?? ""
            let records = await service?.telemetry.records(for: workspace.id) ?? []
            let gatewayRows: [GatewayJSON] = records.map { record in
                .fields([
                    "status": speedNumber(Double(record.status ?? 0)),
                    "first_token_s": speedNumber(record.firstTokenAfter ?? -1),
                    "duration_s": speedNumber(record.duration ?? -1),
                    "cache_read": speedNumber(Double(record.usage.cacheRead)),
                    "cache_write": speedNumber(Double(record.usage.cacheWrite)),
                    "input": speedNumber(Double(record.usage.freshInput)),
                    "output": speedNumber(Double(record.usage.output)),
                    "notes": .array(record.notes.map { .string($0) }),
                ])
            }
            let line = GatewayJSON.fields([
                "task": .string(task.id), "harness": .string(setting.harness), "model": .string(setting.model),
                "path": .string(setting.throughGateway || kind == .native ? "app+gateway" : "app"),
                "setup": .bool(!servers.isEmpty), "load": speedNumber(loadAverage()),
                "prewarmed": .bool(ProcessInfo.processInfo.environment["UD_SPEED_PREWARM"] != nil), "began": speedNumber(began), "ended": speedNumber(ended),
                "directory": .string(directory), "trace": .string(kind == .native ? "" : trace),
                "result": .string(result), "gateway": .array(gatewayRows),
            ]).text
            let handle = try FileHandle(forWritingTo: URL(filePath: out))
            try handle.seekToEnd()
            try handle.write(contentsOf: Data((line + "\n").utf8))
            try handle.close()
        }
    }
}
