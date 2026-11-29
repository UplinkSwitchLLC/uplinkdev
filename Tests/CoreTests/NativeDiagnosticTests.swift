import Foundation
import Testing
@testable import Core

@Suite("Native diagnostics parsers")
struct NativeDiagnosticTests {
    @Test("swift build: errors and warnings with columns, duplicates dropped, paths made relative")
    func swiftBuild() {
        let lines = [
            "[3/9] Compiling App Parser.swift",
            "/w/Sources/App/Parser.swift:12:5: error: cannot find 'tokn' in scope",
            "/w/Sources/App/Parser.swift:12:5: error: cannot find 'tokn' in scope",
            "/w/Sources/App/View.swift:3:9: warning: variable 'x' was never used",
            "/w/Sources/App/View.swift:3:9: note: consider replacing with '_'",
        ]
        let rows = NativeDiagnostic.parse(lines, format: .swift, root: "/w")
        #expect(rows.map(\.row) == [
            "Sources/App/Parser.swift:12:5: error: cannot find 'tokn' in scope",
            "Sources/App/View.swift:3:9: warning: variable 'x' was never used",
            "Sources/App/View.swift:3:9: note: consider replacing with '_'",
        ])
    }

    @Test("tsc --noEmit --pretty false")
    func typeScript() {
        let rows = NativeDiagnostic.parse([
            "src/app.ts(4,7): error TS2322: Type 'string' is not assignable to type 'number'.",
            "Found 1 error.",
        ], format: .typeScript, root: "/w")
        #expect(rows == [NativeDiagnostic(
            file: "src/app.ts", line: 4, column: 7, severity: .error,
            message: "Type 'string' is not assignable to type 'number'.", code: "TS2322"
        )])
        #expect(rows.first?.row == "src/app.ts:4:7: error[TS2322]: Type 'string' is not assignable to type 'number'.")
    }

    @Test("ESLint JSON, with noise before the array")
    func eslint() {
        let text = """
            > lint
            [{"filePath":"/w/src/a.js","messages":[{"ruleId":"no-unused-vars","severity":2,"message":"'x' is defined but never used.","line":1,"column":7},{"ruleId":"eqeqeq","severity":1,"message":"Expected '===' and instead saw '=='.","line":3,"column":9}]},{"filePath":"/w/src/b.js","messages":[]}]
            """
        let rows = NativeDiagnostic.parse(NativeTestFixtures.lines(text), format: .eslintJSON, root: "/w")
        #expect(rows.map(\.row) == [
            "src/a.js:1:7: error[no-unused-vars]: 'x' is defined but never used.",
            "src/a.js:3:9: warning[eqeqeq]: Expected '===' and instead saw '=='.",
        ])
    }

    @Test("cargo check --message-format=short keeps the error code")
    func cargo() {
        let rows = NativeDiagnostic.parse([
            "    Checking m v0.1.0 (/w)",
            "src/main.rs:2:5: error[E0425]: cannot find value `y` in this scope",
            "src/main.rs:1:9: warning: unused variable: `x`",
            "error: could not compile `m` (bin \"m\") due to 1 previous error; 1 warning emitted",
        ], format: .cargo, root: "/w")
        #expect(rows.map(\.row) == [
            "src/main.rs:2:5: error[E0425]: cannot find value `y` in this scope",
            "src/main.rs:1:9: warning: unused variable: `x`",
        ])
    }

    @Test("go vet, with and without a column")
    func goVet() {
        let rows = NativeDiagnostic.parse([
            "# example.com/m",
            "vet: ./main.go:12:2: unreachable code",
            "./util.go:3: result of fmt.Sprintf call not used",
        ], format: .go, root: "/w")
        #expect(rows.map(\.row) == ["main.go:12:2: error: unreachable code", "util.go:3: error: result of fmt.Sprintf call not used"])
    }

    @Test("an owner's own check is read as compiler rows or ESLint JSON")
    func anyFormat() {
        #expect(NativeDiagnostic.parse(["a.c:1:2: error: boom"], format: .any, root: "/w").count == 1)
        #expect(NativeDiagnostic.parse([#"[{"filePath":"a.js","messages":[{"severity":2,"message":"m","line":1}]}]"#], format: .any, root: "/w").count == 1)
        #expect(NativeDiagnostic.parse(["all good"], format: .any, root: "/w").isEmpty)
    }

    @Test("a long message is cut in its row")
    func longMessage() {
        let row = NativeDiagnostic(file: "a", line: 1, severity: .error, message: String(repeating: "m", count: 2_000)).row
        #expect(row.count == "a:1: error: ".count + NativeDiagnostic.messageCharacterLimit)
    }
}
