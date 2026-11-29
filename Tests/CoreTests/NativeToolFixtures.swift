import Foundation
import Testing
@testable import Core

final class CannedProcess: AgentProcessing, Sendable {
    private let output: [String]
    private let status: Int32

    init(lines: [String], status: Int32 = 0) {
        output = lines
        self.status = status
    }

    var lines: AsyncThrowingStream<String, Error> {
        let (stream, continuation) = AsyncThrowingStream<String, Error>.makeStream()
        for line in output { continuation.yield(line) }
        continuation.finish()
        return stream
    }

    var errorLines: AsyncStream<String> { AsyncStream { $0.finish() } }
    var isRunning: Bool { false }
    var exitStatus: Int32 { get async { status } }

    func writeLine(_ text: String) {}
    func closeStdin() {}
    func terminate() {}
    func kill() {}
}

enum NativeTestFixtures {
    static let swiftTesting = """
        ◇ Test run started.
        ◇ Test adds() started.
        ◇ Test subtracts() started.
        ✔ Test adds() passed after 0.001 seconds.
        ✘ Test subtracts() recorded an issue at MathTests.swift:14:9: Expectation failed: (difference → 1) == 2
        ✘ Test subtracts() failed after 0.002 seconds with 1 issue.
        ✔ Test "divides by a number" passed after 0.001 seconds.
        ✘ Test run with 3 tests in 1 suite failed after 0.004 seconds with 1 issue.
        """

    static let xcTest = """
        Test Suite 'All tests' started at 2026-11-28 10:00:00.000.
        Test Case '-[AppTests.ParserTests testEmpty]' started.
        Test Case '-[AppTests.ParserTests testEmpty]' passed (0.001 seconds).
        Test Case '-[AppTests.ParserTests testNested]' started.
        /Users/me/App/Tests/AppTests/ParserTests.swift:22: error: -[AppTests.ParserTests testNested] : XCTAssertEqual failed: ("2") is not equal to ("3")
        Test Case '-[AppTests.ParserTests testNested]' failed (0.002 seconds).
        Executed 2 tests, with 1 failure (0 unexpected) in 0.003 (0.004) seconds
        """

    static let jest = """
        FAIL src/math.test.js
          Math
            ✓ adds (2 ms)
            ✕ subtracts (3 ms)

          ● Math › subtracts

            expect(received).toBe(expected) // Object.is equality

            Expected: 2
            Received: 1

        Tests:       1 failed, 4 passed, 5 total
        Time:        0.5 s
        """

    static let vitest = """
         ❯ src/math.test.ts (2 tests | 1 failed) 4ms
           × math > subtracts 2ms
         FAIL  src/math.test.ts > math > subtracts
        AssertionError: expected 1 to be 2 // Object.is equality
         Test Files  1 failed (1)
              Tests  1 failed | 1 passed (2)
        """

    static let cargo = """
        running 3 tests
        test tests::adds ... ok
        test tests::divides ... ok
        test tests::subtracts ... FAILED

        failures:

        ---- tests::subtracts stdout ----
        thread 'tests::subtracts' panicked at src/lib.rs:20:9:
        assertion `left == right` failed
          left: 1
         right: 2

        failures:
            tests::subtracts

        test result: FAILED. 2 passed; 1 failed; 0 ignored; 0 measured; 0 filtered out; finished in 0.00s
        """

    static let go = """
        === RUN   TestAdd
        --- PASS: TestAdd (0.00s)
        === RUN   TestSubtract
            math_test.go:14: got 1, want 2
        --- FAIL: TestSubtract (0.00s)
        FAIL
        FAIL\texample.com/m\t0.002s
        """

    static let pytest = """
        ============================= test session starts ==============================
        collected 3 items

        tests/test_math.py ..F                                                   [100%]

        =========================== short test summary info ============================
        FAILED tests/test_math.py::test_subtract - assert 1 == 2
        ========================= 1 failed, 2 passed in 0.03s ==========================
        """

    static func lines(_ text: String) -> [String] {
        text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }
}
