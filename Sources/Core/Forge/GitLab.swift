import Foundation

public enum GitLab {
    public static let executable = "glab"
    public static let notInstalledMessage = "Install the GitLab CLI (glab) to refresh merge requests."
    public static let signedOutMessage = "Sign in to GitLab with glab to refresh merge requests."
    static let quietVariables = [
        "GLAB_CHECK_UPDATE": "false", "GLAB_SHOW_WHATS_NEW": "false",
        "GLAB_NO_PROMPT": "true", "GLAB_COLOR": "never", "NO_COLOR": "1",
    ]

    @TaskLocal static var commandOverride: (@Sendable ([String], String?) async throws -> ShellResult)?

    private struct ReadingKey: Hashable, Sendable {
        let path: String
        let branch: String
        let number: Int?
    }

    private static let readings = SharedReadings<ReadingKey, PullRequestSnapshot?>()

    public static func readingIfHosted(for workspace: Workspace, maxAge: Duration) async -> PullRequestReading? {
        guard await Forge.kind(forDirectory: workspace.path) == .gitLab else { return nil }
        return await readPullRequestAndChecks(for: workspace, maxAge: maxAge)
    }

    public static func readPullRequestAndChecks(for workspace: Workspace, maxAge: Duration) async -> PullRequestReading {
        do {
            return PullRequestReading(try await snapshot(for: workspace, maxAge: maxAge))
        } catch {
            var unread = failure(error)
            unread.forge = .gitLab
            return PullRequestReading(pullRequest: .unavailable(unread), checks: nil)
        }
    }

    static func snapshot(for workspace: Workspace, maxAge: Duration) async throws -> PullRequestSnapshot? {
        let repository = try await connection(in: workspace.path)
        let head = await GitHub.headBranch(of: workspace)
        let key = ReadingKey(path: workspace.path, branch: head, number: workspace.pullRequestNumber)
        return try await readings.value(for: key, notOlderThan: maxAge) {
            guard let chosen = try await mergeRequest(of: workspace, onBranch: head, in: repository),
                  let iid = chosen.iid,
                  let detail = try await mergeRequest(number: iid, in: repository, directory: workspace.path)
            else { return nil }
            let runs = try await jobs(of: detail.headPipeline?.id, in: repository, directory: workspace.path)
            return PullRequestSnapshot(pullRequest: detail.pullRequest(runs: runs), runs: runs ?? [])
        }
    }

    static func choose(_ found: [GitLabMergeRequestPayload], createdAt: Date) -> GitLabMergeRequestPayload? {
        let candidates = found.filter { $0.isFromFork != true }
        if let open = candidates.first(where: { $0.unifiedState == "OPEN" }) { return open }
        return candidates.first { candidate in
            guard let closed = candidate.closedDate ?? BitbucketDates.parse(candidate.updatedAt) else { return false }
            return closed >= createdAt
        }
    }

    public static func rollup(_ runs: [CheckRun]) -> (PullRequest.Checks, String) {
        let (checks, _) = GitHub.rollup(runs)
        guard !runs.isEmpty else { return (checks, "No jobs") }
        let total = runs.count
        let noun = total == 1 ? "job" : "jobs"
        if checks == .failing {
            let failed = runs.filter { CheckState($0) == .failed && $0.isRequired }.count
            return (checks, "\(failed) of \(total) \(noun) failed")
        }
        let passed = runs.filter { CheckState($0) == .passed }.count
        let running = runs.filter { CheckState($0) == .running }.count
        if checks == .pending {
            let waiting = running > 0 ? "\(running) running" : "\(runs.filter { CheckState($0) == .queued }.count) queued"
            return (checks, "\(passed) of \(total) \(noun) passed, \(waiting)")
        }
        return (checks, "\(passed) of \(total) \(noun) passed")
    }

    static func projectPath(of repository: ForgeRepository) -> String {
        let full = "\(repository.owner)/\(repository.name)"
        return "projects/" + (full.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? full)
    }

    static func query(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? value
    }

    static func api(_ path: String, in repository: ForgeRepository) -> [String] {
        ["api", "--hostname", repository.host, path]
    }

    static func repositoryFlag(_ repository: ForgeRepository) -> String {
        let full = "\(repository.owner)/\(repository.name)"
        return repository.host == GitLabHosts.cloud ? full : "https://\(repository.host)/\(full)"
    }

    static func mergeRequestsArguments(branch: String, in repository: ForgeRepository) -> [String] {
        api(
            "\(projectPath(of: repository))/merge_requests?source_branch=\(query(branch))"
                + "&state=all&order_by=updated_at&sort=desc&per_page=50",
            in: repository
        )
    }

