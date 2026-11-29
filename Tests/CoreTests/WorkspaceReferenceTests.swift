import Foundation
import Testing
@testable import Core

@Suite("Workspace references")
struct WorkspaceReferenceTests {
    private func parsed(_ text: String, _ context: WorkspaceReferenceContext = WorkspaceReferenceContext()) throws -> WorkspaceReference {
        try WorkspaceReferenceParser.parse(text, context: context).get()
    }

    private func refusal(_ text: String, _ context: WorkspaceReferenceContext = WorkspaceReferenceContext()) -> WorkspaceReferenceRefusal? {
        guard case .failure(let refusal) = WorkspaceReferenceParser.parse(text, context: context) else { return nil }
        return refusal
    }

    private static let gitLab = ForgeRepository(kind: .gitLab, host: "gitlab.com", owner: "uplinkswitch", name: "uplinkdev")
    private static let gitHub = ForgeRepository(kind: .gitHub, host: "github.com", owner: "Owner", name: "Repo")
    private static let bitbucket = ForgeRepository(kind: .bitbucket, host: "bitbucket.org", owner: "team", name: "app")

    @Test("every route is read into its provider, kind, host, path and number or key", arguments: [
        ("https://github.com/Owner/Repo/pull/12", WorkspaceReferenceProvider.github, WorkspaceReferenceKind.pullRequest, "github.com", "owner/repo", "https://github.com/owner/repo/pull/12"),
        ("https://github.com/owner/repo/issues/7", .github, .issue, "github.com", "owner/repo", "https://github.com/owner/repo/issues/7"),
        ("https://gitlab.com/uplinkswitch/sub/uplinkdev/-/merge_requests/12/diffs", .gitlab, .mergeRequest, "gitlab.com", "uplinkswitch/sub/uplinkdev", "https://gitlab.com/uplinkswitch/sub/uplinkdev/-/merge_requests/12"),
        ("https://gitlab.com/uplinkswitch/uplinkdev/-/issues/3", .gitlab, .issue, "gitlab.com", "uplinkswitch/uplinkdev", "https://gitlab.com/uplinkswitch/uplinkdev/-/issues/3"),
        ("https://gitlab.com/uplinkswitch/uplinkdev/-/work_items/3", .gitlab, .issue, "gitlab.com", "uplinkswitch/uplinkdev", "https://gitlab.com/uplinkswitch/uplinkdev/-/work_items/3"),
        ("https://bitbucket.org/team/app/pull-requests/40", .bitbucket, .pullRequest, "bitbucket.org", "team/app", "https://bitbucket.org/team/app/pull-requests/40"),
        ("https://uplinkswitch.atlassian.net/browse/kan-641", .jira, .issue, "uplinkswitch.atlassian.net", "", "https://uplinkswitch.atlassian.net/browse/KAN-641"),
        ("https://linear.app/Acme/issue/ENG-9/fix-the-thing", .linear, .issue, "linear.app", "acme", "https://linear.app/acme/issue/ENG-9"),
    ])
    func routes(
        _ text: String, provider: WorkspaceReferenceProvider, kind: WorkspaceReferenceKind,
        host: String, path: String, url: String
    ) throws {
        let reference = try parsed(text)
        #expect(reference.provider == provider)
        #expect(reference.kind == kind)
        #expect(reference.host == host)
        #expect(reference.path == path)
        #expect(reference.url == url)
        #expect((reference.number != nil) != provider.usesKeys)
    }

    @Test("query, fragment, trailing slashes and www are dropped")
    func normalisation() throws {
        let reference = try parsed("  https://www.github.com/owner/repo/pull/12/?tab=files#diff  ")
        #expect(reference.url == "https://github.com/owner/repo/pull/12")
        #expect(reference.host == "github.com")
        #expect(reference.number == 12)
        #expect(try parsed("http://gitlab.example.com:8443/a/b/-/issues/2").url == "http://gitlab.example.com:8443/a/b/-/issues/2")
    }

    @Test("a link with a user name or password is refused, and so is any scheme but http and https")
    func credentialsAndSchemes() {
        #expect(refusal("https://me:secret@github.com/owner/repo/pull/1") == .credentials)
        #expect(refusal("https://token@gitlab.com/a/b/-/merge_requests/1") == .credentials)
        #expect(refusal("ftp://github.com/owner/repo/pull/1") == .notWebAddress)
        #expect(refusal("javascript://github.com/owner/repo/pull/1") == .notWebAddress)
        #expect(refusal("file:///etc/passwd") == .notWebAddress)
    }

