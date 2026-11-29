import Foundation
import Testing
@testable import Core

@Suite("automation schedules")
struct AutomationScheduleTests {
    static let york = TimeZone(identifier: "America/New_York") ?? .current
    static let utc = TimeZone(identifier: "UTC") ?? .current

    static func at(_ text: String) throws -> Date {
        try Date(text, strategy: .iso8601)
    }

    static func schedule(_ text: String) throws -> AutomationSchedule {
        try AutomationSchedule.parse(text).get()
    }

    static func trouble(_ text: String) -> AutomationScheduleTrouble? {
        guard case .failure(let trouble) = AutomationSchedule.parse(text) else { return nil }
        return trouble
    }

    @Test("the presets parse, and each one's text parses back to itself")
    func presets() throws {
        #expect(try Self.schedule("hourly :15") == .hourly(minute: 15))
        #expect(try Self.schedule("daily 7:30") == .daily(AutomationWallTime(hour: 7, minute: 30)))
        #expect(try Self.schedule("weekdays 07:30") == .weekdays(AutomationWallTime(hour: 7, minute: 30)))
        #expect(try Self.schedule("weekly fri,mon 22:00") == .weekly([1, 5], at: AutomationWallTime(hour: 22, minute: 0)))
        for text in ["hourly :05", "daily 00:00", "weekdays 07:30", "weekly mon,fri 07:30", "*/15 9-17 * * 1-5"] {
            let parsed = try Self.schedule(text)
            #expect(parsed.text == text)
            #expect(try Self.schedule(parsed.text) == parsed)
        }
    }

    @Test("a schedule that cannot be read is refused with a sentence that says why")
    func refusals() {
        #expect(Self.trouble("") == .empty)
        #expect(Self.trouble("1 2 3") == .fieldCount(3))
        #expect(Self.trouble("60 * * * *") == .outOfRange(field: "minute", value: 60, range: 0...59))
        #expect(Self.trouble("5-1 * * * *") == .backwards(field: "minute", text: "5-1"))
        #expect(Self.trouble("*/0 * * * *") == .badStep(field: "minute", text: "*/0"))
        #expect(Self.trouble("a * * * *") == .notANumber(field: "minute", text: "a"))
        #expect(Self.trouble("1,,2 * * * *") == .emptyPart(field: "minute"))
        #expect(Self.trouble("daily 25:00") == .badTime("25:00"))
        #expect(Self.trouble("hourly 75") == .badMinute("75"))
        #expect(Self.trouble("weekly someday 07:30") == .unknownDay("someday"))
        #expect(Self.trouble("weekly") == .noDays)
        #expect(AutomationScheduleTrouble.fieldCount(3).sentence.contains("five fields"))
    }

    @Test("each schedule is described in words with its time zone")
    func descriptions() throws {
        #expect(try Self.schedule("weekdays 07:30").description(in: "America/New_York") == "Weekdays at 07:30, America/New_York")
        #expect(try Self.schedule("hourly :05").summary == "Every hour at :05")
        #expect(try Self.schedule("daily 02:00").summary == "Daily at 02:00")
        #expect(try Self.schedule("weekly mon,wed,fri 09:00").summary == "Weekly on Monday, Wednesday and Friday at 09:00")
        #expect(try Self.schedule("0 7 * * 1-5").summary == "At 07:00, on Monday to Friday")
        #expect(try Self.schedule("*/15 * * * *").summary == "At minutes 0, 15, 30 and 45 of every hour")
        #expect(try Self.schedule("0 9 1 * 1").summary == "At 09:00, on day 1 of the month or on Monday")
        #expect(try Self.schedule("0 0 1 1,7 *").summary == "At 00:00, on day 1 of the month, in January and July")
        #expect(try Self.schedule("* * * * *").summary == "Every minute")
        #expect(try Self.schedule("30 9-17 * * *").summary == "At minute 30 past hours 9 to 17")
    }

