import Foundation

public struct NativeTestReport: Sendable, Hashable {
    public struct Failure: Sendable, Hashable {
        public var name: String
        public var firstError: String

        public init(name: String, firstError: String = "") {
            self.name = name
            self.firstError = firstError
        }
    }

    public static let failureLimit = 30
    public static let errorCharacterLimit = 300
    public static let tailLineLimit = 40
    public static let tailCharacterLimit = 6_000

    public var passed: Int?
    public var failed: Int?
    public var failures: [Failure]

    public init(passed: Int? = nil, failed: Int? = nil, failures: [Failure] = []) {
        self.passed = passed
        self.failed = failed
        self.failures = failures
    }

    public var isEmpty: Bool { passed == nil && failed == nil && failures.isEmpty }

    public static func parse(_ lines: [String], format: NativeProjectCommand.Format) -> NativeTestReport {
        switch format {
        case .swift: return swift(lines)
        case .javaScript: return javaScript(lines)
        case .cargo: return cargo(lines)
        case .go: return go(lines)
        case .pytest: return pytest(lines)
        case .typeScript, .eslintJSON: return NativeTestReport()
        case .any:
            for parser in [swift, cargo, go, pytest, javaScript] {
                let report = parser(lines)
                if !report.isEmpty { return report }
            }
            return NativeTestReport()
        }
    }

