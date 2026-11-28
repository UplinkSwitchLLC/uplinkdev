import Foundation
import Synchronization
import Testing
@testable import Core

private let soak = ProcessInfo.processInfo.environment["UD_GATEWAY_SOAK"] == "1"

@Suite("Gateway under load, eight workspaces streaming at once", .tags(.agentProtocol), .serialized)
struct GatewayLoadTests {
    private static let workspaces = 8

    private struct Lane: Sendable {
        let index: Int
        let path: LoadPath
        let script: LoadScript

        var workspace: WorkspaceID { WorkspaceID("load-w\(index)") }
    }

    private static func lanes(deltas: Int) -> [Lane] {
        (0 ..< workspaces).map { index in
            Lane(index: index, path: LoadPath.allCases[index % LoadPath.allCases.count],
                 script: LoadScript(workspace: index, deltas: deltas))
        }
    }

    private static func wire(of path: String) -> GatewayWireProtocol {
        path.hasSuffix("/messages") ? .anthropicMessages : .openAIChat
    }

    private static func index(of model: String) -> Int {
        Int(model.drop { !$0.isNumber }) ?? 0
    }

    private final class Sampler: Sendable {
        private let peak = Mutex(0)

        func start() -> Task<Void, Never> {
            Task.detached { [self] in
                while !Task.isCancelled {
                    let now = ProcessGauge.footprint()
                    peak.withLock { $0 = max($0, now) }
                    try? await Task.sleep(for: .milliseconds(20))
                }
            }
        }

        var highest: Int { peak.withLock { $0 } }
    }

