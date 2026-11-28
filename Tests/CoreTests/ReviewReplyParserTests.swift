import Foundation
import Testing
@testable import Core

@Suite("review reply parser")
struct ReviewReplyParserTests {
    private static let patch = """
        diff --git a/Sources/Invoice.swift b/Sources/Invoice.swift
        index 1111111..2222222 100644
        --- a/Sources/Invoice.swift
        +++ b/Sources/Invoice.swift
        @@ -10,7 +10,8 @@ struct Invoice {
         let a = 1
         let b = 2
         let c = 3
        -let total = a + b
        +let total = a + b + c
        +let tax = total / 10
         let d = 4
         let e = 5
         let f = 6
        """

    private let index = ReviewDiffIndex(patches: [ReviewReplyParserTests.patch])
    private let worktree = "/work/tree"

    private func parse(_ reply: String) -> ReviewReading {
        ReviewReplyParser.parse(reply, against: index, worktree: worktree)
    }

    private func block(_ json: String, language: String = "json") -> String {
        "```\(language)\n\(json)\n```"
    }

    @Test("a good block gives its findings, with the optional fields defaulted")
    func good() {
        let reading = parse(block("""
            {"verdict": "findings", "findings": [
              {"file": "Sources/Invoice.swift", "line": 14, "end_line": 15, "side": "new", "severity": "major",
               "title": "Tax ignores rounding", "body": "Integer division.", "suggestion": "use Decimal"},
              {"file": "Sources/Invoice.swift", "line": 13, "side": "old", "severity": "nit", "title": "Old name"}
            ]}
            """))
        #expect(reading.verdict == .findings([
            ReviewFinding(
                file: "Sources/Invoice.swift", line: 14, endLine: 15, severity: .major, title: "Tax ignores rounding",
                body: "Integer division.", suggestion: "use Decimal"
            ),
            ReviewFinding(file: "Sources/Invoice.swift", line: 13, side: .old, severity: .nit, title: "Old name"),
        ]))
        #expect(reading.rejected.isEmpty)
    }

    @Test("prose before the block is fine, and of two blocks the last one counts")
    func proseAndTwoBlocks() {
        let reply = """
            Looks mostly right. An early draft:

            \(block(#"{"verdict": "findings", "findings": [{"file": "x", "line": 1, "severity": "major", "title": "t"}]}"#))

            On reflection it is fine.

            \(block(#"{"verdict": "clean", "findings": []}"#))
            """
        #expect(parse(reply).verdict == .clean)
    }

    @Test("a block with no language still counts when it holds an object")
    func unlabelled() {
        #expect(parse(block(#"{"verdict": "clean"}"#, language: "")).verdict == .clean)
    }

    @Test(
        "malformed replies are unreadable with the reason",
        arguments: [
            ("no block at all", "Everything looks good to me.", "no fenced JSON block"),
            ("not JSON", "```json\n{verdict: clean\n```", "not a JSON object"),
            ("no verdict", "```json\n{\"findings\": []}\n```", "no 'verdict'"),
            ("clean with findings", "```json\n{\"verdict\": \"clean\", \"findings\": [{\"file\": \"Sources/Invoice.swift\", \"line\": 14, \"severity\": \"nit\", \"title\": \"t\"}]}\n```", "'clean' but findings"),
            ("findings with none", "```json\n{\"verdict\": \"findings\", \"findings\": []}\n```", "none are listed"),
            ("missing line", "```json\n{\"verdict\": \"findings\", \"findings\": [{\"file\": \"Sources/Invoice.swift\", \"severity\": \"nit\", \"title\": \"t\"}]}\n```", "Finding 1 has no 'line'"),
            ("bad severity", "```json\n{\"verdict\": \"findings\", \"findings\": [{\"file\": \"Sources/Invoice.swift\", \"line\": 14, \"severity\": \"huge\", \"title\": \"t\"}]}\n```", "no 'severity'"),
            ("end before line", "```json\n{\"verdict\": \"findings\", \"findings\": [{\"file\": \"Sources/Invoice.swift\", \"line\": 14, \"end_line\": 2, \"severity\": \"nit\", \"title\": \"t\"}]}\n```", "'end_line' before"),
        ]
    )
    func malformed(_ label: String, reply: String, reason: String) {
        guard case .unreadable(let said) = parse(reply).verdict else {
            Issue.record("\(label) was read")
            return
        }
        #expect(said.contains(reason), "\(label): \(said)")
    }

    @Test("paths with a/ or b/ prefixes, or absolute inside the worktree, are taken as the diff's own")
    func paths() {
        for path in ["b/Sources/Invoice.swift", "a/Sources/Invoice.swift", "/work/tree/Sources/Invoice.swift"] {
            let reading = parse(block(
                #"{"verdict": "findings", "findings": [{"file": "\#(path)", "line": 14, "severity": "minor", "title": "t"}]}"#
            ))
            #expect(reading.verdict == .findings([
                ReviewFinding(file: "Sources/Invoice.swift", line: 14, severity: .minor, title: "t"),
            ]), "\(path)")
        }
    }

    @Test("a file not in the diff and a line outside the hunks are set aside, unless the finding says it is context")
    func outsideTheDiff() {
        let reading = parse(block("""
            {"verdict": "findings", "findings": [
              {"file": "Sources/Other.swift", "line": 3, "severity": "major", "title": "elsewhere"},
              {"file": "Sources/Invoice.swift", "line": 40, "severity": "major", "title": "far away"},
              {"file": "Sources/Invoice.swift", "line": 40, "severity": "minor", "title": "nearby", "context": true},
              {"file": "Sources/Invoice.swift", "line": 12, "severity": "minor", "title": "inside"}
            ]}
            """))
        #expect(reading.verdict == .findings([
            ReviewFinding(file: "Sources/Invoice.swift", line: 40, severity: .minor, title: "nearby", isContext: true),
            ReviewFinding(file: "Sources/Invoice.swift", line: 12, severity: .minor, title: "inside"),
        ]))
        #expect(reading.rejected.count == 2)
        #expect(reading.rejected[0].contains("'Sources/Other.swift', which is not in the diff"))
        #expect(reading.rejected[1].contains("outside the changed hunks"))
    }

    @Test("when every finding is set aside the reply is unreadable, saying why")
    func everyFindingRejected() {
        let reading = parse(block(
            #"{"verdict": "findings", "findings": [{"file": "nope.swift", "line": 3, "severity": "major", "title": "t"}]}"#
        ))
        guard case .unreadable(let reason) = reading.verdict else {
            Issue.record("a reply with nothing in the diff was read")
            return
        }
        #expect(reason.contains("'nope.swift', which is not in the diff"))
    }
}
