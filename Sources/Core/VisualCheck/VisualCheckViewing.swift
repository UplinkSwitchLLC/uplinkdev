import Foundation

public enum VisualCheckViewing: String, Sendable, Hashable, CaseIterable, Identifiable {
    case before
    case after
    case diff
    case slider

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .before: "Before"
        case .after: "After"
        case .diff: "Diff"
        case .slider: "Slider"
        }
    }

    public static func available(for check: VisualCheck, comparison: VisualCheckComparison?) -> [VisualCheckViewing] {
        allCases.filter { viewing in
            switch viewing {
            case .before: check.before != nil
            case .after: check.after != nil
            case .diff: comparison?.diffPath != nil
            case .slider: comparison?.verdict.isComparable == true
            }
        }
    }

    public static func opening(_ wanted: VisualCheckViewing, among available: [VisualCheckViewing]) -> VisualCheckViewing? {
        available.contains(wanted) ? wanted : available.first
    }

    public static func newestFirst(_ checks: [VisualCheck]) -> [VisualCheck] {
        checks.sorted { $0.touchedAt > $1.touchedAt }
    }
}