    @Test("next occurrences follow the wall clock of the automation's own zone")
    func nextInZone() throws {
        let schedule = try Self.schedule("weekdays 07:30")
        let friday = try Self.at("2026-11-06T13:00:00Z")
        #expect(schedule.next(after: friday, in: Self.york) == (try Self.at("2026-11-09T12:30:00Z")))
        #expect(schedule.upcoming(3, after: friday, in: Self.york) == [
            try Self.at("2026-11-09T12:30:00Z"), try Self.at("2026-11-10T12:30:00Z"), try Self.at("2026-11-11T12:30:00Z"),
        ])
        #expect(try Self.schedule("hourly :00").next(after: try Self.at("2026-11-06T12:00:00Z"), in: Self.utc) == (try Self.at("2026-11-06T13:00:00Z")))
    }

    @Test("on the spring forward day a wall time that does not exist runs at the first minute after it")
    func springForward() throws {
        let daily = try Self.schedule("daily 02:30")
        let before = try Self.at("2026-03-07T17:00:00Z")
        let skipped = try #require(daily.next(after: before, in: Self.york))
        #expect(skipped == (try Self.at("2026-03-08T07:00:00Z")))
        #expect(daily.next(after: skipped, in: Self.york) == (try Self.at("2026-03-09T06:30:00Z")))

        let hourly = try Self.schedule("hourly :30")
        #expect(hourly.upcoming(3, after: try Self.at("2026-03-08T06:15:00Z"), in: Self.york) == [
            try Self.at("2026-03-08T06:30:00Z"), try Self.at("2026-03-08T07:00:00Z"), try Self.at("2026-03-08T07:30:00Z"),
        ])
    }

    @Test("on the fall back day a repeated wall time runs once, at its first occurrence")
    func fallBack() throws {
        let daily = try Self.schedule("daily 01:30")
        let first = try #require(daily.next(after: try Self.at("2026-10-31T16:00:00Z"), in: Self.york))
        #expect(first == (try Self.at("2026-11-01T05:30:00Z")))
        #expect(daily.next(after: first, in: Self.york) == (try Self.at("2026-11-02T06:30:00Z")))

        let hourly = try Self.schedule("hourly :30")
        #expect(hourly.upcoming(3, after: try Self.at("2026-11-01T04:45:00Z"), in: Self.york) == [
            try Self.at("2026-11-01T05:30:00Z"), try Self.at("2026-11-01T07:30:00Z"), try Self.at("2026-11-01T08:30:00Z"),
        ])
    }

    @Test("when both day fields are restricted either one matching counts, and otherwise both must match")
    func cronDays() throws {
        let start = try Self.at("2026-11-01T00:00:00Z")
        let either = try Self.schedule("0 9 10 * 5")
        #expect(either.upcoming(3, after: start, in: Self.utc) == [
            try Self.at("2026-11-06T09:00:00Z"), try Self.at("2026-11-10T09:00:00Z"), try Self.at("2026-11-13T09:00:00Z"),
        ])
        #expect(try Self.schedule("0 9 10 * *").next(after: start, in: Self.utc) == (try Self.at("2026-11-10T09:00:00Z")))
        #expect(try Self.schedule("0 9 * * 5").next(after: start, in: Self.utc) == (try Self.at("2026-11-06T09:00:00Z")))
        #expect(try Self.schedule("0 9 */2 * 2").upcoming(2, after: start, in: Self.utc) == [
            try Self.at("2026-11-03T09:00:00Z"), try Self.at("2026-11-17T09:00:00Z"),
        ])
        #expect(try Self.schedule("0 9 */2 * *").upcoming(2, after: start, in: Self.utc) == [
            try Self.at("2026-11-01T09:00:00Z"), try Self.at("2026-11-03T09:00:00Z"),
        ])
        #expect(try Self.schedule("0 0 * * 7").next(after: start, in: Self.utc) == (try Self.at("2026-11-08T00:00:00Z")))
        #expect(try Self.schedule("0 0 31 2 *").next(after: start, in: Self.utc) == nil)
    }

    @Test("lists, ranges and steps are read the classic way")
    func cronFields() throws {
        let times = try Self.schedule("1,5-7,10-20/5,*/30 0 * * *").times
        #expect(times.minutes == [0, 1, 5, 6, 7, 10, 15, 20, 30])
        #expect(try Self.schedule("0 22/1 * * *").times.hours == [22, 23])
    }

    @Test("a schedule is saved as JSON and read back the same")
    func coding() throws {
        for schedule in [try Self.schedule("weekly tue 06:00"), try Self.schedule("*/10 1-3 * * *"), .hourly(minute: 7)] {
            let data = try JSONEncoder().encode(schedule)
            #expect(try JSONDecoder().decode(AutomationSchedule.self, from: data) == schedule)
        }
    }
}
