import Foundation

public struct WireInspectorRow: Sendable, Hashable, Identifiable {
    public enum Standing: Sendable, Hashable {
        case running
        case succeeded
        case failed
    }

    public let id: GatewayRequestID
    public var standing: Standing
    public var title: String
    public var route: String
    public var status: String
    public var timing: String
    public var tokens: String
    public var cache: String
    public var cost: String
    public var detail: [String]

    public init(_ record: GatewayRequestRecord) {
        id = record.id
        standing = !record.isFinished ? .running : (record.isFailure ? .failed : .succeeded)
        title = record.alias ?? record.requestedModel
        let upstream = record.provider.map { "\($0.rawValue)/\(record.upstreamModel ?? "")" }
        route = [upstream, record.upstreamHost].compactMap { $0 }.joined(separator: " \u{00B7} ")
        status = record.status.map(String.init) ?? "\u{2026}"
        timing = Self.timing(of: record)
        tokens = record.usage.isEmpty ? "" : Self.tokens(of: record)
        cache = record.cacheHitRate.map(Self.percent) ?? ""
        cost = record.cost.map(GatewayBudget.dollars) ?? (record.isFinished && !record.usage.isEmpty ? "unpriced" : "")
        detail = Self.detail(of: record)
    }

    public static func rows(_ records: [GatewayRequestRecord]) -> [WireInspectorRow] {
        records.reversed().map(WireInspectorRow.init)
    }

    public static func percent(_ fraction: Double) -> String {
        "\(Int((fraction * 100).rounded()))%"
    }

    public static func seconds(_ value: TimeInterval) -> String {
        value < 1 ? "\(Int((value * 1_000).rounded())) ms" : String(format: "%.1f s", value)
    }

    public static func count(_ tokens: Int) -> String {
        switch tokens {
        case ..<1_000: "\(tokens)"
        case ..<1_000_000: String(format: "%.1fk", Double(tokens) / 1_000)
        default: String(format: "%.2fM", Double(tokens) / 1_000_000)
        }
    }

    private static func timing(of record: GatewayRequestRecord) -> String {
        var parts: [String] = []
        if let wait = record.firstTokenAfter { parts.append("first token \(seconds(wait))") }
        if let duration = record.duration { parts.append("total \(seconds(duration))") }
        if let rate = record.tokensPerSecond { parts.append("\(Int(rate.rounded())) tok/s") }
        return parts.joined(separator: " \u{00B7} ")
    }

    private static func tokens(of record: GatewayRequestRecord) -> String {
        "\(count(record.usage.inputTokens)) in \u{00B7} \(count(record.usage.output)) out"
    }

    private static func detail(of record: GatewayRequestRecord) -> [String] {
        var lines: [String] = []
        if let failure = record.failure { lines.append(failure) }
        for hop in record.hops {
            lines.append("Tried \(hop.provider.rawValue)/\(hop.model) at \(hop.host) first: \(hop.status), \(hop.reason)")
        }
        if record.wasTranslated, let upstream = record.upstreamWire {
            lines.append("Translated from \(record.clientWire.label) to \(upstream.label).")
        }
        lines += record.notes
        return lines
    }

    public static func summary(_ traffic: GatewayTraffic) -> String {
        guard traffic.requests > 0 else { return "No requests yet." }
        var parts = ["\(traffic.requests) " + (traffic.requests == 1 ? "request" : "requests")]
        if traffic.failures > 0 { parts.append("\(traffic.failures) failed") }
        if let rate = traffic.cacheHitRate { parts.append("cache \(percent(rate))") }
        if let wait = traffic.meanFirstToken { parts.append("first token \(seconds(wait))") }
        parts.append(GatewayBudget.dollars(traffic.cost) + (traffic.unpricedRequests > 0 ? " plus unpriced" : ""))
        return parts.joined(separator: " \u{00B7} ")
    }

    public static let displayLimit = 256 * 1024

    public static func pretty(_ body: Data?, limit: Int = WireInspectorRow.displayLimit) -> String {
        guard let body, !body.isEmpty else { return "" }
        guard body.count <= limit else {
            return String(decoding: body.prefix(limit), as: UTF8.self)
                + "\n[\(count(body.count - limit)) more bytes not shown. Copy takes what is shown.]"
        }
        guard let json = GatewayJSON.parse(body) else { return String(decoding: body, as: UTF8.self) }
        return indented(json, depth: 0)
    }

    private static func indented(_ value: GatewayJSON, depth: Int) -> String {
        let pad = String(repeating: "  ", count: depth + 1)
        let close = String(repeating: "  ", count: depth)
        switch value {
        case .array(let items) where !items.isEmpty:
            return "[\n" + items.map { pad + indented($0, depth: depth + 1) }.joined(separator: ",\n") + "\n\(close)]"
        case .object(let fields) where !fields.isEmpty:
            return "{\n" + fields.map { field in
                pad + GatewayJSON.string(field.key).text + ": " + indented(field.value, depth: depth + 1)
            }.joined(separator: ",\n") + "\n\(close)}"
        default:
            return value.text
        }
    }
}
