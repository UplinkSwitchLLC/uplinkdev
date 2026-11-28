import Foundation

public struct GitLabJobTarget: Sendable, Hashable {
    public let host: String
    public let project: String
    public let job: Int

    public init(host: String, project: String, job: Int) {
        self.host = host.lowercased()
        self.project = project.lowercased()
        self.job = job
    }

    public func belongs(to checkout: ForgeRepository) -> Bool {
        checkout.kind == .gitLab && checkout.host.lowercased() == host && checkout.fullName == project
    }

    public static func parse(detailsURL: String?) -> GitLabJobTarget? {
        guard let detailsURL, let url = URL(string: detailsURL), url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(), ForgeRepository.kind(ofHost: host) == .gitLab
        else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        guard let dash = parts.firstIndex(of: "-"), dash >= 2, dash + 2 < parts.count,
              parts[dash + 1] == "jobs", let job = Int(parts[dash + 2]), job > 0
        else { return nil }
        return GitLabJobTarget(host: host, project: parts[..<dash].joined(separator: "/"), job: job)
    }
}

extension GitLab {
    static func traceArguments(job: Int, in repository: ForgeRepository) -> [String] {
        api("\(projectPath(of: repository))/jobs/\(job)/trace", in: repository)
    }

    static func cleanTrace(_ raw: String) -> String {
        raw.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            String(line)
                .replacing(#/^\d{4}-\d\d-\d\dT[0-9:.]+Z [0-9A-Fa-f]{2}[OE]\+? ?/#, with: "")
                .replacing(#/section_(start|end):\d+:[A-Za-z0-9_.\-]+(\[[^\]]*\])?\r?/#, with: "")
                .replacing("\r", with: "")
        }.joined(separator: "\n")
    }

    public static func jobLog(_ target: GitLabJobTarget, worktree: String) async throws -> String {
        let repository = try await connection(in: worktree)
        guard target.belongs(to: repository) else {
            throw GitHubReadFailure(
                reason: .unavailable,
                message: "That job belongs to \(target.project), not to \(repository.fullName), so its log was not read."
            )
        }
        let log = cleanTrace(try await checked(traceArguments(job: target.job, in: repository), directory: worktree, timeout: .seconds(90)))
        guard !log.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw GitHubReadFailure(reason: .unavailable, message: "GitLab returned no log for that job.")
        }
        return log
    }
}
