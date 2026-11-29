import Foundation

extension WireInspectorRow {
    public static let healthLimit = 6

    public static func health(
        _ routes: [String: GatewayRouteStats], now: Date, timeZone: TimeZone = .current
    ) -> [String] {
        let noted = routes.filter { !$0.value.failures.isEmpty || $0.value.writesToolCallsAsText || $0.value.isCooling(at: now) }
        let ordered = noted.sorted { left, right in
            let leftCooling = left.value.isCooling(at: now)
            let rightCooling = right.value.isCooling(at: now)
            return leftCooling == rightCooling ? left.key < right.key : leftCooling
        }
        return ordered.prefix(healthLimit).map { label, stats in
            var parts: [String] = []
            if stats.isCooling(at: now), let until = stats.coolingUntil {
                parts.append("\(stats.coolingFor?.phrase ?? "failing") until \(GatewayRouteHealth.clock(until, timeZone: timeZone))")
            }
            var counts = ["\(stats.successes) answered"]
            for trouble in GatewayRouteTrouble.allCases where stats.failures(of: trouble) > 0 {
                counts.append("\(stats.failures(of: trouble)) \(trouble.phrase)")
            }
            parts.append(counts.joined(separator: ", "))
            if let wait = stats.firstByteSeconds { parts.append("first byte \(seconds(wait))") }
            if stats.writesToolCallsAsText { parts.append("tool calls written as text are repaired") }
            return "\(label): " + parts.joined(separator: " \u{00B7} ")
        }
    }
}
