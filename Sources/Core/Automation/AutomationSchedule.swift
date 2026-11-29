import Foundation

public struct AutomationWallTime: Sendable, Hashable, Codable {
    public var hour: Int
    public var minute: Int

    public init(hour: Int, minute: Int) {
        self.hour = min(max(hour, 0), 23)
        self.minute = min(max(minute, 0), 59)
    }

    public var text: String { String(format: "%02d:%02d", hour, minute) }

    public static func parse(_ raw: String) -> Result<AutomationWallTime, AutomationScheduleTrouble> {
        let parts = raw.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, let hour = Int(parts[0]), let minute = Int(parts[1]),
              (0...23).contains(hour), (0...59).contains(minute), parts[1].count == 2
        else { return .failure(.badTime(raw)) }
        return .success(AutomationWallTime(hour: hour, minute: minute))
    }
}

public enum AutomationSchedule: Sendable, Hashable, Codable {
    case hourly(minute: Int)
    case daily(AutomationWallTime)
    case weekdays(AutomationWallTime)
    case weekly(days: [Int], at: AutomationWallTime)
    case cron(AutomationCron)

    public static let dayNames = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
    public static let dayWords = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]
    static let monthNames = [
        "January", "February", "March", "April", "May", "June", "July", "August", "September", "October",
        "November", "December",
    ]

    public static func weekly(_ days: [Int], at time: AutomationWallTime) -> AutomationSchedule {
        .weekly(days: Array(Set(days.filter { (0...6).contains($0) })).sorted(), at: time)
    }

    public var times: AutomationTimes {
        switch self {
        case .hourly(let minute):
            AutomationTimes(minutes: [minute])
        case .daily(let time):
            AutomationTimes(minutes: [time.minute], hours: [time.hour])
        case .weekdays(let time):
            AutomationTimes(minutes: [time.minute], hours: [time.hour], daysOfWeek: Array(1...5), restrictsDayOfWeek: true)
        case let .weekly(days, time):
            AutomationTimes(minutes: [time.minute], hours: [time.hour], daysOfWeek: days, restrictsDayOfWeek: true)
        case .cron(let cron):
            cron.times
        }
    }

    public func next(after date: Date, in zone: TimeZone) -> Date? {
        times.next(after: date, in: zone)
    }

    public func upcoming(_ count: Int, after date: Date, in zone: TimeZone) -> [Date] {
        var found: [Date] = []
        var cursor = date
        while found.count < count, let next = next(after: cursor, in: zone) {
            found.append(next)
            cursor = next
        }
        return found
    }

    public var text: String {
        switch self {
        case .hourly(let minute): String(format: "hourly :%02d", minute)
        case .daily(let time): "daily \(time.text)"
        case .weekdays(let time): "weekdays \(time.text)"
        case let .weekly(days, time): "weekly \(days.map { Self.dayWords[$0] }.joined(separator: ",")) \(time.text)"
        case .cron(let cron): cron.text
        }
    }

    public static func parse(_ raw: String) -> Result<AutomationSchedule, AutomationScheduleTrouble> {
        let words = raw.split(whereSeparator: \.isWhitespace).map(String.init)
        guard let first = words.first?.lowercased() else { return .failure(.empty) }
        switch first {
        case "hourly":
            guard words.count == 2 else { return .failure(.badMinute(words.dropFirst().joined(separator: " "))) }
            let digits = words[1].hasPrefix(":") ? String(words[1].dropFirst()) : words[1]
            guard let minute = Int(digits), (0...59).contains(minute) else { return .failure(.badMinute(words[1])) }
            return .success(.hourly(minute: minute))
        case "daily", "weekdays":
            guard words.count == 2 else { return .failure(.badTime(words.dropFirst().joined(separator: " "))) }
            return AutomationWallTime.parse(words[1]).map { first == "daily" ? .daily($0) : .weekdays($0) }
        case "weekly":
            guard words.count == 3 else { return .failure(words.count < 3 ? .noDays : .badTime(words[3])) }
            var days: [Int] = []
            for word in words[1].lowercased().split(separator: ",").map(String.init) {
                guard let day = dayWords.firstIndex(of: String(word.prefix(3))), word.count >= 3 else {
                    return .failure(.unknownDay(word))
                }
                days.append(day)
            }
            guard !days.isEmpty else { return .failure(.noDays) }
            return AutomationWallTime.parse(words[2]).map { .weekly(days, at: $0) }
        default:
            return AutomationCron.parse(raw).map(AutomationSchedule.cron)
        }
    }

    public func description(in zoneIdentifier: String) -> String {
        "\(summary), \(zoneIdentifier)"
    }

    public var summary: String {
        switch self {
        case .hourly(let minute): String(format: "Every hour at :%02d", minute)
        case .daily(let time): "Daily at \(time.text)"
        case .weekdays(let time): "Weekdays at \(time.text)"
        case let .weekly(days, time): "Weekly on \(Self.spoken(days.map { Self.dayNames[$0] })) at \(time.text)"
        case .cron(let cron): Self.summary(of: cron.times)
        }
    }

    static func summary(of times: AutomationTimes) -> String {
        let everyMinute = times.minutes.count == 60
        let everyHour = times.hours.count == 24
        var line: String
        switch (times.minutes.count, times.hours.count) {
        case _ where everyMinute && everyHour:
            line = "Every minute"
        case (1, _) where everyHour:
            line = String(format: "Every hour at :%02d", times.minutes[0])
        case (1, 1):
            line = "At " + AutomationWallTime(hour: times.hours[0], minute: times.minutes[0]).text
        case _ where everyHour:
            line = "At minutes \(spoken(times.minutes)) of every hour"
        case _ where everyMinute:
            line = "Every minute of hours \(spoken(times.hours))"
        default:
            let minutes = times.minutes.count == 1 ? "minute \(times.minutes[0])" : "minutes \(spoken(times.minutes))"
            let hours = times.hours.count == 1 ? "hour \(times.hours[0])" : "hours \(spoken(times.hours))"
            line = "At \(minutes) past \(hours)"
        }
        let days = spoken(times.daysOfMonth)
        let weekdays = spoken(times.daysOfWeek.map { dayNames[$0] })
        switch (times.restrictsDayOfMonth, times.restrictsDayOfWeek) {
        case (true, true): line += ", on day \(days) of the month or on \(weekdays)"
        case (true, false): line += ", on day \(days) of the month"
        case (false, true): line += ", on \(weekdays)"
        case (false, false): break
        }
        if times.months.count < 12 { line += ", in \(spoken(times.months.map { monthNames[$0 - 1] }))" }
        return line
    }

    static func spoken(_ numbers: [Int]) -> String {
        guard numbers.count > 2, let first = numbers.first, let last = numbers.last, last - first == numbers.count - 1 else {
            return spoken(numbers.map(String.init))
        }
        return "\(first) to \(last)"
    }

    static func spoken(_ words: [String]) -> String {
        guard words.count > 1, let last = words.last else { return words.first ?? "" }
        if words.count == 7, words.first == dayNames[0] { return "every day" }
        if words == Array(dayNames[1...5]) { return "Monday to Friday" }
        return words.dropLast().joined(separator: ", ") + " and " + last
    }
}
