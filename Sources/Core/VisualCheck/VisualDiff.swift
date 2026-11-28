import Foundation

public struct VisualDiffBox: Sendable, Hashable, Codable {
    public let x: Int
    public let y: Int
    public let width: Int
    public let height: Int

    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

public struct VisualDiffMeasure: Sendable, Hashable {
    public let changedPixels: Int
    public let totalPixels: Int
    public let box: VisualDiffBox?

    public var fraction: Double {
        totalPixels == 0 ? 0 : Double(changedPixels) / Double(totalPixels)
    }
}

public enum VisualDiffOutcome: Sendable, Equatable {
    case compared(VisualDiffMeasure, diff: Data?)
    case sizeChanged(before: VisualCheckPixelSize, after: VisualCheckPixelSize)
    case unreadable(VisualCheckPhase)
}

public enum VisualDiff {
    public static let defaultTolerance = 8

    static let tint: (UInt8, UInt8, UInt8) = (236, 38, 92)
    static let tintStrength = 0.8
    static let dimming = 0.3
    static let boxMargin = 3

    public static func compare(before: Data, after: Data, tolerance: Int = defaultTolerance) -> VisualDiffOutcome {
        guard let old = VisualBitmap.decode(before) else { return .unreadable(.before) }
        guard let new = VisualBitmap.decode(after) else { return .unreadable(.after) }
        return compare(old, new, tolerance: tolerance)
    }

    public static func compare(_ before: VisualBitmap, _ after: VisualBitmap, tolerance: Int = defaultTolerance) -> VisualDiffOutcome {
        guard before.width == after.width, before.height == after.height else {
            return .sizeChanged(before: before.size, after: after.size)
        }
        let measure = measure(before, after, tolerance: tolerance)
        return .compared(measure, diff: picture(before, after, measure: measure, tolerance: tolerance).png())
    }

    public static func measure(_ before: VisualBitmap, _ after: VisualBitmap, tolerance: Int = defaultTolerance) -> VisualDiffMeasure {
        var changed = 0
        var minX = Int.max
        var minY = Int.max
        var maxX = -1
        var maxY = -1
        for y in 0..<after.height {
            for x in 0..<after.width where differs(before, after, at: (y * after.width + x) * 4, tolerance: tolerance) {
                changed += 1
                minX = min(minX, x)
                minY = min(minY, y)
                maxX = max(maxX, x)
                maxY = max(maxY, y)
            }
        }
        let box = changed == 0 ? nil : VisualDiffBox(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
        return VisualDiffMeasure(changedPixels: changed, totalPixels: after.width * after.height, box: box)
    }

    public static func picture(
        _ before: VisualBitmap, _ after: VisualBitmap, measure: VisualDiffMeasure, tolerance: Int = defaultTolerance
    ) -> VisualBitmap {
        var picture = after
        for index in stride(from: 0, to: after.pixels.count, by: 4) {
            if differs(before, after, at: index, tolerance: tolerance) {
                for channel in 0..<3 {
                    let tinted = Double(after.pixels[index + channel]) * (1 - tintStrength)
                        + Double(channelOf(tint, channel)) * tintStrength
                    picture.pixels[index + channel] = UInt8(min(255, tinted.rounded()))
                }
            } else {
                let red = Double(after.pixels[index])
                let green = Double(after.pixels[index + 1])
                let blue = Double(after.pixels[index + 2])
                let grey = 0.2126 * red + 0.7152 * green + 0.0722 * blue
                let dimmed = UInt8(min(255, (255 - (255 - grey) * dimming).rounded()))
                picture.pixels[index] = dimmed
                picture.pixels[index + 1] = dimmed
                picture.pixels[index + 2] = dimmed
            }
            picture.pixels[index + 3] = 255
        }
        if let box = measure.box { outline(box, in: &picture) }
        return picture
    }

    private static func outline(_ box: VisualDiffBox, in picture: inout VisualBitmap) {
        let left = box.x - boxMargin
        let top = box.y - boxMargin
        let right = box.x + box.width - 1 + boxMargin
        let bottom = box.y + box.height - 1 + boxMargin
        for x in left...right {
            picture.paint(x: x, y: top, tint)
            picture.paint(x: x, y: bottom, tint)
        }
        for y in top...bottom {
            picture.paint(x: left, y: y, tint)
            picture.paint(x: right, y: y, tint)
        }
    }

    private static func differs(_ before: VisualBitmap, _ after: VisualBitmap, at index: Int, tolerance: Int) -> Bool {
        for channel in 0..<4 where abs(Int(before.pixels[index + channel]) - Int(after.pixels[index + channel])) > tolerance {
            return true
        }
        return false
    }

    private static func channelOf(_ colour: (UInt8, UInt8, UInt8), _ channel: Int) -> UInt8 {
        switch channel {
        case 0: colour.0
        case 1: colour.1
        default: colour.2
        }
    }
}