    @Test("routes it does not know, zero, and words are refused with a sentence")
    func refusals() {
        #expect(refusal("https://example.com/owner/repo") == .unknownRoute(host: "example.com"))
        #expect(refusal("https://github.com/logout%3Fconfirm=1%23/repo/issues/1") == .unknownRoute(host: "github.com"))
        #expect(refusal("https://github.com/o%20x/repo/pull/1") == .unknownRoute(host: "github.com"))
        #expect(refusal("https://github.com/owner/repo/pull/0") == .notPositive)
        #expect(refusal("https://github.com/owner/repo/pull/-3") == .notPositive)
        #expect(refusal("KAN-0") == .notPositive)
        #expect(refusal("") == .empty)
        #expect(refusal(String(repeating: "a", count: 2_001)) == .tooLong)
        #expect(refusal("fix the login") == .notAReference("fix the login"))
        #expect(refusal("#12") == .noProjectForge("#12"))
        #expect(refusal("#0", WorkspaceReferenceContext(forge: Self.gitHub)) == .notPositive)
        #expect(!(refusal("fix the login")?.sentence.isEmpty ?? true))
    }

    @Test("a bare key is upper cased and has no link until a Jira site is set")
    func bareKeys() throws {
        let bare = try parsed("kan-641")
        #expect(bare.key == "KAN-641")
        #expect(bare.url == nil)
        #expect(bare.provider == .jira)
        let sited = try parsed("KAN-641", WorkspaceReferenceContext(jiraSite: "https://uplinkswitch.atlassian.net/"))
        #expect(sited.url == "https://uplinkswitch.atlassian.net/browse/KAN-641")
        #expect(try parsed("A_B2-7").key == "A_B2-7")
        #expect(refusal("2KAN-1") != nil)
        #expect(refusal("KAN-12a") != nil)
    }

    @Test("#N and !N are read against the project's own forge")
    func numbers() throws {
        let merge = try parsed("!12", WorkspaceReferenceContext(forge: Self.gitLab))
        #expect(merge.kind == .mergeRequest)
        #expect(merge.url == "https://gitlab.com/uplinkswitch/uplinkdev/-/merge_requests/12")
        #expect(merge.label == "uplinkswitch/uplinkdev!12")
        #expect(try parsed("#12", WorkspaceReferenceContext(forge: Self.gitLab)).kind == .issue)
        let pull = try parsed("#5", WorkspaceReferenceContext(forge: Self.gitHub))
        #expect(pull.url == "https://github.com/owner/repo/pull/5")
        #expect(pull.isSame(as: try parsed("https://github.com/OWNER/repo/pull/5")))
        #expect(try parsed("!5", WorkspaceReferenceContext(forge: Self.bitbucket)).url == "https://bitbucket.org/team/app/pull-requests/5")
    }

    @Test("identity ignores case on forge paths, the spelling of a key, the link and who added it")
    func identity() throws {
        let one = try parsed("https://GitHub.com/Owner/Repo/pull/12")
        let two = try parsed("https://github.com/owner/repo/pull/12?x=1").by(.agent, at: Date())
        #expect(one.isSame(as: two))
        #expect(!one.isSame(as: try parsed("https://github.com/owner/repo/issues/12")))
        #expect(!one.isSame(as: try parsed("https://github.com/owner/repo/pull/13")))
        let key = try parsed("kan-641")
        #expect(key.isSame(as: try parsed("https://uplinkswitch.atlassian.net/browse/KAN-641")))
        #expect(!key.isSame(as: try parsed("https://linear.app/acme/issue/KAN-641")))
        let work = try parsed("https://gitlab.com/a/b/-/work_items/3")
        #expect(work.isSame(as: try parsed("https://gitlab.com/A/B/-/issues/3")))
    }

    @Test("a Jira style key in the branch name is inferred", arguments: [
        ("feat/KAN-641-cli", ["KAN-641"]),
        ("kan-641-fix", ["KAN-641"]),
        ("LEV-3", ["LEV-3"]),
        ("feat/SITES-12-and-KAN-4", ["SITES-12", "KAN-4"]),
        ("feat/references", []),
        ("uplinkdev-wt-references", []),
        ("main", []),
        ("feat/KAN-641x", []),
        ("release/1.2-3", []),
    ])
    func inference(_ branch: String, keys: [String]) {
        #expect(WorkspaceReferenceInference.keys(inBranch: branch) == keys)
    }

    @Test("inferred references are marked as coming from the branch and are not duplicated by a saved one")
    func inferredReferences() throws {
        let workspace = Workspace(repoID: RepoID("r"), name: "w", branch: "feat/KAN-641-cli", path: "/w", baseBranch: "main")
        let inferred = WorkspaceReferenceInference.references(for: workspace, jiraSite: "team.atlassian.net")
        #expect(inferred.map(\.addedBy) == [.branch])
        #expect(inferred.first?.url == "https://team.atlassian.net/browse/KAN-641")
        let saved = try parsed("KAN-641").by(.owner, at: Date())
        #expect(WorkspaceReferenceBook.references(for: workspace, stored: [saved], jiraSite: nil) == [saved])
    }