    @Test("eight workspaces stream at once through both paths: every event arrives in order, nothing crosses, nothing is kept")
    func eightWorkspacesStreamTogether() async throws {
        let deltas = soak ? 20_000 : 1_500
        let batches = soak ? 6 : 3
        let lanes = Self.lanes(deltas: deltas)
        var scripted: [String: Data] = [:]
        for lane in lanes {
            for wire in [GatewayWireProtocol.openAIChat, .anthropicMessages] {
                scripted["\(wire.rawValue)/\(lane.script.model)"] = lane.script.encoded(as: wire)
            }
        }
        let replies = scripted
        let upstream = try await LoadUpstream.start { path, model in
            .bytes(replies["\(Self.wire(of: path).rawValue)/\(model)"] ?? Data())
        }
        defer { upstream.stop() }
        let transport = URLSessionUpstream()
        defer { transport.invalidate() }
        let ring = 16
        let service = await LoadGateway.service(upstream: upstream, transport: transport, captureLimit: ring, capturesBodies: true)
        defer { service.stop() }

        let sampler = Sampler()
        let sampling = sampler.start()
        let beat = MainActorBeat.start()
        await ProcessGauge.settle()
        let baseline = ProcessGauge.footprint()
        let cpuBefore = ProcessGauge.cpuSeconds()
        let began = ContinuousClock.now
        var after: [Int] = []
        var bytes = 0

        for _ in 0 ..< batches {
            let answers = try await withThrowingTaskGroup(of: (Int, GatewayReply).self) { group in
                for lane in lanes {
                    group.addTask {
                        let reply = try await LoadClient.send(
                            service, path: lane.path.endpoint, token: service.tokens.token(for: lane.workspace),
                            body: lane.path.body(model: lane.script.model)
                        )
                        return (lane.index, reply)
                    }
                }
                var out: [Int: GatewayReply] = [:]
                for try await (index, reply) in group { out[index] = reply }
                return out
            }
            for lane in lanes {
                let reply = try #require(answers[lane.index])
                bytes += reply.body.count
                #expect(reply.status == 200)
                if lane.path.isPassThrough {
                    #expect(reply.body == replies["\(lane.path.upstreamWire.rawValue)/\(lane.script.model)"])
                }
                let decoded = LoadDecoded(reply.body, wire: lane.path.clientWire)
                #expect(decoded.textDeltas == lane.script.deltas, "\(lane.path) w\(lane.index)")
                #expect(decoded.text == lane.script.text, "\(lane.path) w\(lane.index)")
                #expect(decoded.thinking == lane.script.thinking, "\(lane.path) w\(lane.index)")
                #expect(decoded.call?.arguments == lane.script.arguments, "\(lane.path) w\(lane.index)")
                #expect(decoded.response.usage == lane.script.usage, "\(lane.path) w\(lane.index)")
            }
            await ProcessGauge.settle()
            after.append(ProcessGauge.footprint())
        }

        let elapsed = ContinuousClock.now - began
        let cpu = ProcessGauge.cpuSeconds() - cpuBefore
        beat.cancel()
        let heartbeat = await beat.value
        sampling.cancel()

        let kept = await service.telemetry.all()
        #expect(kept.count == ring)
        for record in kept {
            #expect(record.isFinished)
            #expect(record.status == 200)
            let owner = try #require(lanes.first { .workspace($0.workspace) == record.caller })
            #expect(record.usage == owner.script.usage)
            #expect((record.requestBody?.count ?? 0) <= GatewayTelemetry.bodyLimit + 128)
            #expect((record.responseBody?.count ?? 0) <= GatewayTelemetry.bodyLimit + 128)
        }
        #expect(await service.spend.heldRequests == 0)
        let ledger = await service.spend.snapshot()
        #expect(ledger.days.count == 1)
        #expect(ledger.days.values.first?.count == Self.workspaces)
        #expect(service.pins.count == 0)
        #expect(await waitUntilTrue { transport.inFlight == 0 })
        #expect(upstream.log.count == Self.workspaces * batches)
        #expect(upstream.log.allSatisfy { $0.finished && !$0.cancelled })

        let first = after.first ?? baseline
        let last = after.last ?? baseline
        let leak = last - first
        let peak = sampler.highest - baseline
        let events = Self.workspaces * batches * (deltas + deltas / 10 + 40)
        print("""
            gateway-load: \(Self.workspaces) workspaces x \(batches) batches, \(deltas) text deltas each, \
            \(events) events, \(ProcessGauge.megabytes(bytes)) to clients in \(elapsed), cpu \(String(format: "%.2f", cpu)) s; \
            footprint baseline \(ProcessGauge.megabytes(baseline)), peak \(ProcessGauge.change(peak)), \
            after each batch \(after.map { ProcessGauge.change($0 - baseline) }.joined(separator: " ")), \
            growth after the first batch \(ProcessGauge.change(leak)); \
            main actor \(heartbeat.ticks) ticks, worst gap \(heartbeat.worst), p99 \(heartbeat.percentile99)
            """)
        #expect(heartbeat.ticks > 10)
        #expect(heartbeat.worst < (soak ? .milliseconds(100) : .milliseconds(500)))
        if soak {
            #expect(leak < 64 * 1_048_576)
            #expect(peak < 768 * 1_048_576)
        }
    }

