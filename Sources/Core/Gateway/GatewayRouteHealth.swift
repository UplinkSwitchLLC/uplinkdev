import Foundation

public enum GatewayRouteTrouble: String, Sendable, Hashable, Codable, CaseIterable {
    case rateLimited
    case outOfCredit
    case overloaded
    case serverError
    case timeout
    case unreachable

    public var phrase: String {
        switch self {
        case .rateLimited: "rate limited"
        case .outOfCredit: "out of credit"
        case .overloaded: "overloaded"
        case .serverError: "failing"
        case .timeout: "timing out"
        case .unreachable: "unreachable"
        }
    }

    public init?(_ failure: GatewayUpstreamError, reached: Bool, body: Data? = nil) {
        let code = body.flatMap { GatewayJSON.parse($0)?["error"]?["code"]?.string } ?? ""
        let words = (failure.kind + " " + code + " " + failure.message).lowercased()
        let credit = ["insufficient_quota", "insufficient quota", "insufficient credit", "insufficient_credit",
                      "out of credit", "credit balance", "billing", "payment required"]
        if !reached {
            self = words.contains("timed out") || words.contains("timeout") ? .timeout : .unreachable
        } else if failure.status == 402 || credit.contains(where: words.contains) {
            self = .outOfCredit
        } else if failure.status == 429 {
            self = .rateLimited
        } else if failure.status == 529 || failure.status == 503 || words.contains("overloaded") {
            self = .overloaded
        } else if failure.status == 408 || failure.status == 504 {
            self = .timeout
        } else if (500 ... 599).contains(failure.status) {
            self = .serverError
        } else {
            return nil
        }
    }
}

public struct GatewayRouteStats: Sendable, Hashable, Codable {
    public var successes = 0
    public var failures: [String: Int] = [:]
    public var firstByteSeconds: Double?
    public var consecutiveFailures = 0
    public var coolingUntil: Date?
    public var coolingFor: GatewayRouteTrouble?
    public var lastFailure: String?
    public var notice: String?
    public var writesToolCallsAsText = false
    public var failureGeneration = 0

    public init() {}

    public func failures(of trouble: GatewayRouteTrouble) -> Int {
        failures[trouble.rawValue] ?? 0
    }

    public func isCooling(at now: Date) -> Bool {
        (coolingUntil ?? .distantPast) > now
    }
}

