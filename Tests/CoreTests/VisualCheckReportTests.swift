import Foundation
import Testing
@testable import Core

@Suite("The visual check report for a description")
struct VisualCheckReportTests {
    private static let shot = VisualCheckShot(
        file: "c1-before-1.png", size: VisualCheckPixelSize(width: 900, height: 600), bytes: 10,
        takenAt: Date(timeIntervalSince1970: 0), commit: "abc", isDirty: false
    )

    private static var check: VisualCheck {
        var check = VisualCheck(
            id: VisualCheckID("c1"), workspace: WorkspaceID("w"), name: "pricing | *page*",
            subject: .route(url: "http://localhost:3000/pricing", viewport: nil), before: shot, createdAt: Date(timeIntervalSince1970: 0)
        )
        check.after = VisualCheckShot(
            file: "c1-after-2.png", size: shot.size, bytes: 10, takenAt: shot.takenAt, commit: "def", isDirty: true
        )
        return check
    }

    private static let comparison = VisualCheckComparison(
        verdict: .changed(fraction: 0.5, pixels: 3, box: VisualDiffBox(x: 1, y: 2, width: 3, height: 1)),
        diffPath: "/w/.uplinkdev/scratch/visual/c1-diff.png"
    )

    @Test("kept pictures are listed by their path inside the worktree, with GitHub's reason")
    func gitHub() {
        let entry = VisualCheckReportEntry.kept(Self.check, comparison: Self.comparison)
        let markdown = VisualCheckReport.markdown(for: [entry], on: .gitHub)
        #expect(markdown.hasPrefix("## Visual checks\n\n### pricing \\| \\*page\\*\n"))
        #expect(markdown.contains("`http://localhost:3000/pricing` \u{00B7} **Changed, 50.0%**"))
        #expect(markdown.contains(Self.comparison.verdict.sentence))
        #expect(markdown.contains("| Before | After | Diff |"))
        #expect(markdown.contains("`.uplinkdev/scratch/visual/c1-before-1.png`"))
        #expect(markdown.contains("`.uplinkdev/scratch/visual/c1-diff.png`"))
        #expect(!markdown.contains("/w/"))
        #expect(markdown.contains(VisualCheckReport.note(for: .gitHub)))
        #expect(markdown.contains("cannot attach a picture"))
    }

    @Test("uploaded pictures go in as GitLab's own markdown, with no note")
    func gitLab() {
        let forge = VisualCheckForge.gitLab(host: "gitlab.com", project: "group/app")
        let entry = VisualCheckReportEntry.kept(Self.check, comparison: Self.comparison).uploading([
            .before: "![b.png](/uploads/1/b.png)", .after: "![a.png](/uploads/2/a.png)", .diff: "![d.png](/uploads/3/d.png)",
        ])
        let markdown = VisualCheckReport.markdown(for: [entry], on: forge)
        #expect(markdown.contains("| ![b.png](/uploads/1/b.png) | ![a.png](/uploads/2/a.png) | ![d.png](/uploads/3/d.png) |"))
        #expect(!markdown.contains("_"))
        let kept = VisualCheckReport.markdown(for: [VisualCheckReportEntry.kept(Self.check, comparison: Self.comparison)], on: forge)
        #expect(kept.contains(VisualCheckReport.note(for: forge)))
    }

    @Test("a check with one side has one column and says which is missing; no checks, no section")
    func partial() {
        var check = Self.check
        check.after = nil
        let entry = VisualCheckReportEntry.kept(check, comparison: VisualCheckComparison(verdict: .missing([.after])))
        let markdown = VisualCheckReport.markdown(for: [entry])
        #expect(markdown.contains("| Before |\n| --- |\n| `.uplinkdev/scratch/visual/c1-before-1.png` |"))
        #expect(markdown.contains("There is only a before picture"))
        #expect(VisualCheckReport.markdown(for: []).isEmpty)
    }

    @Test("the forge is read from the remote, GitLab with its whole project path")
    func forge() {
        #expect(VisualCheckForge.detect(remoteURL: "git@gitlab.com:uplinkswitch/sub/app.git") == .gitLab(host: "gitlab.com", project: "uplinkswitch/sub/app"))
        #expect(VisualCheckForge.detect(remoteURL: "https://gitlab.com/uplinkswitch/app.git") == .gitLab(host: "gitlab.com", project: "uplinkswitch/app"))
        #expect(VisualCheckForge.detect(remoteURL: "ssh://git@gitlab.example.com:2222/team/app") == .gitLab(host: "gitlab.example.com", project: "team/app"))
        #expect(VisualCheckForge.detect(remoteURL: "git@github.com:o/r.git") == .gitHub)
        #expect(VisualCheckForge.detect(remoteURL: "https://bitbucket.org/o/r") == .other)
        #expect(VisualCheckForge.detect(remoteURL: nil) == .other)
    }

    @Test("the GitLab upload is a multipart form to the project's uploads, read for its markdown, and is never run here")
    func upload() async throws {
        #expect(VisualCheckUpload.arguments(host: "gitlab.com", project: "group/sub app", file: "/w/x.png") == [
            "api", "--hostname", "gitlab.com", "--method", "POST", "projects/group%2Fsub%20app/uploads", "--form", "file=@/w/x.png",
        ])
        #expect(VisualCheckUpload.markdown(from: #"{"alt":"x","url":"/uploads/h/x.png","markdown":"![x](/uploads/h/x.png)"}"#) == "![x](/uploads/h/x.png)")
        #expect(VisualCheckUpload.markdown(from: #"{"markdown":"![x](/u)\n| evil"}"#) == nil)
        #expect(VisualCheckUpload.markdown(from: "not json") == nil)

        let ran = try await VisualCheckUpload.$commandOverride.withValue({ arguments, _ in
            #expect(arguments.last == "file=@/w/a.png")
            return ShellResult(status: 0, stdout: #"{"markdown":"![a.png](/uploads/x/a.png)"}"#, stderr: "")
        }) {
            await VisualCheckUpload.upload(["/w/a.png"], to: .gitLab(host: "gitlab.com", project: "g/a"), in: "/w")
        }.get()
        #expect(ran["/w/a.png"] == "![a.png](/uploads/x/a.png)")

        let refused = await VisualCheckUpload.upload(["/w/a.png"], to: .gitHub, in: "/w")
        #expect((try? refused.get()) == nil)
        #expect(VisualCheckUpload.confirmation(count: 3, forge: .gitHub) == nil)
        #expect(VisualCheckUpload.confirmation(count: 3, forge: .gitLab(host: "gitlab.com", project: "g/a"))?.contains("3 pictures of your screen") == true)
    }
}
