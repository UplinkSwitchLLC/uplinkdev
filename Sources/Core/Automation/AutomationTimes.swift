import Foundation

public struct AutomationTimes: Sendable, Hashable {
    static let searchDays = 366 * 8

    public var minutes: [Int]
    public var hours: [Int]
    public var daysOfMonth: [Int]
    public var months: [Int]
    public var daysOfWeek: [Int]
    public var restrictsDayOfMonth: Bool
    public var restrictsDayOfWeek: Bool

    public init(
        minutes: [Int], hours: [Int] = Array(0...23), daysOfMonth: [Int] = Array(1...31), months: [Int] = Array(1...12),
        daysOfWeek: [Int] = Array(0...6), restrictsDayOfMonth: Bool = false, restrictsDayOfWeek: Bool = false
    ) {
        self.minutes = Array(Set(minutes)).sorted()
        self.hours = Array(Set(hours)).sorted()
        self.daysOfMonth = Array(Set(daysOfMonth)).sorted()
        self.months = Array(Set(months)).sorted()
        self.daysOfWeek = Array(Set(daysOfWeek)).sorted()
        self.restrictsDayOfMonth = restrictsDayOfMonth
        self.restrictsDayOfWeek = restrictsDayOfWeek
    }

    public func matches(day: Int, month: Int, weekday: Int) -> Bool {
        guard months.contains(month) else { return false }
        switch (restrictsDayOfMonth, restrictsDayOfWeek) {
        case (true, true): return daysOfMonth.contains(day) || daysOfWeek.contains(weekday)
        case (true, false): return daysOfMonth.contains(day)
        case (false, true): return daysOfWeek.contains(weekday)
        case (false, false): return true
        }
    }

    public func next(after date: Date, in zone: TimeZone) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let start = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        var day = calendar.startOfDay(for: date)
        var isFirst = true
        for _ in 0..<Self.searchDays {
            let parts = calendar.dateComponents([.year, .month, .day, .weekday], from: day)
            if let year = parts.year, let month = parts.month, let dayNumber = parts.day, let weekday = parts.weekday,
               matches(day: dayNumber, month: month, weekday: weekday - 1) {
                for hour in hours where !isFirst || hour >= (start.hour ?? 0) {
                    for minute in minutes where !isFirst || hour > (start.hour ?? 0) || minute >= (start.minute ?? 0) {
                        let wall = DateComponents(year: year, month: month, day: dayNumber, hour: hour, minute: minute)
                        if let instant = Self.instant(of: wall, in: calendar), instant > date { return instant }
                    }
                }
            }
            isFirst = false
            guard let following = calendar.date(byAdding: .day, value: 1, to: day) else { return nil }
            day = calendar.startOfDay(for: following)
        }
        return nil
    }

    static func instant(of wall: DateComponents, in calendar: Calendar) -> Date? {
        guard let found = calendar.date(from: wall) else { return nil }
        let fields: Set<Calendar.Component> = [.day, .hour, .minute]
        let read = calendar.dateComponents(fields, from: found)
        guard read.day == wall.day, read.hour == wall.hour, read.minute == wall.minute else {
            return calendar.timeZone.nextDaylightSavingTimeTransition(after: found.addingTimeInterval(-4 * 3_600)) ?? found
        }
        for step in [3_600.0, 1_800.0] {
            let earlier = found.addingTimeInterval(-step)
            let again = calendar.dateComponents(fields, from: earlier)
            if again.day == wall.day, again.hour == wall.hour, again.minute == wall.minute { return earlier }
        }
        return found
    }
}