public actor GatewayRouteHealth {
    public static let settingKey = "gateway.routeHealth"
    public static let defaultPersistAfter = Duration.seconds(5)
    public static let repeatedFailures = 3
    public static let repeatedFailureCoolDown: TimeInterval = 60
    public static let outOfCreditCoolDown: TimeInterval = 15 * 60
    public static let longestCoolDown: TimeInterval = 60 * 60
    public static let forgets: @Sendable ([String: GatewayRouteStats]) async -> Void = { _ in }

    private var routes: [String: GatewayRouteStats]
    private let persist: @Sendable ([String: GatewayRouteStats]) async -> Void
    private let persistAfter: Duration
    private let timeZone: TimeZone
    private var unsaved = false
    private var saving: Task<Void, Never>?

    public init(
        routes: [String: GatewayRouteStats] = [:],
        timeZone: TimeZone = .current,
        persistAfter: Duration = GatewayRouteHealth.defaultPersistAfter,
        persist: @escaping @Sendable ([String: GatewayRouteStats]) async -> Void = GatewayRouteHealth.forgets
    ) {
        self.routes = routes
        self.timeZone = timeZone
        self.persistAfter = persistAfter
        self.persist = persist
    }

    public static func stored(in store: Store) async -> GatewayRouteHealth {
        let routes = decode(try? await store.setting(settingKey))
        return GatewayRouteHealth(routes: routes) { routes in
            try? await store.setSetting(settingKey, encode(routes))
        }
    }

    public static func decode(_ stored: String?) -> [String: GatewayRouteStats] {
        guard let data = stored?.data(using: .utf8) else { return [:] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([String: GatewayRouteStats].self, from: data)) ?? [:]
    }

    public static func encode(_ routes: [String: GatewayRouteStats]) -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(routes)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    public static func retryAfter(_ headers: GatewayHTTPHeaders, now: Date) -> TimeInterval? {
        if let milliseconds = headers["retry-after-ms"].flatMap(Double.init), milliseconds > 0 { return milliseconds / 1_000 }
        guard let value = headers["retry-after"]?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
        if let seconds = Double(value) { return seconds > 0 ? seconds : nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let date = formatter.date(from: value) else { return nil }
        let wait = date.timeIntervalSince(now)
        return wait > 0 ? wait : nil
    }

    public func generation(_ label: String) -> Int {
        routes[label]?.failureGeneration ?? 0
    }

    public func recordSuccess(_ label: String, firstByte: TimeInterval?, since generation: Int? = nil) {
        var stats = routes[label] ?? GatewayRouteStats()
        stats.successes += 1
        if generation.map({ stats.failureGeneration <= $0 }) ?? true {
            stats.consecutiveFailures = 0
            stats.coolingUntil = nil
            stats.coolingFor = nil
            stats.notice = nil
        }
        if let firstByte {
            stats.firstByteSeconds = stats.firstByteSeconds.map { $0 * 0.7 + firstByte * 0.3 } ?? firstByte
        }
        routes[label] = stats
        changed()
    }

    @discardableResult
    public func recordFailure(
        _ label: String, trouble: GatewayRouteTrouble, message: String, retryAfter: TimeInterval?, at now: Date
    ) -> String? {
        var stats = routes[label] ?? GatewayRouteStats()
        stats.failures[trouble.rawValue, default: 0] += 1
        stats.consecutiveFailures += 1
        stats.failureGeneration += 1
        stats.lastFailure = String(message.prefix(300))
        let wait: TimeInterval? = if let retryAfter {
            min(retryAfter, Self.longestCoolDown)
        } else if trouble == .outOfCredit {
            Self.outOfCreditCoolDown
        } else if stats.consecutiveFailures >= Self.repeatedFailures {
            Self.repeatedFailureCoolDown
        } else {
            nil
        }
        var notice: String?
        if let wait {
            let until = now.addingTimeInterval(wait)
            stats.coolingUntil = max(stats.coolingUntil ?? .distantPast, until)
            stats.coolingFor = trouble
            notice = "\(label) is \(trouble.phrase) until \(clock(stats.coolingUntil ?? until)); the gateway uses the next route meanwhile."
            stats.notice = notice
        }
        routes[label] = stats
        changed()
        return notice
    }

    public func order(_ targets: [GatewayResolvedTarget], at now: Date) -> (targets: [GatewayResolvedTarget], notes: [String]) {
        guard targets.count > 1 else { return (targets, []) }
        var healthy: [GatewayResolvedTarget] = []
        var cooling: [GatewayResolvedTarget] = []
        var notes: [String] = []
        for target in targets {
            guard let stats = routes[target.label], stats.isCooling(at: now), let until = stats.coolingUntil else {
                healthy.append(target)
                continue
            }
            cooling.append(target)
            notes.append("\(target.label) put after the healthy routes: \(stats.coolingFor?.phrase ?? "failing") until \(clock(until)).")
        }
        guard !healthy.isEmpty, !cooling.isEmpty else { return (targets, []) }
        return (healthy + cooling, notes)
    }

    public func writesToolCallsAsText(_ label: String) -> Bool {
        routes[label]?.writesToolCallsAsText ?? false
    }

    @discardableResult
    public func markWritesToolCallsAsText(_ label: String, _ writes: Bool = true) -> Bool {
        var stats = routes[label] ?? GatewayRouteStats()
        guard stats.writesToolCallsAsText != writes else { return false }
        stats.writesToolCallsAsText = writes
        routes[label] = stats
        changed()
        return true
    }

    public func snapshot() -> [String: GatewayRouteStats] {
        routes
    }

    public func clear() {
        routes = [:]
        changed()
    }

    public func flush() async {
        saving?.cancel()
        await save()
    }

    public var hasUnsavedChanges: Bool { unsaved }

    func clock(_ date: Date) -> String {
        Self.clock(date, timeZone: timeZone)
    }

    public nonisolated static func clock(_ date: Date, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.timeZone = timeZone
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }

    private func changed() {
        unsaved = true
        guard saving == nil else { return }
        let delay = persistAfter
        saving = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self.save()
        }
    }

    private func save() async {
        saving = nil
        guard unsaved else { return }
        unsaved = false
        await persist(routes)
    }
}
