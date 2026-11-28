import Foundation

public struct ComputerUseKillSwitch: Sendable, Equatable {
    public private(set) var isTripped = false

    public private(set) var trips = 0

    public init() {}

    public mutating func trip() {
        isTripped = true
        trips += 1
    }

    public mutating func turnedOnByHand() {
        isTripped = false
    }

    public func allows(switchIsOn: Bool) -> Bool {
        switchIsOn && !isTripped
    }

    public static let refusal = "The person stopped computer use for every workspace with Command-Escape. "
        + "Nothing was done, and nothing will be until they turn it on again in a workspace's Computer Use settings."

    public static let stoppedMidway = "The person stopped computer use with Command-Escape while this was running, "
        + "so it was cancelled. Some of it may have happened: look before you assume either way."

    public static func stoppedMidway(after answer: ComputerUseAnswer) -> String {
        guard case .refused(let detail) = answer, detail != stoppedMidway else { return stoppedMidway }
        return stoppedMidway + " " + detail
    }
}
