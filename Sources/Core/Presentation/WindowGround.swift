import Foundation

public enum WindowGround: String, CaseIterable, Identifiable, Sendable {
    case frosted
    case glass
    case solid

    public static let defaultsKey = "appearance.windowGround"
    public static let standard = WindowGround.frosted

    public static func frosting(increasedContrast: Bool) -> Double {
        increasedContrast ? 0.85 : 0.6
    }

    public static let footnote =
        "The sidebar, the toolbar and the controls are Liquid Glass with every choice, unless Reduce "
        + "Transparency is on. "
        + "Frosted lays the window colour over the glass behind the content, so the desktop shows through "
        + "faintly and text stays easy to read. Clear Glass leaves that glass as it is, so more of what is "
        + "behind the window shows through, and Increase Contrast frosts it. Solid is the plain window "
        + "colour, and is what Reduce Transparency and full screen always give."

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .frosted: "Frosted"
        case .glass: "Clear Glass"
        case .solid: "Solid"
        }
    }

    public var isSeeThrough: Bool { self != .solid }

    public static func shown(
        stored: String?, reduceTransparency: Bool, increaseContrast: Bool = false, isFullScreen: Bool = false
    ) -> WindowGround {
        if reduceTransparency || isFullScreen { return .solid }
        let chosen = stored.flatMap(WindowGround.init(rawValue:)) ?? standard
        return increaseContrast && chosen == .glass ? .frosted : chosen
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
