import Foundation
import Testing
@testable import Core

private actor Call {
    private(set) var arguments: [String] = []
    private(set) var bodyRead: String?
    private(set) var count = 0

    func saw(_ arguments: [String]) {
        self.arguments = arguments
        count += 1
        guard let index = arguments.firstIndex(of: "--description-file"), index + 1 < arguments.count else {
            return
        }
        bodyRead = try? String(contentsOfFile: arguments[index + 1], encoding: .utf8)
    }

    func bodyFile() -> String? {
        guard let index = arguments.firstIndex(of: "--description-file"), index + 1 < arguments.count else {
            return nil
        }
        return arguments[index + 1]
    }
}

@Suite("Opening an issue through glab")
struct GitLabIssueTests {
    private static let filed = "https://gitlab.com/uplinkswitch/uplinkdev/-/issues/412\n"

    private func answering(
        _ result: @escaping @Sendable ([String]) -> ShellResult,
        _ call: Call = Call(),
        images: [String] = [],
        run: Bool = true
    ) async -> (Result<FiledIssue, IssueFailure>, Call) {
        let outcome = await GitLab.$commandOverride.withValue({ arguments, _ in
            await call.saw(arguments)
            return result(arguments)
        }) {
            await GitLab.createIssue(
                project: "uplinkswitch/uplinkdev",
                title: "Feedback: the sidebar loses its selection",
                body: "a body\nwith lines and a # heading",
                labels: ["bug"],
                images: images
            )
        }
        return (outcome, call)
    }