    public static func swift(_ lines: [String]) -> NativeTestReport {
        var report = NativeTestReport()
        var seen: [String: Int] = [:]
        func fail(_ name: String, _ error: String) {
            if let index = seen[name] {
                if report.failures[index].firstError.isEmpty { report.failures[index].firstError = error }
                return
            }
            seen[name] = report.failures.count
            report.failures.append(Failure(name: name, firstError: error))
        }
        var xcPassed = 0
        var xcFailed = 0
        var sawXC = false
        var testingFailed = 0
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let run = line.firstMatch(of: /^\S+ Test run with (\d+) tests? (?:in \d+ suites? )?(passed|failed)/) {
                let total = Int(run.1) ?? 0
                let failing = run.2 == "failed" ? max(testingFailed, 1) : 0
                report.passed = (report.passed ?? 0) + total - failing
                report.failed = (report.failed ?? 0) + failing
            } else if let issue = line.firstMatch(of: /^\S+ Test (.+?) recorded an issue at (\S+): (.*)$/) {
                fail(String(issue.1), "\(issue.2): \(issue.3)")
            } else if let failedTest = line.firstMatch(of: /^\S+ Test (.+?) failed after\s/) {
                testingFailed += 1
                fail(String(failedTest.1), "")
            } else if let xcError = line.firstMatch(of: /^(.+?:\d+): error: -\[(\S+) (\S+)\] : (.*)$/) {
                fail("\(xcError.2).\(xcError.3)", "\(xcError.1): \(xcError.4)")
            } else if let xcCase = line.firstMatch(of: /^Test Case '-\[(\S+) (\S+)\]' (passed|failed)/) {
                sawXC = true
                if xcCase.3 == "passed" {
                    xcPassed += 1
                } else {
                    xcFailed += 1
                    fail("\(xcCase.1).\(xcCase.2)", "")
                }
            }
        }
        if sawXC {
            report.passed = (report.passed ?? 0) + xcPassed
            report.failed = (report.failed ?? 0) + xcFailed
        }
        return report
    }

    public static func javaScript(_ lines: [String]) -> NativeTestReport {
        var report = NativeTestReport()
        var current: Int?
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let jest = line.firstMatch(of: /^● (.+ › .+|[^\s].*)$/), !line.hasPrefix("● Test suite failed") {
                report.failures.append(Failure(name: String(jest.1)))
                current = report.failures.count - 1
            } else if let vitest = line.firstMatch(of: /^FAIL +(.+ > .+?)(?: \d+ms)?$/) {
                let name = String(vitest.1)
                if !report.failures.contains(where: { $0.name == name }) {
                    report.failures.append(Failure(name: name))
                    current = report.failures.count - 1
                }
            } else if let jestCounts = line.firstMatch(of: /^Tests:\s+(.*)\btotal$/) {
                report.passed = count(in: String(jestCounts.1), word: "passed")
                report.failed = count(in: String(jestCounts.1), word: "failed") ?? 0
            } else if let vitestCounts = line.firstMatch(of: /^Tests\s+(.*)\(\d+\)$/) {
                report.passed = count(in: String(vitestCounts.1), word: "passed")
                report.failed = count(in: String(vitestCounts.1), word: "failed") ?? 0
            } else if let index = current, report.failures[index].firstError.isEmpty, isErrorLine(line) {
                report.failures[index].firstError = line
            }
        }
        return report
    }

    public static func cargo(_ lines: [String]) -> NativeTestReport {
        var report = NativeTestReport()
        var current: Int?
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let summary = line.firstMatch(of: /^test result: \w+\. (\d+) passed; (\d+) failed/) {
                report.passed = (report.passed ?? 0) + (Int(summary.1) ?? 0)
                report.failed = (report.failed ?? 0) + (Int(summary.2) ?? 0)
            } else if let failed = line.firstMatch(of: /^test (\S+) \.\.\. FAILED$/) {
                if !report.failures.contains(where: { $0.name == String(failed.1) }) {
                    report.failures.append(Failure(name: String(failed.1)))
                }
            } else if let stdout = line.firstMatch(of: /^---- (\S+) stdout ----$/) {
                current = report.failures.firstIndex { $0.name == String(stdout.1) }
            } else if let index = current, !line.isEmpty {
                let error = report.failures[index].firstError
                if error.isEmpty {
                    report.failures[index].firstError = line
                } else {
                    if error.hasSuffix(":") { report.failures[index].firstError = error + " " + line }
                    current = nil
                }
            }
        }
        return report
    }

    public static func go(_ lines: [String]) -> NativeTestReport {
        var report = NativeTestReport()
        var current: Int?
        var passed = 0
        var failed = 0
        var counted = false
        var pending: [String: String] = [:]
        var running: String?
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let run = line.firstMatch(of: /^=== RUN\s+(\S+)$/) {
                running = String(run.1)
            } else if let outcome = line.firstMatch(of: /^--- (PASS|FAIL): (\S+)/) {
                counted = true
                current = nil
                if outcome.1 == "PASS" {
                    passed += 1
                } else {
                    failed += 1
                    let name = String(outcome.2)
                    report.failures.append(Failure(name: name, firstError: pending[name] ?? ""))
                    current = report.failures.count - 1
                }
            } else if line.hasPrefix("FAIL") || line.hasPrefix("ok ") || line.hasPrefix("PASS") {
                current = nil
            } else if line.firstMatch(of: /^\S+\.go:\d+:\s/) != nil {
                if let index = current, report.failures[index].firstError.isEmpty {
                    report.failures[index].firstError = line
                } else if let running, pending[running] == nil {
                    pending[running] = line
                }
            }
        }
        if counted {
            report.passed = passed
            report.failed = failed
        }
        return report
    }

    public static func pytest(_ lines: [String]) -> NativeTestReport {
        var report = NativeTestReport()
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let failed = line.firstMatch(of: /^(?:FAILED|ERROR) (\S+)(?: - (.*))?$/) {
                report.failures.append(Failure(name: String(failed.1), firstError: failed.2.map(String.init) ?? ""))
            } else if line.hasPrefix("="), line.firstMatch(of: /\d+ (passed|failed)/) != nil {
                report.passed = count(in: line, word: "passed") ?? 0
                report.failed = (count(in: line, word: "failed") ?? 0) + (count(in: line, word: "error") ?? 0)
                    + (count(in: line, word: "errors") ?? 0)
            }
        }
        return report
    }

    static func count(in text: String, word: String) -> Int? {
        let tokens = text.split { !$0.isLetter && !$0.isNumber }
        for (index, token) in tokens.enumerated() where index > 0 && token == word {
            if let number = Int(tokens[index - 1]) { return number }
        }
        return nil
    }

    static func isErrorLine(_ line: String) -> Bool {
        line.firstMatch(of: /(Error|Expected|expected|assert|Assert|received|Received)/) != nil
    }

    public func rendered(command: String, capture: NativeCommandCapture) -> NativeToolOutcome {
        var out: [String] = []
        let status: String
        switch capture.ending {
        case .exited(let code): status = code == 0 ? "passed" : "failed with exit status \(code)"
        case .timedOut: status = "was stopped at its time limit"
        case .failed(let message): status = "could not run: \(message)"
        }
        out.append("\(command) \(status).")
        if passed != nil || failed != nil {
            out.append("Passed: \(passed.map(String.init) ?? "unknown"). Failed: \(failed.map(String.init) ?? "unknown").")
        }
        if !failures.isEmpty {
            out.append("Failing tests:")
            for failure in failures.prefix(Self.failureLimit) {
                let error = failure.firstError.isEmpty ? "" : ": " + String(failure.firstError.prefix(Self.errorCharacterLimit))
                out.append("- \(failure.name)\(error)")
            }
            if failures.count > Self.failureLimit {
                out.append("[and \(failures.count - Self.failureLimit) more failing tests]")
            }
        }
        if !capture.succeeded || isEmpty {
            out.append("Last lines of the output:")
            out.append(Self.tail(capture))
        }
        return NativeToolOutcome(text: out.joined(separator: "\n"), isError: !capture.succeeded)
    }

    static func tail(_ capture: NativeCommandCapture) -> String {
        let every = capture.everyKeptLine
        var kept = Array(every.suffix(tailLineLimit))
        var text = kept.joined(separator: "\n")
        while text.count > tailCharacterLimit, kept.count > 1 {
            kept.removeFirst()
            text = kept.joined(separator: "\n")
        }
        if text.count > tailCharacterLimit { text = String(text.suffix(tailCharacterLimit)) }
        return text.isEmpty ? "(no output)" : text
    }
}
