import Foundation
import Testing
@testable import Core

@Suite("Native project commands", .scratchDirectory)
struct NativeProjectCommandTests {
    private func project(_ files: [String: String]) throws -> String {
        let root = TestScratch.unique("native-project")
        for (name, text) in files {
            let path = root + "/" + name
            try FileManager.default.createDirectory(
                atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true
            )
            try text.write(toFile: path, atomically: true, encoding: .utf8)
        }
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        return root
    }

    private func test(_ files: [String: String]) throws -> NativeProjectCommand? {
        let root = try project(files)
        return NativeProjectCommand.test(in: root, settingsPaths: SettingsLoader.repoPaths(repo: root))
    }

    private func check(_ files: [String: String]) throws -> [String] {
        let root = try project(files)
        return NativeProjectCommand.check(in: root, settingsPaths: SettingsLoader.repoPaths(repo: root)).map(\.command)
    }

    @Test("the test command is found from the project's own files")
    func detection() throws {
        #expect(try test(["Package.swift": ""])?.command == "swift test")
        #expect(try test(["package.json": #"{"scripts":{"test":"vitest run"}}"#, "pnpm-lock.yaml": ""])?.command == "pnpm test")
        #expect(try test(["package.json": #"{"scripts":{"test":"jest"}}"#, "yarn.lock": ""])?.command == "yarn test")
        #expect(try test(["package.json": #"{"scripts":{"test":"jest"}}"#, "bun.lock": ""])?.command == "bun test")
        #expect(try test(["package.json": #"{"scripts":{"test":"jest"}}"#])?.command == "npm test")
        #expect(try test(["package.json": #"{"scripts":{"test":"echo \"Error: no test specified\" && exit 1"}}"#]) == nil)
        #expect(try test(["Cargo.toml": ""])?.command == "cargo test")
        #expect(try test(["go.mod": ""])?.command == "go test -v ./...")
        #expect(try test(["pyproject.toml": "", "uv.lock": ""])?.command == "uv run pytest")
        #expect(try test(["pyproject.toml": ""])?.command == "python3 -m pytest")
        #expect(try test(["Makefile": "build:\n\tcc a.c\ntest: build\n\t./a\n"])?.command == "make test")
        #expect(try test(["Makefile": "build:\n\tcc a.c\n"]) == nil)
        #expect(try test(["README.md": ""]) == nil)
    }

    @Test("scripts.test in the project's settings wins, and the local file over the shared one")
    func ownerCommand() throws {
        let shared = try test([
            "Package.swift": "",
            ".uplinkdev/settings.toml": "[scripts]\ntest = \"./Tools/test-core.sh\"\n",
        ])
        #expect(shared == NativeProjectCommand(
            command: "./Tools/test-core.sh", format: .any, source: "scripts.test in .uplinkdev/settings.toml"
        ))
        let local = try test([
            ".uplinkdev/settings.toml": "[scripts]\ntest = \"make test\"\n",
            ".uplinkdev/settings.local.toml": "[scripts]\ntest = \"make quick\"\n",
        ])
        #expect(local?.command == "make quick")
    }

    @Test("the check is found the same way, or set with scripts.check")
    func checks() throws {
        #expect(try check(["Package.swift": ""]) == ["swift build"])
        #expect(try check(["tsconfig.json": "{}", "eslint.config.js": "", "pnpm-lock.yaml": ""])
            == ["pnpm exec tsc --noEmit --pretty false", "pnpm exec eslint -f json ."])
        #expect(try check(["tsconfig.json": "{}"]) == ["npx --no-install tsc --noEmit --pretty false"])
        #expect(try check(["Cargo.toml": ""]) == ["cargo check --message-format=short"])
        #expect(try check(["go.mod": ""]) == ["go vet ./..."])
        #expect(try check([".uplinkdev/settings.toml": "[scripts]\ncheck = \"make lint\"\n", "Package.swift": ""]) == ["make lint"])
        #expect(try check(["README.md": ""]).isEmpty)
    }

    @Test("a filter is quoted and passed to the runner's own option")
    func filters() {
        #expect(NativeCheckTools.filterArguments("Parser", format: .swift) == " --filter 'Parser'")
        #expect(NativeCheckTools.filterArguments("TestAdd", format: .go) == " -run 'TestAdd'")
        #expect(NativeCheckTools.filterArguments("add", format: .pytest) == " -k 'add'")
        #expect(NativeCheckTools.filterArguments("it's", format: .javaScript) == #" -- 'it'\''s'"#)
    }
}
