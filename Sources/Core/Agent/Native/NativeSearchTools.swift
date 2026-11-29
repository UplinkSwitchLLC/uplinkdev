import Foundation

public enum NativeSearchTools {
    public static let globLimit = 1_000
    public static let grepLineLimit = 1_000
    public static let grepByteLimit = 64_000
    public static let walkLimit = 200_000
    public static let searchTimeout = Duration.seconds(60)
    public static let contextLimit = 10

    public enum Backend: Sendable, Hashable {
        case ripgrep(String)
        case gitGrep
        case swift
    }

    public static func glob(
        _ input: JSONValue, in scope: NativeWorktreeScope, limits: NativeToolLimits = .standard
    ) async throws -> NativeToolOutcome {
        let pattern = try NativeToolInput.required(input, "pattern")
        let base = try scope.resolve(NativeToolInput.string(input, "path") ?? ".")
        guard let matcher = globExpression(pattern) else {
            throw NativeToolFailure("\(pattern) is not a glob this tool can read.")
        }
        let matches = await files(under: base, in: scope).filter { matches(matcher, $0) }.sorted()
        guard !matches.isEmpty else { return NativeToolOutcome(text: "No files match \(pattern).") }
        var out = matches.prefix(limits.globPaths).joined(separator: "\n")
        if matches.count > limits.globPaths {
            out += "\n[Showed \(limits.globPaths) of \(matches.count) paths. Narrow the pattern or the path to see the rest.]"
        }
        return NativeToolOutcome(text: out)
    }

    public static func backend() -> Backend {
        if let ripgrep = Shell.which("rg") { return .ripgrep(ripgrep) }
        if Shell.which("git") != nil { return .gitGrep }
        return .swift
    }

    public static func grep(
        _ input: JSONValue, in scope: NativeWorktreeScope, backend chosen: Backend? = nil,
        limits: NativeToolLimits = .standard
    ) async throws -> NativeToolOutcome {
        let pattern = try NativeToolInput.required(input, "pattern")
        let target = try scope.resolve(NativeToolInput.string(input, "path") ?? ".")
        let glob = NativeToolInput.string(input, "glob").flatMap { $0.isEmpty ? nil : $0 }
        let ignoringCase = NativeToolInput.flag(input, "case_insensitive")
        let context = min(max(0, NativeToolInput.integer(input, "context") ?? 0), contextLimit)
        let relativeTarget = scope.relative(target)
        var engine = chosen ?? backend()
        if case .gitGrep = engine, !(await Git.isRepository(scope.root)) { engine = .swift }

        let lines: [String]
        switch engine {
        case .ripgrep(let path):
            var arguments = ["--line-number", "--no-heading", "--color", "never", "--with-filename"]
            if ignoringCase { arguments.append("--ignore-case") }
            if context > 0 { arguments += ["--context", String(context)] }
            if let glob { arguments += ["--glob", glob] }
            arguments += ["--regexp", pattern, "--", relativeTarget]
            lines = try await searched(path, arguments, in: scope)
        case .gitGrep:
            var arguments = ["grep", "--untracked", "--line-number", "-I", "--extended-regexp", "--no-color"]
            if ignoringCase { arguments.append("--ignore-case") }
            if context > 0 { arguments += ["--context", String(context)] }
            arguments += ["-e", pattern, "--"]
            arguments.append(glob.map { relativeTarget == "." ? ":(glob)**/\($0)" : ":(glob)\(relativeTarget)/**/\($0)" } ?? relativeTarget)
            lines = try await searched("git", arguments, in: scope)
        case .swift:
            lines = try await swiftSearch(
                pattern: pattern, target: target, glob: glob, ignoringCase: ignoringCase, context: context, in: scope,
                lineLimit: limits.grepLines
            )
        }
        return bounded(lines, pattern: pattern, limits: limits)
    }

    static func bounded(_ lines: [String], pattern: String, limits: NativeToolLimits = .standard) -> NativeToolOutcome {
        guard !lines.isEmpty else { return NativeToolOutcome(text: "No matches for \(pattern).") }
        var out = ""
        var shown = 0
        for line in lines.prefix(limits.grepLines) {
            let cut = line.count > NativeFileTools.lineCharacterLimit ? String(line.prefix(NativeFileTools.lineCharacterLimit)) : line
            if out.utf8.count + cut.utf8.count + 1 > limits.grepBytes { break }
            out += (shown == 0 ? "" : "\n") + cut
            shown += 1
        }
        if shown < lines.count {
            out += "\n[Showed \(shown) of \(lines.count) lines. Narrow the pattern, the path or the glob to see the rest.]"
        }
        return NativeToolOutcome(text: out)
    }

