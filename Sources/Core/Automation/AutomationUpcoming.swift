import Foundation

public enum AutomationUpcoming {
    public static let morningHour = 8

    public static func tonight(_ automations: [Automation], now: Date, calendar: Calendar = .current) -> [(Automation, Date)] {
        let morning = calendar.nextDate(
            after: now, matching: DateComponents(hour: morningHour, minute: 0), matchingPolicy: .nextTime
        ) ?? now.addingTimeInterval(12 * 3_600)
        return automations.compactMap { automation in
            guard automation.enabled, let next = automation.nextRunAt, next >= now, next <= morning else { return nil }
            return (automation, next)
        }
        .sorted { $0.1 < $1.1 }
    }
}
