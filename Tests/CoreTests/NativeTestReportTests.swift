import Foundation
import Testing
@testable import Core

@Suite("Native test summaries")
struct NativeTestReportTests {
    private typealias Failure = NativeTestReport.Failure

    @Test("Swift Testing: counts, the failing test and the issue it recorded")
    func swiftTesting() {
        let report = NativeTestReport.parse(NativeTestFixtures.lines(NativeTestFixtures.swiftTesting), format: .swift)
        #expect(report.passed == 2)
        #expect(report.failed == 1)
        #expect(report.failures == [Failure(name: "subtracts()", firstError: "MathTests.swift:14:9: Expectation failed: (difference → 1) == 2")])
    }

    @Test("XCTest: cases counted and the assertion tied to its case")
    func xcTest() {
        let report = NativeTestReport.parse(NativeTestFixtures.lines(NativeTestFixtures.xcTest), format: .swift)
        #expect(report.passed == 1)
        #expect(report.failed == 1)
        #expect(report.failures == [Failure(
            name: "AppTests.ParserTests.testNested",
            firstError: #"/Users/me/App/Tests/AppTests/ParserTests.swift:22: XCTAssertEqual failed: ("2") is not equal to ("3")"#
        )])
    }

    @Test("Jest and Vitest")
    func javaScript() {
        let jest = NativeTestReport.parse(NativeTestFixtures.lines(NativeTestFixtures.jest), format: .javaScript)
        #expect(jest.passed == 4)
        #expect(jest.failed == 1)
        #expect(jest.failures == [Failure(name: "Math › subtracts", firstError: "expect(received).toBe(expected) // Object.is equality")])
        let vitest = NativeTestReport.parse(NativeTestFixtures.lines(NativeTestFixtures.vitest), format: .javaScript)
        #expect(vitest.passed == 1)
        #expect(vitest.failed == 1)
        #expect(vitest.failures == [Failure(name: "src/math.test.ts > math > subtracts", firstError: "AssertionError: expected 1 to be 2 // Object.is equality")])
    }

    @Test("cargo test: the panic and its message joined")
    func cargo() {
        let report = NativeTestReport.parse(NativeTestFixtures.lines(NativeTestFixtures.cargo), format: .cargo)
        #expect(report.passed == 2)
        #expect(report.failed == 1)
        #expect(report.failures == [Failure(
            name: "tests::subtracts",
            firstError: "thread 'tests::subtracts' panicked at src/lib.rs:20:9: assertion `left == right` failed"
        )])
    }

    @Test("go test -v: the log line before the failure belongs to it")
    func go() {
        let report = NativeTestReport.parse(NativeTestFixtures.lines(NativeTestFixtures.go), format: .go)
        #expect(report.passed == 1)
        #expect(report.failed == 1)
        #expect(report.failures == [Failure(name: "TestSubtract", firstError: "math_test.go:14: got 1, want 2")])
    }

    @Test("pytest: the short summary")
    func pytest() {
        let report = NativeTestReport.parse(NativeTestFixtures.lines(NativeTestFixtures.pytest), format: .pytest)
        #expect(report.passed == 2)
        #expect(report.failed == 1)
        #expect(report.failures == [Failure(name: "tests/test_math.py::test_subtract", firstError: "assert 1 == 2")])
    }

    @Test("an owner's own command is read by whichever parser recognises it")
    func anyFormat() {
        #expect(NativeTestReport.parse(NativeTestFixtures.lines(NativeTestFixtures.pytest), format: .any).failed == 1)
        #expect(NativeTestReport.parse(NativeTestFixtures.lines(NativeTestFixtures.cargo), format: .any).passed == 2)
        #expect(NativeTestReport.parse(["nothing to see"], format: .any).isEmpty)
    }

    @Test("the summary is bounded: failures, error lines and the tail")
    func bounded() {
        let failures = (0 ..< 50).map { Failure(name: "t\($0)", firstError: String(repeating: "e", count: 1_000)) }
        let report = NativeTestReport(passed: 0, failed: 50, failures: failures)
        let tail = (0 ..< 5_000).map { "line \($0) " + String(repeating: "x", count: 100) }
        let outcome = report.rendered(command: "make test", capture: NativeCommandCapture(lines: tail, ending: .exited(2)))
        #expect(outcome.isError)
        #expect(outcome.text.hasPrefix("make test failed with exit status 2.\nPassed: 0. Failed: 50.\nFailing tests:"))
        #expect(outcome.text.contains("[and 20 more failing tests]"))
        #expect(outcome.text.contains("line 4999"))
        #expect(!outcome.text.contains("line 4000 "))
        #expect(outcome.text.count < 30 * 320 + NativeTestReport.tailCharacterLimit + 500)
        let passing = NativeTestReport(passed: 3, failed: 0)
            .rendered(command: "swift test", capture: NativeCommandCapture(lines: ["ok"], ending: .exited(0)))
        #expect(passing == NativeToolOutcome(text: "swift test passed.\nPassed: 3. Failed: 0."))
    }
}
