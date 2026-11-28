import Foundation

extension FleetBriefing {
    public static let neverStarted = "The task never started, so there is no branch to open it from."

    public static func noun(_ kind: ForgeKind?) -> String {
        kind == .gitLab ? "Merge Request" : "Pull Request"
    }

    static func pullRequestAction(forge: FleetForge?, outcome: FleetOutcome, workspace: Workspace?, url: String?) -> FleetPullRequestAction {
        if let existing = forge?.pullRequest { return .existing(existing) }
        if let url { return .unavailable("A draft is already open at \(url).") }
        guard let workspace else { return .unavailable(neverStarted) }
        guard workspace.state != .archived else {
            return .unavailable("The workspace is archived, so there is no branch to open it from.")
        }
        guard let forge else { return .unavailable("UplinkDev is still reading where this project is hosted.") }
        switch forge.kind {
        case nil:
            return .unavailable("This project has no GitHub or GitLab remote to open it on, and nowhere to push the branch.")
        case .bitbucket:
            return .unavailable("UplinkDev opens a Bitbucket pull request through the agent, with bkt pr create.")
        case .gitHub, .gitLab:
            switch outcome {
            case .running, .queued, .needsOwner:
                return .unavailable("The task is still running.")
            case .succeeded, .failed, .blocked, .cancelled, .agentFinished, .agentFailed:
                return .create("Create \(noun(forge.kind))")
            }
        }
    }

    static func pullRequestLine(forge: FleetForge?, outcome: FleetOutcome, workspace: Workspace?, result: QueuedTaskResult?) -> String {
        if let existing = forge?.pullRequest {
            let checks = existing.checksSummary.isEmpty ? existing.checks.rawValue : existing.checksSummary
            return "#\(existing.number) \(existing.isDraft ? "draft" : existing.state.lowercased()), checks \(checks)"
        }
        if let url = result?.pullRequestURL { return "Draft opened: \(url)" }
        if let trouble = result?.pullRequestTrouble { return "The draft could not be opened: \(trouble)" }
        switch pullRequestAction(forge: forge, outcome: outcome, workspace: workspace, url: nil) {
        case .existing, .create: return "No \(noun(forge?.kind).lowercased()) yet"
        case .unavailable(let reason): return reason
        }
    }

    public static func pullRequestBody(task: QueuedTask, result: QueuedTaskResult?, extra: String?) -> String {
        pullRequestBody(prompt: task.prompt, diff: result?.diff, test: testBadge(task, result: result), review: result?.review?.sentence, extra: extra)
    }

    public static func pullRequestTitle(_ row: FleetRow) -> String {
        let title = QueuedTask.title(of: row.prompt)
        return title.isEmpty ? row.workspace : title
    }

    public static func pullRequestBody(row: FleetRow, extra: String?) -> String {
        pullRequestBody(prompt: row.prompt, diff: row.diff, test: row.test, review: row.reviewLine, extra: extra)
    }

    public static func pullRequestBody(prompt: String, diff: QueueDiffStat?, test: FleetTestBadge, review: String?, extra: String?) -> String {
        var sections = ["## Task\n\n" + prompt.trimmingCharacters(in: .whitespacesAndNewlines)]
        sections.append("## Changes\n\n" + diffLine(diff) + ".")
        switch test {
        case .passed(let command):
            sections.append("## Verification\n\n`\(command)` passed.")
        case .failed(let command, let ending, let tail):
            var text = "## Verification\n\n`\(command)` failed: \(ending)."
            if !tail.isEmpty { text += "\n\n```\n\(tail)\n```" }
            sections.append(text)
        case .notRun:
            sections.append("## Verification\n\nNo verification command was run.")
        }
        if let review { sections.append("## Review\n\n" + review) }
        if let extra, !extra.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            sections.append(extra.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        sections.append("Opened as a draft by UplinkDev's overnight queue.")
        return sections.joined(separator: "\n\n")
    }
}

public enum FleetPullRequest {
    public static func open(in workspace: Workspace, title: String, body: String) async -> Result<String, QueueRefusal> {
        let kind = await Forge.repository(forDirectory: workspace.path)?.kind
        guard kind == .gitHub || kind == .gitLab else {
            return .failure(QueueRefusal("This project is not on GitHub or GitLab, so UplinkDev cannot open it here."))
        }
        do {
            if kind == .gitHub, let branch = try await Git.currentBranch(of: workspace.path),
               !(await GitHub.hasRemoteBranch(branch, worktree: workspace.path)) {
                try await GitHub.push(worktree: workspace.path, branch: branch, setUpstream: true, timeout: .seconds(120))
            }
            let opened = try await ForgePullRequests.create(
                worktree: workspace.path, base: workspace.baseBranch, title: title, body: body, draft: true
            )
            return .success(opened.url)
        } catch {
            return .failure(QueueRefusal(error.readableMessage))
        }
    }
}
