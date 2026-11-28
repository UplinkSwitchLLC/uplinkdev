import Foundation

public struct GatewayBudgetLedger: Codable, Sendable, Equatable {
    public static let settingKey = "gateway.spend"
    public static let ownerKey = "owner"
    public static let keptDays = 35

    public var days: [String: [String: Double]]

    public init(days: [String: [String: Double]] = [:]) {
        self.days = days
    }

    public static func day(of date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    public func spent(by key: String, on day: String) -> Double {
        days[day]?[key] ?? 0
    }

    public func spent(on day: String) -> Double {
        days[day]?.values.reduce(0, +) ?? 0
    }

    public mutating func add(_ cost: Double, to key: String, on day: String) {
        guard cost > 0 else { return }
        days[day, default: [:]][key, default: 0] += cost
        let kept = days.keys.sorted().suffix(Self.keptDays)
        if kept.count < days.count { days = days.filter { kept.contains($0.key) } }
    }

    public static func decode(_ raw: String?) -> GatewayBudgetLedger {
        guard let raw, let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(GatewayBudgetLedger.self, from: data)
        else { return GatewayBudgetLedger() }
        return decoded
    }

    public func encoded() -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}

public enum GatewayBudgetVerdict: Equatable, Sendable {
    case allowed
    case workspaceExhausted(spent: Double, limit: Double)
    case globalExhausted(spent: Double, limit: Double)

    public var isAllowed: Bool { self == .allowed }

    public var sentence: String {
        switch self {
        case .allowed:
            ""
        case .workspaceExhausted(let spent, let limit):
            "This workspace has spent \(GatewayBudget.dollars(spent)) through the gateway today, and its daily "
                + "budget is \(GatewayBudget.dollars(limit)). Raise it in Settings, Providers & Gateway."
        case .globalExhausted(let spent, let limit):
            "The gateway has spent \(GatewayBudget.dollars(spent)) today across every workspace, and the daily "
                + "budget is \(GatewayBudget.dollars(limit)). Raise it in Settings, Providers & Gateway."
        }
    }
}

public enum GatewayBudget {
    public static func verdict(
        for caller: GatewayCaller,
        limits: GatewayBudgetLimits,
        ledger: GatewayBudgetLedger,
        day: String
    ) -> GatewayBudgetVerdict {
        if let limit = limits.globalDaily, limit > 0 {
            let spent = ledger.spent(on: day)
            if spent >= limit { return .globalExhausted(spent: spent, limit: limit) }
        }
        if case .workspace = caller, let limit = limits.workspaceDaily, limit > 0 {
            let spent = ledger.spent(by: caller.ledgerKey, on: day)
            if spent >= limit { return .workspaceExhausted(spent: spent, limit: limit) }
        }
        return .allowed
    }

    public static func dollars(_ value: Double) -> String {
        if value != 0, abs(value) < 0.01 { return String(format: "$%.4f", value) }
        return String(format: "$%.2f", value)
    }
}
