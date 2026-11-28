import Foundation

public enum VisualCheckVerdict: Sendable, Hashable {
    case unchanged
    case changed(fraction: Double, pixels: Int, box: VisualDiffBox)
    case sizeChanged(before: VisualCheckPixelSize, after: VisualCheckPixelSize)
    case missing(Set<VisualCheckPhase>)

    public init(_ outcome: VisualDiffOutcome) {
        switch outcome {
        case .compared(let measure, _):
            if let box = measure.box, measure.changedPixels > 0 {
                self = .changed(fraction: measure.fraction, pixels: measure.changedPixels, box: box)
            } else {
                self = .unchanged
            }
        case .sizeChanged(let before, let after):
            self = .sizeChanged(before: before, after: after)
        case .unreadable(let phase):
            self = .missing([phase])
        }
    }

    public static func missing(in check: VisualCheck) -> VisualCheckVerdict? {
        let absent = Set(VisualCheckPhase.allCases.filter { check.shot($0) == nil })
        return absent.isEmpty ? nil : .missing(absent)
    }

    public var isComparable: Bool {
        switch self {
        case .unchanged, .changed: true
        case .sizeChanged, .missing: false
        }
    }

    public var sentence: String {
        switch self {
        case .unchanged:
            return "Nothing changed: every pixel of the after picture matches the before picture."
        case .changed(let fraction, let pixels, let box):
            let noun = pixels == 1 ? "pixel" : "pixels"
            return "\(pixels) \(noun) changed (\(Self.percent(fraction)) of the picture), inside the "
                + "\(box.width) \u{00D7} \(box.height) pixel area whose top left corner is \(box.x), \(box.y)."
        case .sizeChanged(let before, let after):
            return "The picture changed size, from \(before.label) pixels before to \(after.label) after, so the two "
                + "were not compared pixel by pixel."
        case .missing(let phases):
            if phases.count == VisualCheckPhase.allCases.count {
                return "There is no picture yet: capture before and after to compare."
            }
            if phases.contains(.after) {
                return "There is only a before picture: capture after to compare."
            }
            return "There is only an after picture: capture before to compare."
        }
    }

    public var title: String {
        switch self {
        case .unchanged: "Unchanged"
        case .changed(let fraction, _, _): "Changed, \(Self.percent(fraction))"
        case .sizeChanged: "Size changed"
        case .missing: "Not compared"
        }
    }

    static func percent(_ fraction: Double) -> String {
        let percent = fraction * 100
        if percent > 0, percent < 0.1 { return "under 0.1%" }
        if percent >= 99.95 { return "100%" }
        return String(format: "%.1f%%", percent)
    }
}