    @Test("a client that stops reading holds the provider back instead of the gateway buffering the whole answer")
    func slowReaderAppliesBackpressure() async throws {
        let chunk = 1_048_576
        let times = 40
        let endless = LoadScript.endless(.openAIChat, model: "big", chunk: chunk)
        let upstream = try await LoadUpstream.start { _, _ in
            .repeating(head: endless.head, body: endless.body, times: times, pause: .zero)
        }
        defer { upstream.stop() }
        let transport = URLSessionUpstream()
        defer { transport.invalidate() }
        let service = await LoadGateway.service(upstream: upstream, transport: transport)
        defer { service.stop() }
        let total = endless.head.count + endless.body.count * times

        await ProcessGauge.settle()
        let baseline = ProcessGauge.footprint()
        let client = try await RawGatewayClient.connect(port: try #require(service.status.port))
        defer { client.close() }
        try await client.post(
            "/v1/chat/completions", token: "udgw-owner",
            body: #"{"model":"chat/big","stream":true,"messages":[{"role":"user","content":"go"}]}"#
        )
        var received = (await client.receive())?.count ?? 0
        try await Task.sleep(for: .seconds(2))
        let stalledAt = upstream.log.first?.sent ?? 0
        let held = ProcessGauge.footprint() - baseline
        print("gateway-backpressure: provider wrote \(ProcessGauge.megabytes(stalledAt)) of \(ProcessGauge.megabytes(total)) "
            + "while the client read nothing; footprint \(ProcessGauge.change(held))")
        #expect(stalledAt < total / 3)
        if soak { #expect(held < total / 3) }

        var tail = Data()
        while true {
            guard let data = await client.receive() else { break }
            received += data.count
            tail = (tail + data).suffix(5)
            if received >= total, tail == Data("0\r\n\r\n".utf8) { break }
        }
        #expect(received >= total)
        #expect(await waitUntilTrue { upstream.log.first?.finished == true })
        #expect(upstream.log.first?.cancelled == false)
        #expect(upstream.log.first?.sent == total)
        #expect(await waitUntilTrue { await service.telemetry.all().first?.isFinished == true })
        #expect(await service.telemetry.all().first?.status == 200)
    }

    @Test("a client that hangs up mid stream cancels the provider's request and lets go of everything, on every path")
    func disconnectCancelsUpstream() async throws {
        let lanes = Self.lanes(deltas: 0)
        let upstream = try await LoadUpstream.start { path, model in
            let endless = LoadScript.endless(Self.wire(of: path), model: model, chunk: 2_048)
            return .repeating(head: endless.head, body: endless.body, times: 1_000_000, pause: .milliseconds(2))
        }
        defer { upstream.stop() }
        let transport = URLSessionUpstream()
        defer { transport.invalidate() }
        let service = await LoadGateway.service(upstream: upstream, transport: transport)
        defer { service.stop() }
        let port = try #require(service.status.port)

        try await withThrowingTaskGroup(of: Void.self) { group in
            for lane in lanes {
                group.addTask {
                    let client = try await RawGatewayClient.connect(port: port)
                    try await client.post(
                        lane.path.endpoint, token: service.tokens.token(for: lane.workspace),
                        body: lane.path.body(model: lane.script.model)
                    )
                    var received = 0
                    while received < 16_384, let data = await client.receive() { received += data.count }
                    client.close()
                }
            }
            try await group.waitForAll()
        }

        #expect(await waitUntilTrue { upstream.log.count == Self.workspaces && upstream.log.allSatisfy { $0.finished } })
        #expect(upstream.log.allSatisfy { $0.cancelled })
        #expect(await waitUntilTrue { transport.inFlight == 0 })
        #expect(await waitUntilTrue { service.openConnections == 0 })
        #expect(await waitUntilTrue { await service.spend.heldRequests == 0 })
        #expect(await waitUntilTrue { await service.telemetry.all().allSatisfy { $0.isFinished } })
        let records = await service.telemetry.all()
        #expect(records.count == Self.workspaces)
        for record in records {
            #expect(record.failure != nil, "\(record.path) \(record.upstreamWire.map(\.rawValue) ?? "")")
            #expect(record.isFailure)
        }
    }

    @Test("a watcher that falls behind the wire inspector is woken once for everything it missed, not once per change")
    func telemetryUpdatesCoalesce() async throws {
        let telemetry = GatewayTelemetry(limit: 50)
        let updates = telemetry.updates()
        for index in 0 ..< 1_000 {
            await telemetry.begin(GatewayRequestRecord(
                id: GatewayRequestID("r\(index)"), caller: .owner, clientWire: .openAIChat, path: "/v1/chat/completions",
                requestedModel: "m", isStreaming: true
            ), body: nil)
        }
        let seen = Mutex<[GatewayRequestID]>([])
        let watcher = Task {
            for await id in updates { seen.withLock { $0.append(id) } }
        }
        #expect(await waitUntilTrue { !seen.withLock { $0.isEmpty } })
        try await Task.sleep(for: .milliseconds(200))
        #expect(seen.withLock { $0 } == [GatewayRequestID("r999")])
        await telemetry.update(GatewayRequestID("r999")) { $0.status = 200 }
        #expect(await waitUntilTrue { seen.withLock { $0.count } == 2 })
        watcher.cancel()
    }

    @Test("an upstream body pauses the provider past its high water mark and resumes it once drained below the low one")
    func upstreamBodyHoldsTheProviderBack() async throws {
        let pauses = Mutex(0)
        let resumes = Mutex(0)
        let body = GatewayUpstreamBody(
            highWater: 4_000, lowWater: 1_000,
            pause: { pauses.withLock { $0 += 1 } }, resume: { resumes.withLock { $0 += 1 } }, cancel: {}
        )
        for _ in 0 ..< 10 { body.push(Data(repeating: 0x61, count: 1_000)) }
        #expect(pauses.withLock { $0 } == 1)
        #expect(body.isPaused)
        #expect(body.bufferedBytes == 10_000)
        var read = 0
        for _ in 0 ..< 8 { read += try #require(try await body.next()).count }
        #expect(resumes.withLock { $0 } == 0)
        read += try #require(try await body.next()).count
        #expect(resumes.withLock { $0 } == 1)
        #expect(body.isPaused == false)
        body.push(Data(repeating: 0x62, count: 500))
        body.end()
        read += try #require(try await body.next()).count
        read += try #require(try await body.next()).count
        #expect(try await body.next() == nil)
        #expect(read == 10_500)
        #expect(pauses.withLock { $0 } == 1)
    }

    @Test("a reader that is cancelled while waiting cancels the provider and ends the body")
    func cancelledReaderCancelsTheProvider() async throws {
        let cancelled = CancelFlag()
        let body = GatewayUpstreamBody(pause: {}, resume: {}, cancel: { cancelled.set() })
        let reader = Task { try await body.next() }
        try await Task.sleep(for: .milliseconds(50))
        reader.cancel()
        #expect(try await reader.value == nil)
        #expect(cancelled.isSet)
        body.push(Data("late".utf8))
        #expect(body.bufferedBytes == 0)
    }

    @Test("an event fanout still hands every subscriber every event unless it asks for less")
    func fanoutKeepsEveryEventByDefault() async {
        let fanout = EventFanout<Int>()
        let all = fanout.stream()
        let newest = fanout.stream(bufferingPolicy: .bufferingNewest(1))
        for value in 0 ..< 500 { fanout.yield(value) }
        fanout.finish()
        var every: [Int] = []
        for await value in all { every.append(value) }
        var last: [Int] = []
        for await value in newest { last.append(value) }
        #expect(every == Array(0 ..< 500))
        #expect(last == [499])
    }

    @Test(
        "the inspector's pretty print of a body at the display limit (soak only, prints its cost)",
        .enabled(if: soak)
    )
    func prettyPrintCost() {
        let item = #"{"role":"user","content":[{"type":"text","text":"some words for the model to read"}]}"#
        var body = #"{"model":"m","messages":["#
        while body.utf8.count < WireInspectorRow.displayLimit - 200 { body += item + "," }
        body += item + "]}"
        let data = Data(body.utf8)
        let clock = ContinuousClock()
        var shown = ""
        let spent = clock.measure {
            for _ in 0 ..< 10 { shown = WireInspectorRow.pretty(data) }
        }
        print("gateway-inspector: pretty print of \(ProcessGauge.megabytes(data.count)) takes \(spent / 10) per call")
        #expect(!shown.isEmpty)
    }

    private func waitUntilTrue(_ condition: @Sendable () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(15)
        while ContinuousClock.now < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return await condition()
    }
}
