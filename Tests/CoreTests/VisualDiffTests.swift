import Foundation
import Testing
@testable import Core

@Suite("Comparing two pictures pixel by pixel")
struct VisualDiffTests {
    @Test("identical pictures are unchanged and still give a diff picture")
    func identical() throws {
        let png = VisualPictures.png()
        let outcome = VisualDiff.compare(before: png, after: png)
        guard case .compared(let measure, let diff) = outcome else {
            Issue.record("not compared: \(outcome)")
            return
        }
        #expect(measure.changedPixels == 0)
        #expect(measure.box == nil)
        #expect(VisualCheckVerdict(outcome) == .unchanged)
        let picture = try #require(diff.flatMap(VisualBitmap.decode))
        #expect(picture.size == VisualCheckPixelSize(width: 40, height: 30))
    }

    @Test("one pixel is found, with a one pixel box, and tinted in the diff")
    func onePixel() throws {
        var after = VisualBitmap(width: 20, height: 10, filling: (250, 250, 250))
        after.paint(x: 7, y: 3, (0, 0, 0))
        let before = VisualBitmap(width: 20, height: 10, filling: (250, 250, 250))
        let measure = VisualDiff.measure(before, after)
        #expect(measure.changedPixels == 1)
        #expect(measure.totalPixels == 200)
        #expect(measure.box == VisualDiffBox(x: 7, y: 3, width: 1, height: 1))

        let picture = VisualDiff.picture(before, after, measure: measure)
        let changed = (3 * 20 + 7) * 4
        let unchanged = 0
        #expect(picture.pixels[changed] > picture.pixels[changed + 1])
        #expect(picture.pixels[unchanged] == picture.pixels[unchanged + 1])
        #expect(picture.pixels[unchanged] == picture.pixels[unchanged + 2])
    }

    @Test("a block gives its box and its share of the picture")
    func block() {
        let outcome = VisualDiff.compare(
            before: VisualPictures.png(), after: VisualPictures.png(block: (x: 10, y: 5, size: 6))
        )
        guard case .compared(let measure, _) = outcome else {
            Issue.record("not compared: \(outcome)")
            return
        }
        #expect(measure.changedPixels == 36)
        #expect(measure.box == VisualDiffBox(x: 10, y: 5, width: 6, height: 6))
        #expect(abs(measure.fraction - 36.0 / 1_200.0) < 0.000_1)
        #expect(VisualCheckVerdict(outcome) == .changed(fraction: measure.fraction, pixels: 36, box: measure.box ?? VisualDiffBox(x: 0, y: 0, width: 0, height: 0)))
    }

    @Test("different sizes are reported as such, not compared")
    func sizes() {
        let outcome = VisualDiff.compare(before: VisualPictures.png(width: 40), after: VisualPictures.png(width: 41))
        #expect(outcome == .sizeChanged(
            before: VisualCheckPixelSize(width: 40, height: 30), after: VisualCheckPixelSize(width: 41, height: 30)
        ))
    }

    @Test("a change within the tolerance does not count, one beyond it does")
    func tolerance() {
        let before = VisualBitmap(width: 4, height: 4, filling: (100, 100, 100))
        let within = VisualBitmap(width: 4, height: 4, filling: (108, 92, 100))
        let beyond = VisualBitmap(width: 4, height: 4, filling: (109, 100, 100))
        #expect(VisualDiff.measure(before, within).changedPixels == 0)
        #expect(VisualDiff.measure(before, beyond).changedPixels == 16)
        #expect(VisualDiff.measure(before, beyond, tolerance: 9).changedPixels == 0)
    }

    @Test("a side that is not a PNG is reported as missing")
    func unreadable() {
        let outcome = VisualDiff.compare(before: Data("nope".utf8), after: VisualPictures.png())
        #expect(outcome == .unreadable(.before))
        #expect(VisualCheckVerdict(outcome) == .missing([.before]))
    }

    @Test("each verdict says one sentence of its own")
    func sentences() {
        #expect(VisualCheckVerdict.unchanged.sentence.hasPrefix("Nothing changed"))
        let changed = VisualCheckVerdict.changed(fraction: 0.032, pixels: 12, box: VisualDiffBox(x: 4, y: 5, width: 6, height: 2))
        #expect(changed.sentence == "12 pixels changed (3.2% of the picture), inside the 6 \u{00D7} 2 pixel area whose top left corner is 4, 5.")
        #expect(VisualCheckVerdict.changed(fraction: 0.000_01, pixels: 1, box: VisualDiffBox(x: 0, y: 0, width: 1, height: 1))
            .sentence.hasPrefix("1 pixel changed (under 0.1% of"))
        let sized = VisualCheckVerdict.sizeChanged(
            before: VisualCheckPixelSize(width: 900, height: 600), after: VisualCheckPixelSize(width: 900, height: 700)
        )
        #expect(sized.sentence.contains("from 900 \u{00D7} 600 pixels before to 900 \u{00D7} 700 after"))
        #expect(VisualCheckVerdict.missing([.after]).sentence == "There is only a before picture: capture after to compare.")
        #expect(VisualCheckVerdict.missing([.before]).sentence == "There is only an after picture: capture before to compare.")
        #expect(VisualCheckVerdict.missing([.before, .after]).sentence.hasPrefix("There is no picture yet"))
        let all = [VisualCheckVerdict.unchanged, changed, sized, .missing([.after]), .missing([.before])].map(\.sentence)
        #expect(Set(all).count == all.count)
    }
}
