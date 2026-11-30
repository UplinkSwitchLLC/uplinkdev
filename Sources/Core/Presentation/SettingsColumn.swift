public enum SettingsColumn {
    public static let width = 680.0

    public static func sideMargin(in offered: Double, column: Double?) -> Double {
        guard let column else { return 0 }
        return max(0, (offered - column) / 2)
    }

    public static func narrowestDetail(window: Double, sidebarMaximum: Double, divider: Double = 1) -> Double {
        max(0, window - sidebarMaximum - divider)
    }

    public struct Span: Sendable, Equatable {
        public var name: String
        public var minX: Double
        public var maxX: Double

        public init(name: String, minX: Double, maxX: Double) {
            self.name = name
            self.minX = minX
            self.maxX = maxX
        }

        public var width: Double { maxX - minX }
    }

    public static func overflowing(_ spans: [Span], within column: Span, slack: Double = 1) -> [Span] {
        spans.filter { span in
            span.width > 0 && (span.minX < column.minX - slack || span.maxX > column.maxX + slack)
        }
    }
}
