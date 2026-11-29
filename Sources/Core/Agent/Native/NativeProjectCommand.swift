import Foundation

public struct NativeProjectCommand: Sendable, Hashable {
    public enum Format: String, Sendable, Hashable, CaseIterable {
        case swift
        case javaScript
        case cargo
        case go
        case pytest
        case typeScript
        case eslintJSON
        case any
    }

    public static let testKey = "scripts.test"
    public static let checkKey = "scripts.check"

    public var command: String
    public var format: Format
    public var source: String

    public init(command: String, format: Format, source: String) {
        self.command = command
        self.format = format
        self.source = source
    }

    public static func test(in root: String, settingsPaths: [String]? = nil) -> NativeProjectCommand? {
        if let stated = stated(testKey, in: root, paths: settingsPaths) { return stated }
        let files = Probe(root: root)
        if files.has("Package.swift") { return NativeProjectCommand(command: "swift test", format: .swift, source: "Package.swift") }
        if let script = files.packageScript("test"), !isNpmPlaceholder(script) {
            return NativeProjectCommand(
                command: "\(files.packageManager) test", format: .javaScript, source: "package.json scripts.test"
            )
        }
        if files.has("Cargo.toml") { return NativeProjectCommand(command: "cargo test", format: .cargo, source: "Cargo.toml") }
        if files.has("go.mod") { return NativeProjectCommand(command: "go test -v ./...", format: .go, source: "go.mod") }
        if let python = files.pythonProject {
            let runner = files.has("uv.lock") ? "uv run pytest" : files.has("poetry.lock") ? "poetry run pytest" : "python3 -m pytest"
            return NativeProjectCommand(command: runner, format: .pytest, source: python)
        }
        if files.makeTarget("test") { return NativeProjectCommand(command: "make test", format: .any, source: "Makefile test target") }
        return nil
    }

    public static func check(in root: String, settingsPaths: [String]? = nil) -> [NativeProjectCommand] {
        if let stated = stated(checkKey, in: root, paths: settingsPaths) { return [stated] }
        let files = Probe(root: root)
        if files.has("Package.swift") {
            return [NativeProjectCommand(command: "swift build", format: .swift, source: "Package.swift")]
        }
        var steps: [NativeProjectCommand] = []
        let runner = files.packageRunner
        if files.has("tsconfig.json") {
            steps.append(NativeProjectCommand(
                command: "\(runner) tsc --noEmit --pretty false", format: .typeScript, source: "tsconfig.json"
            ))
        }
        if let config = files.eslintConfig {
            steps.append(NativeProjectCommand(command: "\(runner) eslint -f json .", format: .eslintJSON, source: config))
        }
        if !steps.isEmpty { return steps }
        if files.has("Cargo.toml") {
            return [NativeProjectCommand(command: "cargo check --message-format=short", format: .cargo, source: "Cargo.toml")]
        }
        if files.has("go.mod") { return [NativeProjectCommand(command: "go vet ./...", format: .go, source: "go.mod")] }
        return []
    }

    static func stated(_ key: String, in root: String, paths: [String]?) -> NativeProjectCommand? {
        var found: NativeProjectCommand?
        for path in paths ?? SettingsLoader.candidatePaths(repo: root) {
            guard let document = try? TOML.parseOutlined(contentsOf: path),
                  let command = document.value[key]?.stringValue else { continue }
            let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
            found = trimmed.isEmpty ? nil : NativeProjectCommand(
                command: trimmed, format: .any, source: "\(key) in \(Self.shortened(path, root: root))"
            )
        }
        return found
    }

    static func isNpmPlaceholder(_ script: String) -> Bool {
        script.contains("no test specified")
    }

    private static func shortened(_ path: String, root: String) -> String {
        if path.hasPrefix(root + "/") { return String(path.dropFirst(root.count + 1)) }
        return (path as NSString).abbreviatingWithTildeInPath
    }

    struct Probe {
        let root: String

        func has(_ name: String) -> Bool {
            FileManager.default.fileExists(atPath: (root as NSString).appendingPathComponent(name))
        }

        func text(_ name: String) -> String? {
            try? String(contentsOfFile: (root as NSString).appendingPathComponent(name), encoding: .utf8)
        }

        func packageScript(_ name: String) -> String? {
            guard let text = text("package.json"), let package = JSONValue.parse(text) else { return nil }
            return package["scripts"]?[name]?.stringValue
        }

        var packageManager: String {
            if has("pnpm-lock.yaml") { return "pnpm" }
            if has("yarn.lock") { return "yarn" }
            if has("bun.lockb") || has("bun.lock") { return "bun" }
            return "npm"
        }

        var packageRunner: String {
            switch packageManager {
            case "pnpm": "pnpm exec"
            case "yarn": "yarn"
            case "bun": "bunx"
            default: "npx --no-install"
            }
        }

        var eslintConfig: String? {
            [
                "eslint.config.js", "eslint.config.mjs", "eslint.config.cjs", "eslint.config.ts",
                ".eslintrc", ".eslintrc.js", ".eslintrc.cjs", ".eslintrc.json", ".eslintrc.yml", ".eslintrc.yaml",
            ].first(where: has)
        }

        var pythonProject: String? {
            ["pytest.ini", "pyproject.toml", "setup.cfg", "tox.ini"].first(where: has)
        }

        func makeTarget(_ target: String) -> Bool {
            guard let text = text("Makefile") ?? text("makefile") ?? text("GNUmakefile") else { return false }
            return text.split(separator: "\n").contains { line in
                line.hasPrefix(target + ":") || line.hasPrefix(target + " :")
            }
        }
    }
}
