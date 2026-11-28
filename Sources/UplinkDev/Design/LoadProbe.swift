import AppKit
import Core
import Foundation
import Synchronization

#if DEBUG
@MainActor
enum LoadProbe {
    private static let flag = "--load-probe"
    private static let chats = 8

    static var isRequested: Bool { CommandLine.arguments.contains(flag) }

    static func runAndExit() -> Never {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { await run() }
        RunLoop.main.run()
        exit(1)
    }

    private static var directory: String {
        ProbeHarness.text(flag, or: NSTemporaryDirectory() + "uplinkdev-load")
    }

    private static var deltas: Int { ProbeHarness.count("--load-deltas", or: 4_000) }
    private static var deltaGap: Duration { .microseconds(ProbeHarness.count("--load-delta-gap-us", or: 2_000)) }
    private static var upstreamDeltas: Int { ProbeHarness.count("--load-upstream-deltas", or: 800) }

    private final class Counters: Sendable {
        let requests = Mutex(0)
        let bytes = Mutex(0)
        let failures = Mutex(0)
        let peak = Mutex(0)
        let streaming = Mutex(true)
    }

    nonisolated private static func footprint() -> Int {
        var usage = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        return result == 0 ? Int(usage.ri_phys_footprint) : 0
    }

    nonisolated private static func processCPUSeconds() -> Double {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return 0 }
        func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }

    private static func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1_000 + Double(duration.components.attoseconds) / 1e15
    }

    nonisolated private static func stream(for wire: GatewayWireProtocol, model: String, deltas: Int) -> Data {
        guard let codec = GatewayCodecs.client(wire) else { return Data() }
        var encoder = codec.makeStreamEncoder(request: GatewayCanonicalRequest(model: model), origin: wire)
        var events: [GatewayStreamEvent] = [.start(id: "msg_probe", model: model), .thinkingDelta("planning ")]
        for index in 0 ..< deltas { events.append(.textDelta("word\(index) ")) }
        events.append(.toolCallStart(index: 0, id: "call_probe", name: "write_file"))
        events.append(.toolCallDelta(index: 0, arguments: #"{"path":"a.txt","#))
        events.append(.toolCallDelta(index: 0, arguments: #""content":"hello"}"#))
        events.append(.usage(GatewayUsage(freshInput: 2_000, output: deltas)))
        events.append(.finish(.toolUse))
        var out = Data()
        for event in events {
            for line in encoder.encode(event) { out.append(line.encoded) }
        }
        for line in encoder.finish() { out.append(line.encoded) }
        return out
    }

    private static func startUpstream(deltas: Int) async throws -> GatewayListener {
        let chat = stream(for: .openAIChat, model: "m", deltas: deltas)
        let anthropic = stream(for: .anthropicMessages, model: "m", deltas: deltas)
        return try await GatewayListener.start(preferredPort: 0) { request, responder in
            let body = request.path.hasSuffix("/messages") ? anthropic : chat
            do {
                try await responder.begin(status: 200, headers: GatewayHTTPHeaders(["content-type": "text/event-stream"]))
                var offset = 0
                while offset < body.count, !Task.isCancelled {
                    let end = min(offset + 1_400, body.count)
                    try await responder.send(body.subdata(in: offset ..< end))
                    offset = end
                    try await Task.sleep(for: .milliseconds(1))
                }
                await responder.end()
            } catch {
                return
            }
        }
    }

    private static func gateway(upstream: GatewayListener) async -> GatewayService {
        let models = [GatewayModelDefinition(model: "m", inputPrice: 1, cachedInputPrice: 0.1, outputPrice: 5)]
        let chat = GatewayProvider(
            id: GatewayProviderID("chat"), displayName: "Chat", wire: .openAIChat,
            baseURL: upstream.baseURL + "/v1", models: models
        )
        let anthropic = GatewayProvider(
            id: GatewayProviderID("anthropic"), displayName: "Anthropic", wire: .anthropicMessages,
            baseURL: upstream.baseURL, models: models
        )
        var configuration = GatewayConfiguration(providers: [chat, anthropic])
        configuration.port = 0
        configuration.capturesBodies = true
        return GatewayService(
            configuration: configuration, secrets: .inMemory(), tokens: GatewayTokens(ownerToken: "udgw-probe")
        )
    }

    nonisolated private static func request(index: Int, base: String, token: String) -> URLRequest? {
        let shapes: [(path: String, body: String)] = [
            ("/v1/chat/completions", #"{"model":"chat/m","stream":true,"messages":[{"role":"user","content":"go"}]}"#),
            ("/v1/messages", #"{"model":"anthropic/m","max_tokens":4096,"stream":true,"messages":[{"role":"user","content":"go"}]}"#),
            ("/v1/messages", #"{"model":"chat/m","max_tokens":4096,"stream":true,"messages":[{"role":"user","content":"go"}]}"#),
            ("/v1/responses", #"{"model":"anthropic/m","stream":true,"input":"go"}"#),
        ]
        let shape = shapes[index % shapes.count]
        guard let url = URL(string: base + shape.path) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = Data(shape.body.utf8)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 120
        return request
    }

    private static func run() async {
        do {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        } catch {
            FileHandle.standardError.write(Data("\(directory): \(error)\n".utf8))
            exit(1)
        }
        let upstream: GatewayListener
        do {
            upstream = try await startUpstream(deltas: upstreamDeltas)
        } catch {
            FileHandle.standardError.write(Data("the stand-in provider could not listen: \(error)\n".utf8))
            exit(1)
        }
        let service = await gateway(upstream: upstream)
        await GatewayModel.shared.attach(service)
        guard let base = service.status.baseURL else {
            FileHandle.standardError.write(Data("the gateway did not start\n".utf8))
            exit(1)
        }

        let app = AppModel()
        var transcripts: [TranscriptModel] = []
        var workspaces: [WorkspaceID] = []
        for index in 0 ..< chats {
            let workspace = Workspace(
                repoID: RepoID(UUID().uuidString), name: "Load \(index)", branch: "load-\(index)",
                path: "/nonexistent-uplinkdev-load-probe-\(index)", baseBranch: "main"
            )
            workspaces.append(workspace.id)
            transcripts.append(TranscriptModel(
                session: Session(workspaceID: workspace.id, title: "Load \(index)"), workspace: workspace, app: app
            ))
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpMaximumConnectionsPerHost = 32
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration)
        let counters = Counters()

        try? await Task.sleep(for: .milliseconds(300))
        let baseline = footprint()
        let cpuBefore = processCPUSeconds()
        let mainBefore = ProbeHarness.mainThreadCPUSeconds()
        let revisionsBefore = GatewayModel.shared.revision
        let began = ContinuousClock.now

        let sampler = Task.detached {
            while !Task.isCancelled {
                let now = footprint()
                counters.peak.withLock { $0 = max($0, now) }
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        let beat = Task { @MainActor () -> [Duration] in
            var gaps: [Duration] = []
            var last = ContinuousClock.now
            let period = Duration.milliseconds(5)
            while !Task.isCancelled {
                try? await Task.sleep(for: period)
                let now = ContinuousClock.now
                gaps.append(max(now - last - period, .zero))
                last = now
            }
            return gaps
        }

        let traffic = workspaces.enumerated().map { index, workspace in
            let token = service.tokens.token(for: workspace)
            return Task.detached {
                while counters.streaming.withLock({ $0 }) {
                    guard let request = request(index: index, base: base, token: token) else { return }
                    do {
                        let (data, _) = try await session.data(for: request)
                        counters.requests.withLock { $0 += 1 }
                        counters.bytes.withLock { $0 += data.count }
                    } catch {
                        counters.failures.withLock { $0 += 1 }
                    }
                }
            }
        }

        let count = deltas
        let gap = deltaGap
        await withTaskGroup(of: Void.self) { group in
            for transcript in transcripts {
                group.addTask {
                    for index in 0 ..< count {
                        await transcript.acceptForProbe(.streamDelta(.text("tok\(index) ")))
                        try? await Task.sleep(for: gap)
                    }
                }
            }
        }
        counters.streaming.withLock { $0 = false }
        for task in traffic { await task.value }
        try? await Task.sleep(for: .milliseconds(400))

        let elapsed = ContinuousClock.now - began
        beat.cancel()
        let gaps = await beat.value.sorted()
        sampler.cancel()
        let expected = (0 ..< deltas).reduce(0) { $0 + "tok\($1) ".count }
        let complete = transcripts.allSatisfy { $0.streamingText.count == expected }
        let records = await service.telemetry.all()
        let p99 = gaps.isEmpty ? Duration.zero : gaps[min(gaps.count - 1, Int(Double(gaps.count) * 0.99))]

        let report = JSONValue.object([
            "probe": .string("load"),
            "configuration": .string(ProbeHarness.buildConfiguration),
            "loadAverage": .number(ProbeHarness.systemLoadAverage()),
            "chats": .integer(chats),
            "deltasPerChat": .integer(deltas),
            "deltasProcessed": .integer(deltas * chats),
            "transcriptsComplete": .bool(complete),
            "gatewayRequests": .integer(counters.requests.withLock { $0 }),
            "gatewayFailures": .integer(counters.failures.withLock { $0 }),
            "gatewayMegabytes": .number(Double(counters.bytes.withLock { $0 }) / 1_048_576),
            "gatewayEventsPerRequest": .integer(upstreamDeltas + 8),
            "telemetryRecordsKept": .integer(records.count),
            "wireInspectorRefreshes": .integer(GatewayModel.shared.revision - revisionsBefore),
            "wallSeconds": .number(milliseconds(elapsed) / 1_000),
            "processCpuSeconds": .number(processCPUSeconds() - cpuBefore),
            "mainThreadCpuSeconds": .number(ProbeHarness.mainThreadCPUSeconds() - mainBefore),
            "mainThreadGap": .object([
                "ticks": .integer(gaps.count),
                "worstMs": .number(milliseconds(gaps.last ?? .zero)),
                "p99Ms": .number(milliseconds(p99)),
            ]),
            "footprintMegabytes": .object([
                "baseline": .number(Double(baseline) / 1_048_576),
                "peak": .number(Double(counters.peak.withLock { $0 }) / 1_048_576),
                "end": .number(Double(footprint()) / 1_048_576),
            ]),
        ])
        service.stop()
        upstream.stop()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(report) else { exit(1) }
        let path = directory + "/load-probe.json"
        do {
            try data.write(to: URL(filePath: path))
        } catch {
            FileHandle.standardError.write(Data("\(path): \(error)\n".utf8))
            exit(1)
        }
        FileHandle.standardError.write(data + Data("\nload probe wrote \(path)\n".utf8))
        exit(complete ? 0 : 1)
    }
}
#endif