    static func mergeRequestArguments(number: Int, in repository: ForgeRepository) -> [String] {
        api("\(projectPath(of: repository))/merge_requests/\(number)", in: repository)
    }

    static func jobsArguments(pipeline: Int, in repository: ForgeRepository) -> [String] {
        api("\(projectPath(of: repository))/pipelines/\(pipeline)/jobs?per_page=100", in: repository)
    }

    private static func mergeRequest(
        of workspace: Workspace, onBranch head: String, in repository: ForgeRepository
    ) async throws -> GitLabMergeRequestPayload? {
        if Git.isValidBranchName(head) {
            let arguments = mergeRequestsArguments(branch: head, in: repository)
            let found = try decode([GitLabMergeRequestPayload].self, from: try await checked(arguments, directory: workspace.path))
            if let chosen = choose(found, createdAt: workspace.createdAt) { return chosen }
        }
        guard let number = workspace.pullRequestNumber, number > 0 else { return nil }
        return try await mergeRequest(number: number, in: repository, directory: workspace.path)
    }

    static func mergeRequest(
        number: Int, in repository: ForgeRepository, directory: String
    ) async throws -> GitLabMergeRequestPayload? {
        let arguments = mergeRequestArguments(number: number, in: repository)
        let result = try await run(arguments, directory: directory)
        guard result.ok else {
            if isNotFound(result) { return nil }
            throw shellError(arguments, result: result)
        }
        return try decode(GitLabMergeRequestPayload.self, from: result.stdout)
    }

    private static func jobs(of pipeline: Int?, in repository: ForgeRepository, directory: String) async throws -> [CheckRun]? {
        guard let pipeline else { return [] }
        let arguments = jobsArguments(pipeline: pipeline, in: repository)
        let result = try await run(arguments, directory: directory)
        guard result.ok else {
            if isRefusal(result) { return nil }
            throw shellError(arguments, result: result)
        }
        return try decode([GitLabJobPayload].self, from: result.stdout).map(\.checkRun)
    }

    static func isNotFound(_ result: ShellResult) -> Bool {
        (result.stderr + result.stdout).contains("(HTTP 404)")
    }

    static func isRefusal(_ result: ShellResult) -> Bool {
        let text = result.stderr + result.stdout
        return ["401", "403", "404"].contains { text.contains("(HTTP \($0))") }
    }

    static func failure(_ error: Error) -> GitHubReadFailure {
        if let failure = error as? GitHubReadFailure { return failure }
        let message = String(describing: error)
        let lower = ((error as? ShellError)?.stderr ?? message).lowercased()
        let authentication = ["401 unauthorized", "glab auth login", "(http 401)"].contains(where: lower.contains)
        return GitHubReadFailure(
            reason: authentication ? .authentication : .unavailable,
            message: authentication ? signedOutMessage : String(message.prefix(1_000))
        )
    }

    static func connection(in directory: String) async throws -> ForgeRepository {
        guard let repository = await Forge.repository(forDirectory: directory), repository.kind == .gitLab else {
            throw GitHubReadFailure(reason: .unavailable, message: "This checkout has no GitLab remote.")
        }
        if commandOverride == nil {
            await LoginShellPath.ready()
            guard Shell.which(executable) != nil else {
                throw GitHubReadFailure(reason: .unavailable, message: notInstalledMessage)
            }
        }
        return repository
    }

    static func decode<Value: Decodable>(_ type: Value.Type, from output: String) throws -> Value {
        do {
            return try JSONDecoder().decode(type, from: Data(output.utf8))
        } catch {
            throw GitHubReadFailure(reason: .unavailable, message: "Could not decode glab JSON: \(error)")
        }
    }

    static func checked(_ arguments: [String], directory: String, timeout: Duration = .seconds(20)) async throws -> String {
        let result = try await run(arguments, directory: directory, timeout: timeout)
        guard result.ok else { throw shellError(arguments, result: result) }
        return result.stdout
    }

    static func run(_ arguments: [String], directory: String, timeout: Duration = .seconds(20)) async throws -> ShellResult {
        if let commandOverride { return try await commandOverride(arguments, directory) }
        return try await Shell.run(executable, arguments, cwd: directory, env: quietVariables, timeout: timeout)
    }

    static func shellError(_ arguments: [String], result: ShellResult) -> ShellError {
        ShellError(
            command: "\(executable) " + arguments.joined(separator: " "),
            status: result.status,
            stderr: result.stderr.isEmpty ? result.stdout : result.stderr
        )
    }
}