    @Test("the Jira site setting takes a host or an https origin and nothing more")
    func site() {
        #expect(WorkspaceReferenceSite.normalised("uplinkswitch.atlassian.net") == "uplinkswitch.atlassian.net")
        #expect(WorkspaceReferenceSite.normalised("https://www.Team.Atlassian.net/") == "team.atlassian.net")
        #expect(WorkspaceReferenceSite.normalised("https://me:pw@team.atlassian.net") == nil)
        #expect(WorkspaceReferenceSite.normalised("team.atlassian.net/jira") == nil)
        #expect(WorkspaceReferenceSite.normalised("ftp://team.atlassian.net") == nil)
        #expect(WorkspaceReferenceSite.normalised("") == nil)
    }

    @Test("the finder returns active workspaces first, archived ones marked, by stored, inferred or recorded reference")
    func finder() throws {
        let repo = RepoID("r")
        let older = Workspace(repoID: repo, name: "older", branch: "x", path: "/a", baseBranch: "main", lastActivityAt: Date(timeIntervalSince1970: 10))
        let archived = Workspace(
            repoID: repo, name: "gone", branch: "feat/KAN-641", path: "/b", baseBranch: "main",
            state: .archived, lastActivityAt: Date(timeIntervalSince1970: 99)
        )
        let newer = Workspace(repoID: repo, name: "newer", branch: "kan-641-two", path: "/c", baseBranch: "main", lastActivityAt: Date(timeIntervalSince1970: 50))
        let other = Workspace(repoID: repo, name: "other", branch: "y", path: "/d", baseBranch: "main", pullRequestNumber: 12)
        let stored = [older.id: [try parsed("https://team.atlassian.net/browse/KAN-641")]]
        let all = [archived, older, newer, other]

        let byKey = try WorkspaceReferenceFinder.find("kan-641", among: all, stored: stored).get()
        #expect(byKey.map(\.workspace.name) == ["newer", "older", "gone"])
        #expect(byKey.last?.isArchived == true)
        #expect(byKey.first?.reference.addedBy == .branch)

        let forges = [repo: Self.gitLab]
        let byNumber = try WorkspaceReferenceFinder.find("!12", among: all, stored: [:], forges: forges).get()
        #expect(byNumber.map(\.workspace.name) == ["other"])
        let byLink = try WorkspaceReferenceFinder.find(
            "https://gitlab.com/uplinkswitch/uplinkdev/-/merge_requests/12", among: all, stored: [:], forges: forges
        ).get()
        #expect(byLink.map(\.workspace.name) == ["other"])
        #expect(try WorkspaceReferenceFinder.find("#12", among: all, stored: [:], forges: forges).get().isEmpty)

        #expect(throws: WorkspaceReferenceRefusal.notAReference("login page")) {
            try WorkspaceReferenceFinder.find("login page", among: all, stored: stored).get()
        }
        #expect(WorkspaceReferenceFinder.matches("login", among: all, stored: stored, jiraSite: nil).isEmpty)
        #expect(WorkspaceReferenceFinder.matches("!12", among: all, stored: stored, jiraSite: nil).isEmpty)
        #expect(Set(WorkspaceReferenceFinder.matches("KAN-641", among: all, stored: stored, jiraSite: nil).keys) == [older.id, archived.id, newer.id])
    }

    @Test("Quick Search finds a workspace by a pasted link or key, saved or read from the branch")
    func quickSearch() throws {
        let repo = Repo(name: "uplinkdev", path: "/r")
        let saved = Workspace(repoID: repo.id, name: "cli work", branch: "x", path: "/w", baseBranch: "main")
        let branched = Workspace(repoID: repo.id, name: "other", branch: "feat/LEV-3-start", path: "/v", baseBranch: "main")
        let link = try parsed("https://gitlab.com/a/b/-/merge_requests/12")
        func found(_ query: String) -> [String: String?] {
            let listing = SearchPanelResults.build(
                query: query, repos: [repo], workspaces: [saved, branched], archived: [], transcripts: [], scope: .all,
                references: [saved.id: [link]]
            )
            var hits: [String: String?] = [:]
            for row in listing.rows {
                if case .workspace(let hit) = row { hits[hit.workspace.name] = hit.match }
            }
            return hits
        }
        #expect(found("https://www.gitlab.com/a/b/-/merge_requests/12?view=parallel") == ["cli work": link.label])
        #expect(found("lev-3")["other"] != nil)
        #expect(found("https://gitlab.com/a/b/-/merge_requests/13").isEmpty)
    }
}
