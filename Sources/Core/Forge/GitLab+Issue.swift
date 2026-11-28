import Foundation

public extension GitLab {
    static func createIssue(
        project: String,
        title: String,
        body: String,
        labels: [String],
        images: [String] = []
    ) async -> Result<FiledIssue, IssueFailure> {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("issue-\(UUID().uuidString).md")
        defer { try? FileManager.default.removeItem(at: file) }

        do {
            try body.write(to: file, atomically: true, encoding: .utf8)
        } catch {
            return .failure(.refused("UplinkDev could not write the report to a file to send."))
        }

        let outcome = await filed(
            project: project, title: title, bodyFile: file.path, labels: labels, images: images
        )
        guard case .failure(.refused(let said)) = outcome, !images.isEmpty, cannotAttach(said) else {
            return outcome
        }

        return await filed(
            project: project, title: title, bodyFile: file.path, labels: labels, images: []
        ).map {
            FiledIssue(number: $0.number, url: $0.url, attachments: .notAttached(images.count))
        }
    }

    internal static func issueArguments(
        project: String, title: String, bodyFile: String, labels: [String], images: [String]
    ) -> [String] {
        var arguments = [
            "issue", "create", "--repo", "https://\(GitLabHosts.cloud)/\(project)", "--title", title,
            "--description-file", bodyFile, "--yes",
        ]
        for label in labels { arguments += ["--label", label] }
        for image in images { arguments += ["--attach", image] }
        return arguments
    }

    private static func filed(
        project: String, title: String, bodyFile: String, labels: [String], images: [String]
    ) async -> Result<FiledIssue, IssueFailure> {
        let arguments = issueArguments(
            project: project, title: title, bodyFile: bodyFile, labels: labels, images: images
        )
        guard let result = try? await run(
            arguments, directory: AgentScratchDirectory.current(), timeout: .seconds(180)
        ) else {
            return .failure(
                .unanswered(
                    "glab did not answer in time. Check \(project) on GitLab before sending again, "
                        + "in case the issue was opened after all."
                )
            )
        }

        let said = result.stderr.isEmpty ? result.stdout : result.stderr
        guard let filed = issue(in: result.stdout, of: project) else {
            return .failure(.refused(said.isEmpty ? "glab said nothing at all." : said))
        }

        return .success(
            FiledIssue(
                number: filed.number,
                url: filed.url,
                attachments: attachments(of: images.count, uploaded: result.ok)
            )
        )
    }

    private static func attachments(of count: Int, uploaded: Bool) -> IssueAttachments {
        guard count > 0 else { return .none }
        return uploaded ? .attached(count) : .partly(count)
    }

    internal static func issue(in output: String, of project: String) -> (number: Int, url: URL)? {
        for line in output.components(separatedBy: .newlines).reversed() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: trimmed), url.scheme == "https",
                  url.host?.lowercased() == GitLabHosts.cloud,
                  let number = Int(url.lastPathComponent), number > 0,
                  url.path == "/\(project)/-/issues/\(number)"
            else { continue }
            return (number, url)
        }
        return nil
    }

    internal static func cannotAttach(_ said: String) -> Bool {
        let lowered = said.lowercased()
        guard lowered.contains("attach") else { return false }
        return lowered.contains("unknown flag") || lowered.contains("unknown shorthand")
    }
}
