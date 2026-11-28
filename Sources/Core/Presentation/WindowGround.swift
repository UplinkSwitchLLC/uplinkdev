import Foundation

public enum WindowGround: String, CaseIterable, Identifiable, Sendable {
    case glass
    case solid

    public static let defaultsKey = "appearance.windowGround"
    public static let standard = WindowGround.glass

    public static let footnote =
        "Liquid Glass lets what is behind the window show through its background. "
        + "Solid is the plain window colour, and is what Reduce Transparency in System Settings always gives."

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .glass: "Liquid Glass"
        case .solid: "Solid"
        }
    }

    public var isSeeThrough: Bool { self != .solid }

    public static func shown(stored: String?, reduceTransparency: Bool) -> WindowGround {
        if reduceTransparency { return .solid }
        return stored.flatMap(WindowGround.init(rawValue:)) ?? standard
    }
}

public struct WindowGroundSample: Sendable, Equatable {
    public var red: Double
    public var green: Double
    public var blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }
}

public enum WindowGroundReading {
    public static let seeThroughSpread = 0.04

    public static func spread(_ samples: [WindowGroundSample]) -> Double {
        func range(_ channel: (WindowGroundSample) -> Double) -> Double {
            let values = samples.map(channel)
            guard let low = values.min(), let high = values.max() else { return 0 }
            return high - low
        }
        return max(range(\.red), range(\.green), range(\.blue))
    }

    public static func seesThrough(_ samples: [WindowGroundSample]) -> Bool {
        spread(samples) >= seeThroughSpread
    }
}
