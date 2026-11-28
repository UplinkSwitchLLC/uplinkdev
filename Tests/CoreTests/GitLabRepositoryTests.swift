import Foundation
import Testing
@testable import Core

@Suite("Which remotes are on GitLab, with the subgroups GitLab allows")
struct GitLabRepositoryTests {
    @Test(
        "every form of a gitlab.com remote is GitLab, owner and name included",
        arguments: [
            "https://gitlab.com/uplinkswitch/uplinkdev.git",
            "https://gitlab.com/uplinkswitch/uplinkdev",
            "git@gitlab.com:uplinkswitch/uplinkdev.git",
            "ssh://git@gitlab.com/uplinkswitch/uplinkdev.git",
            "ssh://git@gitlab.com:22/uplinkswitch/uplinkdev",
        ]
    )
    func cloudRemote(_ remote: String) throws {
        let repository = try #require(ForgeRepository.parse(remoteURL: remote))
        #expect(repository.kind == .gitLab)
        #expect(repository.host == "gitlab.com")
        #expect(repository.owner == "uplinkswitch")
        #expect(repository.name == "uplinkdev")
        #expect(repository.fullName == "uplinkswitch/uplinkdev")
    }

    @Test("a project in nested subgroups keeps every group in its owner")
    func nestedSubgroups() throws {
        let https = try #require(ForgeRepository.parse(remoteURL: "https://gitlab.com/group/sub/deeper/app.git"))
        let ssh = try #require(ForgeRepository.parse(remoteURL: "git@gitlab.com:group/sub/deeper/app.git"))

        for repository in [https, ssh] {
            #expect(repository.kind == .gitLab)
            #expect(repository.owner == "group/sub/deeper")
            #expect(repository.name == "app")
            #expect(repository.fullName == "group/sub/deeper/app")
        }
        #expect(GitLab.projectPath(of: https) == "projects/group%2Fsub%2Fdeeper%2Fapp")
        #expect(GitLab.repositoryFlag(https) == "group/sub/deeper/app")
    }

    @Test("a path deeper than two segments is still refused on GitHub and Bitbucket")
    func deepPathsStayRefusedElsewhere() {
        #expect(ForgeRepository.parse(remoteURL: "https://github.com/a/b/c.git") == nil)
        #expect(ForgeRepository.parse(remoteURL: "git@bitbucket.org:a/b/c.git") == nil)
        #expect(ForgeRepository.parse(remoteURL: "https://github.com/octo/parsekit.git")?.kind == .gitHub)
    }

    @Test("a self-hosted host is GitLab when glab is signed in to it or its name says so")
    func selfHosted() throws {
        let signedIn: Set<String> = ["code.example.org"]
        #expect(GitLabHosts.isGitLab("code.example.org", signedIn: signedIn))
        #expect(GitLabHosts.isGitLab("gitlab.acme.internal", signedIn: []))
        #expect(GitLabHosts.isGitLab("GitLab.com", signedIn: []))
        #expect(!GitLabHosts.isGitLab("github.com", signedIn: signedIn))
        #expect(!GitLabHosts.isGitLab("code.example.org", signedIn: []))

        let repository = try #require(ForgeRepository.parse(remoteURL: "git@gitlab.acme.internal:platform/api.git"))
        #expect(repository.kind == .gitLab)
        #expect(GitLab.repositoryFlag(repository) == "https://gitlab.acme.internal/platform/api")
        #expect(GitLab.api("user", in: repository) == ["api", "--hostname", "gitlab.acme.internal", "user"])
    }

    @Test("the hosts glab is configured for are read from its config, and nothing else in it")
    func configuredHosts() {
        #expect(GitLabHosts.hosts(inConfiguration: GitLabFixtures.configuration) == ["gitlab.com", "code.example.org"])
        #expect(GitLabHosts.hosts(inConfiguration: "host: gitlab.com\n") == [])
        #expect(GitLabHosts.hosts(inConfiguration: "") == [])
    }

    @Test("glab's config is found where GLAB_CONFIG_DIR, then XDG, then macOS put it")
    func configurationPaths() {
        #expect(GitLabHosts.configurationPaths(environment: ["GLAB_CONFIG_DIR": "/c"], home: "/h") == ["/c/config.yml"])
        #expect(GitLabHosts.configurationPaths(environment: [:], home: "/h") == [
            "/h/Library/Application Support/glab-cli/config.yml", "/h/.config/glab-cli/config.yml",
        ])
    }

    @Test("a merge request's link names GitLab as its host, so the bar words it as GitLab")
    func pullRequestHost() {
        let pullRequest = PullRequest(number: 24, title: "", url: "https://gitlab.com/group/sub/app/-/merge_requests/24", state: "OPEN")
        #expect(pullRequest.forge == .gitLab)
        #expect(pullRequest.hostName == "GitLab")
        #expect(ForgeKind.gitLab.cli == "glab")
        #expect(ForgeKind.gitLab.checkNoun == "job")
        #expect(ForgeKind.gitLab.buildDefinitionNotToEdit == ".gitlab-ci.yml")
    }

    @Test("a merge request link is read as its number and its whole project path")
    func linkIsRead() {
        #expect(
            WorkspaceCheckoutPlan.parseReference("https://gitlab.com/group/sub/app/-/merge_requests/24")
                == PullRequestReference(number: 24, repository: "group/sub/app", forge: .gitLab)
        )
        #expect(
            WorkspaceCheckoutPlan.parseReference("https://gitlab.com/group/app/-/merge_requests/7/diffs")?.number == 7
        )
        #expect(WorkspaceCheckoutPlan.parseReference("https://gitlab.com/group/app/-/issues/7") == nil)
        #expect(WorkspaceCheckoutPlan.parseReference("!12") == PullRequestReference(number: 12))
        #expect(
            WorkspaceCheckoutResolver.problem(
                with: "https://gitlab.com/group/app/-/merge_requests/7", in: "group/app", on: .gitHub
            ) == "That is a GitLab pull request, and this project is on GitHub."
        )
        #expect(
            WorkspaceCheckoutResolver.problem(
                with: "https://gitlab.com/group/sub/app/-/merge_requests/7", in: "group/sub/app", on: .gitLab
            ) == nil
        )
    }
}
