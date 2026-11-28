import Foundation

public enum VisualCheckUpload {
    static let executable = "glab"
    static let timeout = Duration.seconds(60)
    static let quiet = [
        "GLAB_CHECK_UPDATE": "false",
        "GLAB_SHOW_WHATS_NEW": "false",
        "GLAB_NO_PROMPT": "true",
        "GLAB_COLOR": "never",
        "NO_COLOR": "1",
    ]

    @TaskLocal static var commandOverride: (@Sendable ([String], String) async throws -> ShellResult)?

    public static func confirmation(count: Int, forge: VisualCheckForge) -> String? {
        guard case .gitLab(let host, let project) = forge else { return nil }
        let pictures = count == 1 ? "1 picture" : "\(count) pictures"
        return "This uploads \(pictures) of your screen to \(project) on \(host). Anyone who can open that project "
            + "can open them by their link, and GitLab keeps them after the merge request is closed. The report with "
            + "their links is then copied for the \(forge.pullRequestNoun) description."
    }

    static func encoded(_ project: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return project.addingPercentEncoding(withAllowedCharacters: allowed) ?? project
    }

    static func arguments(host: String, project: String, file: String) -> [String] {
        [
            "api", "--hostname", host, "--method", "POST",
            "projects/\(encoded(project))/uploads",
            "--form", "file=@\(file)",
        ]
    }

    static func markdown(from output: String) -> String? {
        guard let data = output.data(using: .utf8),
              let value = try? JSONDecoder().decode(JSONValue.self, from: data),
              let markdown = value.objectValue?["markdown"]?.stringValue,
              markdown.hasPrefix("!["), !markdown.contains("\n"), !markdown.contains("|")
        else { return nil }
        return markdown
    }

    public static func upload(
        _ paths: [String], to forge: VisualCheckForge, in worktree: String
    ) async -> Result<[String: String], PaneRefusal> {
        guard case .gitLab(let host, let project) = forge else {
            return .failure(PaneRefusal(
                "Only GitLab takes pictures for a description from its command line tool. Nothing was uploaded."
            ))
        }
        var uploaded: [String: String] = [:]
        for path in paths {
            let arguments = arguments(host: host, project: project, file: path)
            do {
                let result = try await run(arguments, in: worktree)
                guard result.ok, let markdown = markdown(from: result.stdout) else {
                    let reason = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                    return .failure(PaneRefusal(
                        "GitLab did not take \((path as NSString).lastPathComponent)"
                            + (reason.isEmpty ? "." : ": \(reason)") + " \(uploaded.count) of \(paths.count) were uploaded."
                    ))
                }
                uploaded[path] = markdown
            } catch {
                return .failure(PaneRefusal(
                    "\(executable) could not be run: \(error.localizedDescription). \(uploaded.count) of \(paths.count) were uploaded."
                ))
            }
        }
        return .success(uploaded)
    }

    private static func run(_ arguments: [String], in worktree: String) async throws -> ShellResult {
        if let commandOverride { return try await commandOverride(arguments, worktree) }
        return try await Shell.run(executable, arguments, cwd: worktree, env: quiet, timeout: timeout)
    }
}
