import Testing
@testable import Core

@Suite("How wide the settings form reads")
struct SettingsColumnTests {
    @Test("a pane wider than the column keeps its form to the column, centred")
    func aWidePaneCentresTheColumn() {
        #expect(SettingsColumn.sideMargin(in: 1_280, column: SettingsColumn.width) == 300)
        #expect(SettingsColumn.sideMargin(in: 681, column: SettingsColumn.width) == 0.5)
    }

    @Test("a pane no wider than the column gives the form all of it")
    func aNarrowPaneAddsNoMargin() {
        #expect(SettingsColumn.sideMargin(in: 680, column: SettingsColumn.width) == 0)
        #expect(SettingsColumn.sideMargin(in: 480, column: SettingsColumn.width) == 0)
    }

    @Test("the margin is worked out from the column it is given")
    func theMarginFollowsTheColumn() {
        #expect(SettingsColumn.sideMargin(in: 1_000, column: 400) == 300)
    }

    @Test("a form with no column of its own, in a window of its own, is left alone")
    func noColumnNoMargin() {
        #expect(SettingsColumn.sideMargin(in: 1_280, column: nil) == 0)
    }

    @Test("a margin read back from the form's own width grows without end once the content is wider than the column")
    func aMarginFromItsOwnWidthRunsAway() {
        let content = 760.0
        var width = 600.0
        var widths: [Double] = []
        for _ in 0..<6 {
            width = max(width, content + 2 * SettingsColumn.sideMargin(in: width, column: SettingsColumn.width))
            widths.append(width)
        }
        let steps = zip(widths.dropFirst(), widths).map { $0 - $1 }
        #expect(widths.first == content)
        #expect(steps.allSatisfy { $0 == content - SettingsColumn.width })
    }

    @Test("a margin taken from the width the window offers leaves the content its whole share, whatever it asks for")
    func aMarginFromTheOfferIsSettled() {
        for offered in stride(from: 400.0, through: 1_600, by: 40) {
            let margin = SettingsColumn.sideMargin(in: offered, column: SettingsColumn.width)
            let content = offered - 2 * margin
            #expect(content == min(offered, SettingsColumn.width))
            #expect(SettingsColumn.sideMargin(in: offered, column: SettingsColumn.width) == margin)
        }
    }

    @Test("the narrowest detail column is the window's minimum less the widest sidebar and its divider")
    func narrowestDetail() {
        #expect(SettingsColumn.narrowestDetail(window: 780, sidebarMaximum: 280) == 499)
        #expect(SettingsColumn.narrowestDetail(window: 200, sidebarMaximum: 280) == 0)
    }

    @Test("a span past either edge of the column overflows it, and one inside it or within the slack does not")
    func overflowingSpans() {
        let column = SettingsColumn.Span(name: "detail", minX: 280, maxX: 780)
        let spans = [
            SettingsColumn.Span(name: "inside", minX: 300, maxX: 760),
            SettingsColumn.Span(name: "touching", minX: 279.5, maxX: 780.5),
            SettingsColumn.Span(name: "right", minX: 300, maxX: 1_040),
            SettingsColumn.Span(name: "left", minX: 120, maxX: 400),
            SettingsColumn.Span(name: "empty", minX: 900, maxX: 900),
        ]
        #expect(SettingsColumn.overflowing(spans, within: column).map(\.name) == ["right", "left"])
    }
}
