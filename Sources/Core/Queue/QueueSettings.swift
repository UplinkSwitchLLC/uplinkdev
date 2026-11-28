import Foundation

public struct QueueWindow: Sendable, Hashable, Codable {
    public var startHour: Int
    public var endHour: Int

    public init(startHour: Int, endHour: Int) {
        self.startHour = min(max(startHour, 0), 23)
        self.endHour = min(max(endHour, 0), 23)
    }

    public func contains(_ date: Date, calendar: Calendar) -> Bool {
        let hour = calendar.component(.hour, from: date)
        if startHour == endHour { return true }
        if startHour < endHour { return hour >= startHour && hour < endHour }
        return hour >= startHour || hour < endHour
    }

    public func nextOpening(after date: Date, calendar: Calendar) -> Date {
        let match = DateComponents(hour: startHour, minute: 0, second: 0)
        return calendar.nextDate(after: date, matching: match, matchingPolicy: .nextTime) ?? date
    }
}

public struct QueueSettings: Sendable, Hashable, Codable {
    public static let defaultConcurrency = 2
    public static let concurrencyRange = 1...8
    public static let defaultBreaker = 3
    public static let defaultOwnerWait: TimeInterval = 600

    public var maxConcurrent: Int
    public var window: QueueWindow?
    public var failureBreaker: Int
    public var spendCeiling: Double?
    public var movesOnLimit: Bool
    public var ownerWait: TimeInterval
    public var countingSince: Date?
    public var lastSeen: Date?

    public init(
        maxConcurrent: Int = defaultConcurrency,
        window: QueueWindow? = nil,
        failureBreaker: Int = defaultBreaker,
        spendCeiling: Double? = nil,
        movesOnLimit: Bool = true,
        ownerWait: TimeInterval = defaultOwnerWait,
        countingSince: Date? = nil,
        lastSeen: Date? = nil
    ) {
        self.maxConcurrent = Self.cap(concurrency: maxConcurrent)
        self.window = window
        self.failureBreaker = max(failureBreaker, 1)
        self.spendCeiling = spendCeiling.flatMap { $0 > 0 ? $0 : nil }
        self.movesOnLimit = movesOnLimit
        self.ownerWait = max(ownerWait, 0)
        self.countingSince = countingSince
        self.lastSeen = lastSeen
    }

    enum CodingKeys: String, CodingKey {
        case maxConcurrent, window, failureBreaker, spendCeiling, movesOnLimit, ownerWait, countingSince, lastSeen
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            maxConcurrent: (try? values.decodeIfPresent(Int.self, forKey: .maxConcurrent)) ?? Self.defaultConcurrency,
            window: try? values.decodeIfPresent(QueueWindow.self, forKey: .window),
            failureBreaker: (try? values.decodeIfPresent(Int.self, forKey: .failureBreaker)) ?? Self.defaultBreaker,
            spendCeiling: try? values.decodeIfPresent(Double.self, forKey: .spendCeiling),
            movesOnLimit: (try? values.decodeIfPresent(Bool.self, forKey: .movesOnLimit)) ?? true,
            ownerWait: (try? values.decodeIfPresent(TimeInterval.self, forKey: .ownerWait)) ?? Self.defaultOwnerWait,
            countingSince: try? values.decodeIfPresent(Date.self, forKey: .countingSince),
            lastSeen: try? values.decodeIfPresent(Date.self, forKey: .lastSeen)
        )
    }

    public static func cap(concurrency: Int) -> Int {
        min(max(concurrency, concurrencyRange.lowerBound), concurrencyRange.upperBound)
    }

    public static let movesOnLimitTitle = "Move a queued task to another Claude account when one hits its limit"

    public static let movesOnLimitDetail =
        "You queued this work to run while you are away, and that is the consent: when a queued task's turn stops "
            + "on a Claude usage limit, the queue moves it to another account in the pool and sends the interrupted "
            + "turn again, even when the pool is set to Ask. When every account is limited the task waits for the "
            + "first reset and the other tasks carry on. A task on a gateway model is never moved."
}
