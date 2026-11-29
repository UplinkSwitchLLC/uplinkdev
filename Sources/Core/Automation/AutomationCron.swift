import Foundation

public struct AutomationCron: Sendable, Hashable, Codable {
    public let text: String
    public let times: AutomationTimes

    private struct Field {
        var name: String
        var range: ClosedRange<Int>
    }

    private static let fields = [
        Field(name: "minute", range: 0...59),
        Field(name: "hour", range: 0...23),
        Field(name: "day of month", range: 1...31),
        Field(name: "month", range: 1...12),
        Field(name: "day of week", range: 0...7),
    ]

    private init(text: String, times: AutomationTimes) {
        self.text = text
        self.times = times
    }

    public static func parse(_ raw: String) -> Result<AutomationCron, AutomationScheduleTrouble> {
        let parts = raw.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !parts.isEmpty else { return .failure(.empty) }
        guard parts.count == fields.count else { return .failure(.fieldCount(parts.count)) }
        var values: [[Int]] = []
        for (part, field) in zip(parts, fields) {
            switch entries(of: part, in: field) {
            case .failure(let trouble): return .failure(trouble)
            case .success(let found): values.append(found)
            }
        }
        let times = AutomationTimes(
            minutes: values[0], hours: values[1], daysOfMonth: values[2], months: values[3],
            daysOfWeek: values[4].map { $0 == 7 ? 0 : $0 },
            restrictsDayOfMonth: !parts[2].hasPrefix("*"), restrictsDayOfWeek: !parts[4].hasPrefix("*")
        )
        return .success(AutomationCron(text: parts.joined(separator: " "), times: times))
    }

    private static func entries(of text: String, in field: Field) -> Result<[Int], AutomationScheduleTrouble> {
        var found: [Int] = []
        for entry in text.split(separator: ",", omittingEmptySubsequences: false).map(String.init) {
            guard !entry.isEmpty else { return .failure(.emptyPart(field: field.name)) }
            let halves = entry.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard halves.count <= 2 else { return .failure(.badStep(field: field.name, text: entry)) }
            var step = 1
            if halves.count == 2 {
                guard let given = Int(halves[1]), given > 0 else { return .failure(.badStep(field: field.name, text: entry)) }
                step = given
            }
            let span: ClosedRange<Int>
            switch self.span(of: halves[0], stepped: halves.count == 2, in: field) {
            case .failure(let trouble): return .failure(trouble)
            case .success(let resolved): span = resolved
            }
            found += stride(from: span.lowerBound, through: span.upperBound, by: step)
        }
        return .success(found)
    }

    private static func span(of text: String, stepped: Bool, in field: Field) -> Result<ClosedRange<Int>, AutomationScheduleTrouble> {
        if text == "*" { return .success(field.range) }
        let ends = text.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        var numbers: [Int] = []
        for end in ends {
            guard ends.count <= 2, let number = Int(end) else { return .failure(.notANumber(field: field.name, text: text)) }
            guard field.range.contains(number) else { return .failure(.outOfRange(field: field.name, value: number, range: field.range)) }
            numbers.append(number)
        }
        if numbers.count == 2 {
            guard numbers[0] <= numbers[1] else { return .failure(.backwards(field: field.name, text: text)) }
            return .success(numbers[0]...numbers[1])
        }
        return .success(stepped ? numbers[0]...field.range.upperBound : numbers[0]...numbers[0])
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        switch Self.parse(raw) {
        case .success(let parsed): self = parsed
        case .failure(let trouble):
            throw DecodingError.dataCorruptedError(in: container, debugDescription: trouble.sentence)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(text)
    }

    public static func == (lhs: AutomationCron, rhs: AutomationCron) -> Bool { lhs.text == rhs.text }

    public func hash(into hasher: inout Hasher) { hasher.combine(text) }
}