    private static func searched(_ executable: String, _ arguments: [String], in scope: NativeWorktreeScope) async throws -> [String] {
        let result = try await Shell.run(
            executable, arguments, cwd: scope.root, env: ["GIT_OPTIONAL_LOCKS": "0"], timeout: searchTimeout,
            outputLimit: 16 * 1_024 * 1_024
        )
        if result.status == 1 { return [] }
        guard result.ok else {
            let complaint = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw NativeToolFailure(complaint.isEmpty ? "The search stopped with status \(result.status)." : complaint)
        }
        return result.lines.map { $0.hasPrefix("./") ? String($0.dropFirst(2)) : $0 }
    }

    private static func swiftSearch(
        pattern: String, target: URL, glob: String?, ignoringCase: Bool, context: Int, in scope: NativeWorktreeScope,
        lineLimit: Int
    ) async throws -> [String] {
        let expression: NSRegularExpression
        do {
            expression = try NSRegularExpression(pattern: pattern, options: ignoringCase ? [.caseInsensitive] : [])
        } catch {
            throw NativeToolFailure("\(pattern) is not a regular expression this search can read.")
        }
        let matcher = glob.flatMap(globExpression)
        var isDirectory: ObjCBool = false
        FileManager.default.fileExists(atPath: target.path, isDirectory: &isDirectory)
        let candidates = isDirectory.boolValue
            ? await files(under: target, in: scope).map { (target.appending(path: $0), $0) }
            : [(target, target.lastPathComponent)]
        var out: [String] = []
        for (url, relative) in candidates {
            if let matcher, !matches(matcher, relative), !matches(matcher, url.lastPathComponent) { continue }
            guard let data = try? Data(contentsOf: url), !data.prefix(8_192).contains(0) else { continue }
            let lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\n")
            let shownPath = scope.relative(url)
            var printed = Set<Int>()
            for (index, line) in lines.enumerated() where matches(expression, line) {
                for neighbour in max(0, index - context) ... min(lines.count - 1, index + context) where printed.insert(neighbour).inserted {
                    let mark = neighbour == index ? ":" : "-"
                    out.append("\(shownPath)\(mark)\(neighbour + 1)\(mark)\(lines[neighbour])")
                }
                if out.count > lineLimit { return out }
            }
        }
        return out
    }

    static func files(under base: URL, in scope: NativeWorktreeScope) async -> [String] {
        let prefix = scope.relative(base)
        if await Git.isRepository(scope.root),
           let listed = try? await Git.run(
               ["ls-files", "--cached", "--others", "--exclude-standard", "-z", "--", prefix],
               in: scope.root, timeout: searchTimeout
           ), listed.ok {
            let inside = prefix == "." ? "" : prefix + "/"
            return listed.stdout.split(separator: "\0").compactMap { entry in
                let path = String(entry)
                guard path.hasPrefix(inside), FileManager.default.fileExists(atPath: scope.root + "/" + path) else { return nil }
                return String(path.dropFirst(inside.count))
            }
        }
        guard let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
        var out: [String] = []
        let start = base.standardizedFileURL.resolvingSymlinksInPath().path
        while let url = walker.nextObject() as? URL, out.count < walkLimit {
            if url.lastPathComponent == ".git" {
                walker.skipDescendants()
                continue
            }
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            let path = url.standardizedFileURL.resolvingSymlinksInPath().path
            guard path.hasPrefix(start + "/") else { continue }
            out.append(String(path.dropFirst(start.count + 1)))
        }
        return out
    }

    public static func globExpression(_ pattern: String) -> NSRegularExpression? {
        var expression = "^"
        var characters = Array(pattern.hasPrefix("./") ? String(pattern.dropFirst(2)) : pattern)[...]
        var braces = 0
        while let character = characters.popFirst() {
            switch character {
            case "*":
                if characters.first == "*" {
                    characters.removeFirst()
                    if characters.first == "/" {
                        characters.removeFirst()
                        expression += "(?:.*/)?"
                    } else {
                        expression += ".*"
                    }
                } else {
                    expression += "[^/]*"
                }
            case "?": expression += "[^/]"
            case "{":
                braces += 1
                expression += "(?:"
            case "}" where braces > 0:
                braces -= 1
                expression += ")"
            case "," where braces > 0: expression += "|"
            case "[":
                expression += "["
                while let inside = characters.popFirst(), inside != "]" {
                    expression += inside == "!" && expression.hasSuffix("[") ? "^" : (inside == "\\" ? "\\\\" : String(inside))
                }
                expression += "]"
            default:
                expression += NSRegularExpression.escapedPattern(for: String(character))
            }
        }
        guard braces == 0 else { return nil }
        return try? NSRegularExpression(pattern: expression + "$")
    }

    static func matches(_ expression: NSRegularExpression, _ text: String) -> Bool {
        expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }
}