    @Test("the call names the repository, the title, the labels, a body file and each image")
    func theArgumentsAreRight() async {
        let (outcome, call) = await answering(
            { _ in ShellResult(status: 0, stdout: Self.filed, stderr: "") },
            images: ["/tmp/one.png", "/tmp/two.png"]
        )

        guard case .success(let issue) = outcome else {
            Issue.record("the issue was not created")
            return
        }
        #expect(issue.number == 412)
        #expect(issue.url.absoluteString.hasSuffix("/issues/412"))
        #expect(issue.attachments == .attached(2))

        let seen = await call.arguments
        let bodyFile = await call.bodyFile() ?? ""
        #expect(
            seen == [
                "issue", "create", "--repo", "https://gitlab.com/uplinkswitch/uplinkdev",
                "--title", "Feedback: the sidebar loses its selection",
                "--description-file", bodyFile, "--yes",
                "--label", "bug", "--attach", "/tmp/one.png", "--attach", "/tmp/two.png",
            ]
        )
        #expect(!seen.contains("--description"))
        #expect(!seen.contains("--web"))
        #expect(seen.filter { $0 == "--attach" }.count == 2)
        #expect(seen.contains("/tmp/one.png"))
        #expect(seen.contains("/tmp/two.png"))
    }

    @Test("a report with no images asks glab to attach nothing")
    func noImagesNoAttach() async {
        let (outcome, call) = await answering(
            { _ in ShellResult(status: 0, stdout: Self.filed, stderr: "") }
        )

        guard case .success(let issue) = outcome else {
            Issue.record("the issue was not created")
            return
        }
        #expect(issue.attachments == .none)
        #expect(!(await call.arguments.contains("--attach")))
    }

    @Test("the body reaches glab as a file, with every character of it")
    func theBodyIsWrittenToAFile() async {
        let (_, call) = await answering(
            { _ in ShellResult(status: 0, stdout: Self.filed, stderr: "") }
        )

        #expect(await call.bodyRead == "a body\nwith lines and a # heading")
    }

    @Test("the temporary body file does not survive the call")
    func theFileIsCleanedUp() async throws {
        let (_, call) = await answering(
            { _ in ShellResult(status: 0, stdout: Self.filed, stderr: "") }
        )
        let written = try #require(await call.bodyFile())

        #expect(!FileManager.default.fileExists(atPath: written))
    }

    @Test("a glab that says no comes back as a failure with what it said")
    func aRefusalIsAFailure() async {
        let (outcome, _) = await answering(
            { _ in ShellResult(status: 1, stdout: "", stderr: "glab: 404 Project Not Found (HTTP 404)") }
        )

        guard case .failure(.refused(let said)) = outcome else {
            Issue.record("a refusal was read as a success")
            return
        }
        #expect(said.contains("404"))
    }

    @Test("an answer that is not an issue link is a failure rather than issue zero")
    func aStrangeAnswerIsAFailure() async {
        for said in ["", "- Creating issue in uplinkswitch/uplinkdev\n", "412\n"] {
            let (outcome, _) = await answering(
                { _ in ShellResult(status: 0, stdout: said, stderr: "") }
            )

            guard case .failure = outcome else {
                Issue.record("'\(said)' was read as a filed issue")
                return
            }
        }
    }

    @Test("a glab that does not know --attach opens the issue anyway and says they did not go")
    func anOldGlabFilesTheTextAlone() async {
        let call = Call()
        let (outcome, _) = await answering(
            { arguments in
                guard arguments.contains("--attach") else {
                    return ShellResult(status: 0, stdout: Self.filed, stderr: "")
                }
                return ShellResult(status: 1, stdout: "", stderr: "unknown flag: --attach")
            },
            call,
            images: ["/tmp/one.png"]
        )

        guard case .success(let issue) = outcome else {
            Issue.record("the retry without the images did not file the issue")
            return
        }
        #expect(issue.number == 412)
        #expect(issue.attachments == .notAttached(1))
        #expect(await call.count == 2)
        #expect(!(await call.arguments.contains("--attach")))
    }

    @Test("an upload that fails halfway keeps the issue and says the images need carrying over")
    func apartialUploadIsStillAnIssue() async {
        let (outcome, call) = await answering(
            { _ in
                ShellResult(
                    status: 1, stdout: Self.filed,
                    stderr: "failed to upload two.png: HTTP 502"
                )
            },
            images: ["/tmp/one.png", "/tmp/two.png"]
        )

        guard case .success(let issue) = outcome else {
            Issue.record("a part-uploaded issue was read as no issue at all")
            return
        }
        #expect(issue.number == 412)
        #expect(issue.attachments == .partly(2))
        #expect(await call.count == 1)
    }

    @Test("a failure that has nothing to do with attaching is not retried")
    func otherFailuresAreNotRetried() async {
        let (outcome, call) = await answering(
            { _ in ShellResult(status: 1, stdout: "", stderr: "glab: 404 Project Not Found (HTTP 404)") },
            images: ["/tmp/one.png"]
        )

        #expect((try? outcome.get()) == nil)
        #expect(await call.count == 1)
    }

    @Test("a link that is not an issue of the project asked for is not read as one")
    func onlyIssueLinksCount() {
        let project = "group/app"
        #expect(GitLab.issue(in: "https://gitlab.com/group/app/-/merge_requests/412", of: project) == nil)
        #expect(GitLab.issue(in: "https://gitlab.com/group/app/-/issues", of: project) == nil)
        #expect(GitLab.issue(in: "https://gitlab.com/group/app/-/issues/0", of: project) == nil)
        #expect(GitLab.issue(in: "http://gitlab.com/group/app/-/issues/412", of: project) == nil)
        #expect(GitLab.issue(in: "https://gitlab.com/other/app/-/issues/412", of: project) == nil)
        #expect(GitLab.issue(in: "https://gitlab.com/group/app-two/-/issues/412", of: project) == nil)
        #expect(GitLab.issue(in: "https://gitlab.com/group/app/sub/-/issues/412", of: project) == nil)
        #expect(GitLab.issue(in: "https://gitlab.com/group/app/issues/412", of: project) == nil)
        #expect(GitLab.issue(in: "https://github.com/group/app/-/issues/412", of: project) == nil)
        #expect(GitLab.issue(in: "https://gitlab.com/group/app/-/issues/412", of: project)?.number == 412)
    }

    @Test("an issue of another project is not taken for the one filed, and nothing is filed from it")
    func anotherProjectsLinkIsAFailure() async {
        let (outcome, _) = await answering(
            { _ in
                ShellResult(status: 0, stdout: "https://gitlab.com/uplinkswitch/other/-/issues/412\n", stderr: "")
            }
        )

        guard case .failure(.refused) = outcome else {
            Issue.record("another project's issue was read as the one filed")
            return
        }
    }

    @Test("the issue link is read from the last line, after whatever glab printed first")
    func theLinkIsTheLastLine() {
        let said = "- Creating issue in group/app\n\nhttps://gitlab.com/group/app/-/issues/7\n"

        #expect(GitLab.issue(in: said, of: "group/app")?.number == 7)
    }

    @Test("a glab that never answers is not read as a refusal, because the issue may exist")
    func aTimeoutIsNotARefusal() async {
        let outcome = await GitLab.$commandOverride.withValue({ _, _ in
            throw ShellError(command: "glab issue create", status: 15, stderr: "timed out")
        }) {
            await GitLab.createIssue(project: "group/app", title: "t", body: "b", labels: [])
        }

        guard case .failure(.unanswered(let said)) = outcome else {
            Issue.record("a timeout was read as a plain refusal")
            return
        }
        #expect(said.hasPrefix("glab did not answer in time."))
        #expect(said.contains("group/app on GitLab"))
        #expect(said.contains("in case the issue was opened after all"))
    }

    @Test("only a glab that does not know the flag is retried, not one that refused the upload")
    func onlyAnUnknownFlagIsRetried() {
        #expect(GitLab.cannotAttach("unknown flag: --attach"))
        #expect(GitLab.cannotAttach("unknown shorthand flag: 'a' in -attach"))
        #expect(!GitLab.cannotAttach("failed to upload two.png: HTTP 502"))
        #expect(!GitLab.cannotAttach("--attach is not a valid image"))
        #expect(!GitLab.cannotAttach("glab: 404 Project Not Found (HTTP 404)"))
    }

    @Test("feedback is filed by glab only when it is signed in to gitlab.com", arguments: [
        (GitLabFixtures.signedIn, GitHubAccess.ready),
        (GitLabFixtures.signedOut, .signedOut),
        ("{\"hosts\": []}", .signedOut),
        (
            "{\"hosts\": [{\"host\": \"gitlab.acme.internal\", \"state\": \"success\", \"user\": \"owner\"}]}",
            .signedOut
        ),
    ])
    func theRouteFollowsSignIn(status: String, expected: GitHubAccess) async {
        let access = await GitLab.$commandOverride.withValue({ arguments, _ in
            #expect(arguments == GitLabAuthStatus.arguments)
            return ShellResult(status: 0, stdout: status, stderr: "")
        }) {
            await GitLab.access(host: AppRepository.host, directory: TestScratch.unique("gitlab-feedback"))
        }

        #expect(access == expected)
        #expect(IssueFilingRoute.route(for: access) == (expected == .ready ? .glab : .page))
    }
}
