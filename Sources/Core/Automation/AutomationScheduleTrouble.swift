import Foundation

public enum AutomationScheduleTrouble: Error, Sendable, Equatable {
    case empty
    case fieldCount(Int)
    case emptyPart(field: String)
    case notANumber(field: String, text: String)
    case outOfRange(field: String, value: Int, range: ClosedRange<Int>)
    case backwards(field: String, text: String)
    case badStep(field: String, text: String)
    case badTime(String)
    case badMinute(String)
    case noDays
    case unknownDay(String)
    case unknownTimeZone(String)
    case noDateInEightYears

    public var sentence: String {
        switch self {
        case .empty:
            "Write a schedule: hourly :15, daily 07:30, weekdays 07:30, weekly mon,fri 07:30, or a cron expression."
        case .fieldCount(let count):
            "A cron expression has five fields (minute, hour, day of month, month, day of week); this one has \(count)."
        case .emptyPart(let field):
            "The \(field) field has an empty entry between two commas."
        case let .notANumber(field, text):
            "'\(WorkspaceMessage.oneLine(text))' in the \(field) field is not a number, a range or *."
        case let .outOfRange(field, value, range):
            "\(value) is outside the \(field) field, which runs from \(range.lowerBound) to \(range.upperBound)."
        case let .backwards(field, text):
            "The range '\(WorkspaceMessage.oneLine(text))' in the \(field) field runs backwards; write the smaller number first."
        case let .badStep(field, text):
            "The step in '\(WorkspaceMessage.oneLine(text))' in the \(field) field has to be a whole number above 0."
        case .badTime(let text):
            "'\(WorkspaceMessage.oneLine(text))' is not a time of day. Write it as HH:MM, such as 07:30."
        case .badMinute(let text):
            "'\(WorkspaceMessage.oneLine(text))' is not a minute past the hour. Write it as :MM, such as :15."
        case .noDays:
            "A weekly schedule needs at least one day, such as weekly mon,fri 07:30."
        case .unknownDay(let text):
            "'\(WorkspaceMessage.oneLine(text))' is not a day of the week. Use mon, tue, wed, thu, fri, sat or sun."
        case .unknownTimeZone(let text):
            "'\(WorkspaceMessage.oneLine(text))' is not a time zone this Mac knows. Use an identifier such as America/New_York."
        case .noDateInEightYears:
            "This schedule has no date in the next eight years. Please change it."
        }
    }
}
