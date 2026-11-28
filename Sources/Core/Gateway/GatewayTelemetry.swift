import Foundation

public struct GatewayHop: Sendable, Hashable {
    public var provider: GatewayProviderID
    public var model: String
    public var host: String
    public var status: Int
    public var reason: String

    public init(provider: GatewayProviderID, model: String, host: String, status: Int, reason: String) {
        self.provider = provider
        self.model = model
        self.host = host
        self.status = status
        self.reason = reason
    }
}

public struct GatewayRequestRecord: Sendable, Hashable, Identifiable {
    public let id: GatewayRequestID
    public var caller: GatewayCaller
    public var startedAt: Date
    public var clientWire: GatewayWireProtocol
    public var path: String
    public var requestedModel: String
    public var alias: String?
    public var provider: GatewayProviderID?
    public var upstreamModel: String?
    public var upstreamHost: String?
    public var upstreamWire: GatewayWireProtocol?
    public var isStreaming: Bool
    public var status: Int?
    public var hops: [GatewayHop]
    public var firstTokenAfter: TimeInterval?
    public var duration: TimeInterval?
    public var usage: GatewayUsage
    public var cost: Double?
    public var notes: [String]
    public var failure: String?
    public var requestBody: Data?
    public var responseBody: Data?

    public init(
        id: GatewayRequestID = .new(),
        caller: GatewayCaller,
        startedAt: Date = Date(),
        clientWire: GatewayWireProtocol,
        path: String,
        requestedModel: String,
        isStreaming: Bool
    ) {
        self.id = id
        self.caller = caller
        self.startedAt = startedAt
        self.clientWire = clientWire
        self.path = path
        self.requestedModel = requestedModel
        self.isStreaming = isStreaming
        self.hops = []
        self.usage = GatewayUsage()
        self.notes = []
    }

    public var isFinished: Bool { duration != nil }

    public var isFailure: Bool { (status ?? 200) >= 400 || failure != nil }

    public var wasTranslated: Bool {
        guard let upstreamWire else { return false }
        return upstreamWire != clientWire
    }

    public var failedOver: Bool { !hops.isEmpty }

    public var tokensPerSecond: Double? {
        guard let duration, usage.output > 0 else { return nil }
        let generating = duration - (firstTokenAfter ?? 0)
        guard generating > 0.001 else { return nil }
        return Double(usage.output) / generating
    }

    public var cacheHitRate: Double? { usage.cacheHitRate }
}

public struct GatewayTraffic: Sendable, Hashable {
    public var requests: Int
    public var failures: Int
    public var usage: GatewayUsage
    public var cost: Double
    public var unpricedRequests: Int
    public var meanFirstToken: TimeInterval?

    public init(_ records: [GatewayRequestRecord]) {
        requests = records.count
        failures = records.count(where: \.isFailure)
        var total = GatewayUsage()
        var spent = 0.0
        var unpriced = 0
        var waits: [TimeInterval] = []
        for record in records {
            total.freshInput += record.usage.freshInput
            total.cacheRead += record.usage.cacheRead
            total.cacheWrite += record.usage.cacheWrite
            total.output += record.usage.output
            total.reasoning += record.usage.reasoning
            if let cost = record.cost {
                spent += cost
            } else if record.isFinished, !record.usage.isEmpty {
                unpriced += 1
            }
            if let wait = record.firstTokenAfter { waits.append(wait) }
        }
        usage = total
        cost = spent
        unpricedRequests = unpriced
        meanFirstToken = waits.isEmpty ? nil : waits.reduce(0, +) / Double(waits.count)
    }

    public var cacheHitRate: Double? { usage.cacheHitRate }
}

public actor GatewayTelemetry {
    public static let bodyLimit = 2 * 1024 * 1024

    private var records: [GatewayRequestRecord] = []
    private var limit: Int
    private var capturesBodies: Bool
    private let changes = EventFanout<GatewayRequestID>()

    public init(limit: Int = GatewayConfiguration.defaultCaptureLimit, capturesBodies: Bool = false) {
        self.limit = max(limit, 1)
        self.capturesBodies = capturesBodies
    }

    public func configure(limit: Int, capturesBodies: Bool) {
        self.limit = max(limit, 1)
        self.capturesBodies = capturesBodies
        trim()
        if !capturesBodies {
            for index in records.indices {
                records[index].requestBody = nil
                records[index].responseBody = nil
            }
        }
    }

    public var isCapturing: Bool { capturesBodies }

    public nonisolated func updates() -> AsyncStream<GatewayRequestID> {
        changes.stream(bufferingPolicy: .bufferingNewest(1))
    }

    public func begin(_ record: GatewayRequestRecord, body: Data?) {
        var record = record
        record.requestBody = capturesBodies ? body.map(Self.capped) : nil
        records.append(record)
        trim()
        changes.yield(record.id)
    }

    public func update(_ id: GatewayRequestID, _ change: @Sendable (inout GatewayRequestRecord) -> Void) {
        guard let index = records.lastIndex(where: { $0.id == id }) else { return }
        change(&records[index])
        if !capturesBodies {
            records[index].requestBody = nil
            records[index].responseBody = nil
        } else if let body = records[index].responseBody, body.count > Self.bodyLimit {
            records[index].responseBody = Self.capped(body)
        }
        changes.yield(id)
    }

    public func record(_ id: GatewayRequestID) -> GatewayRequestRecord? {
        records.last { $0.id == id }
    }

    public func all() -> [GatewayRequestRecord] {
        records
    }

    public func records(for workspace: WorkspaceID) -> [GatewayRequestRecord] {
        records.filter { $0.caller == .workspace(workspace) }
    }

    public func hasTraffic(for workspace: WorkspaceID) -> Bool {
        records.contains { $0.caller == .workspace(workspace) }
    }

    public func clear(workspace: WorkspaceID? = nil) {
        if let workspace {
            records.removeAll { $0.caller == .workspace(workspace) }
        } else {
            records.removeAll()
        }
        changes.yield(GatewayRequestID(""))
    }

    private func trim() {
        if records.count > limit { records.removeFirst(records.count - limit) }
    }

    static func capped(_ body: Data) -> Data {
        guard body.count > bodyLimit else { return body }
        return body.prefix(bodyLimit) + Data("\n[cut by the wire inspector at \(bodyLimit) bytes of \(body.count)]".utf8)
    }
}
