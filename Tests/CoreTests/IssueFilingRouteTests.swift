import Foundation
import Testing
@testable import Core

@Suite("Which way a report reaches GitLab")
struct IssueFilingRouteTests {
    private func filed(_ attachments: IssueAttachments) -> IssueFilingOutcome {
        .filed(
            FiledIssue(
                number: 412,
                url: URL(string: "https://gitlab.com/uplinkswitch/uplinkdev/-/issues/412")!,
                attachments: attachments
            )
        )
    }

    @Test("glab that is ready files the issue itself")
    func readyUsesGlab() {
        #expect(IssueFilingRoute.route(for: .ready) == .glab)
    }

    @Test("glab that is missing or signed out sends the owner to the page", arguments: [
        GitHubAccess.notInstalled, .signedOut,
    ])
    func otherwiseThePage(access: GitHubAccess) {
        #expect(IssueFilingRoute.route(for: access) == .page)
    }

    @Test("a filed issue is named by its number and its repository")
    func aFiledIssueIsNamed() {
        let sentence = IssueFilingRoute.sentence(for: filed(.none))

        #expect(sentence == "Issue #412 is open on uplinkswitch/uplinkdev.")
    }

    @Test("pictures that went with the issue are not asked for again")
    func attachedPicturesAskForNothing() {
        let sentence = IssueFilingRoute.sentence(for: filed(.attached(2)))

        #expect(sentence.contains("2 screenshots went with it"))
        #expect(!sentence.lowercased().contains("finder"))
        #expect(!sentence.lowercased().contains("drag"))
        #expect(IssueFilingRoute.sentence(for: filed(.attached(1))).contains("1 screenshot went with it"))
    }

    @Test("an upload that did not finish says to drag in whatever the issue is missing")
    func aPartialUploadIsSaidPlainly() {
        let sentence = IssueFilingRoute.sentence(for: filed(.partly(2)))

        #expect(sentence.contains("Issue #412 is open"))
        #expect(sentence.contains("did not finish uploading 2 screenshots"))
        #expect(sentence.contains("whichever of them the issue is missing"))
        #expect(!sentence.contains("could not attach"))
    }

    @Test("a glab that cannot attach at all says so, rather than blaming the upload")
    func anOldGlabIsSaidPlainly() {
        let sentence = IssueFilingRoute.sentence(for: filed(.notAttached(2)))

        #expect(sentence.contains("This glab cannot attach files"))
        #expect(sentence.contains("2 screenshots stayed behind"))
        #expect(sentence.contains("with them waiting in the Finder window"))
        #expect(!sentence.contains("did not finish uploading"))
    }

    @Test("one picture left behind is spoken of in the singular")
    func onePictureReadsAsOne() {
        let sentence = IssueFilingRoute.sentence(for: filed(.notAttached(1)))

        #expect(sentence.contains("1 screenshot stayed behind"))
        #expect(sentence.contains("with it waiting in the Finder window"))
    }

    @Test("a refusal is handed back word for word, so nothing is lost in a summary")
    func aRefusalIsPassedThrough() {
        let said = "glab did not answer in time. Check uplinkswitch/uplinkdev on GitLab."

        #expect(IssueFilingRoute.sentence(for: .refused(said)) == said)
        #expect(IssueFilingRoute.link(for: .refused(said)) == nil)
    }

    @Test("only a filed issue lets the sheet forget what was typed")
    func onlyAFiledIssueClearsTheText() {
        #expect(!filed(.none).keepsTheText)
        #expect(IssueFilingOutcome.page(images: 0, reason: .glabSignedOut).keepsTheText)
        #expect(IssueFilingOutcome.refused("no").keepsTheText)
    }

    @Test("a glab that is missing is not called signed out")
    func missingAndSignedOutAreDifferent() {
        #expect(IssueFilingRoute.pageReason(for: .notInstalled) == .glabMissing)
        #expect(IssueFilingRoute.pageReason(for: .signedOut) == .glabSignedOut)
        #expect(IssueFilingRoute.pageReason(for: .ready) == nil)

        let missing = IssueFilingRoute.sentence(for: .page(images: 0, reason: .glabMissing))
        #expect(missing.contains("not installed"))
        #expect(!missing.contains("signed in"))
    }

    @Test("the page route says the text stays in the sheet until it is submitted")
    func thePageSaysTheTextStays() {
        for reason in [IssueFilingRoute.PageReason.glabMissing, .glabSignedOut, .glabRefused("404")] {
            #expect(
                IssueFilingRoute.sentence(for: .page(images: 0, reason: reason))
                    .contains("your text stays here until you do")
            )
        }
    }

    @Test("the page route says why it was taken, so a missing glab is not read as a failure")
    func thePageSaysWhy() {
        let noGlab = IssueFilingRoute.sentence(for: .page(images: 0, reason: .glabSignedOut))
        let refused = IssueFilingRoute.sentence(
            for: .page(images: 0, reason: .glabRefused("Not Found (HTTP 404)"))
        )

        #expect(noGlab.contains("glab is not signed in to GitLab here"))
        #expect(noGlab.contains("already in it"))
        #expect(refused.contains("Not Found (HTTP 404)"))
        #expect(refused.contains("already in it"))
        #expect(!refused.contains("not signed in"))
    }

    @Test("with pictures, the page route says where they are and what to do with them")
    func thePageExplainsPictures() {
        let many = IssueFilingRoute.sentence(for: .page(images: 2, reason: .glabSignedOut))
        let one = IssueFilingRoute.sentence(for: .page(images: 1, reason: .glabSignedOut))

        #expect(many.contains("2 screenshots are in the Finder window"))
        #expect(many.contains("dragged in before you submit"))
        #expect(one.contains("1 screenshot is in the Finder window"))
    }

    @Test("with no pictures neither way mentions them")
    func withoutPicturesNothingIsSaid() {
        for outcome in [filed(.none), .page(images: 0, reason: .glabSignedOut)] {
            let sentence = IssueFilingRoute.sentence(for: outcome).lowercased()

            #expect(!sentence.contains("drag"))
            #expect(!sentence.contains("screenshot"))
            #expect(!sentence.contains("finder"))
        }
    }

    @Test("only a filed issue carries a link to open")
    func onlyAFiledIssueHasALink() {
        #expect(IssueFilingRoute.link(for: filed(.none))?.absoluteString.hasSuffix("/issues/412") == true)
        #expect(IssueFilingRoute.link(for: .page(images: 0, reason: .glabSignedOut)) == nil)
    }
}
