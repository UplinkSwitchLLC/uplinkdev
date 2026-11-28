import Foundation
import Testing
@testable import Core

@Suite("The folders opened recently")
struct RecentFoldersTests {
    @Test("the folder just opened goes to the front")
    func newestFirst() {
        let kept = RecentFolders.adding("/a/beacon", to: ["/a/harbour"])

        #expect(kept == ["/a/beacon", "/a/harbour"])
    }

    @Test("opening one again moves it up rather than listing it twice")
    func reopeningMovesUp() {
        let kept = RecentFolders.adding("/a/harbour", to: ["/a/beacon", "/a/harbour", "/a/almanac"])

        #expect(kept == ["/a/harbour", "/a/beacon", "/a/almanac"])
    }

    @Test("the same folder written two ways is one entry, so a trailing slash is not a second row")
    func normalisesBeforeComparing() {
        let kept = RecentFolders.adding("/a/harbour/", to: ["/a/harbour"])

        #expect(kept == ["/a/harbour"])
    }

    @Test("the list is capped, and it is the oldest that falls off")
    func capsTheList() {
        let existing = (1...10).map { "/a/project\($0)" }

        let kept = RecentFolders.adding("/a/newest", to: existing)

        #expect(kept.count == 10)
        #expect(kept.first == "/a/newest")
        #expect(!kept.contains("/a/project10"))
    }

    @Test("a limit of zero still keeps the folder just opened, rather than keeping nothing")
    func neverKeepsNothing() {
        #expect(RecentFolders.adding("/a/harbour", to: [], limit: 0) == ["/a/harbour"])
    }

    @Test("an empty path is not recorded")
    func ignoresEmpty() {
        #expect(RecentFolders.adding("", to: ["/a/harbour"]) == ["/a/harbour"])
        #expect(RecentFolders.adding("   ", to: ["/a/harbour"]) == ["/a/harbour"])
    }

    @Test("a folder that is no longer on disk is not offered")
    func dropsWhatIsGone() {
        let offered = RecentFolders.onDisk(["/a/harbour", "/a/gone"]) { $0 != "/a/gone" }

        #expect(offered == ["/a/harbour"])
    }

    @Test("two entries that resolve to one folder are offered once")
    func dedupesOnReading() {
        let offered = RecentFolders.onDisk(["/a/harbour", "/a/harbour/"]) { _ in true }

        #expect(offered == ["/a/harbour"])
    }

    @Test("a folder that has gone from disk is not read back, however it was stored")
    func readingDropsWhatIsGone() async throws {
        let store = try Store(path: TestScratch.unique("uplinkdev-recent") + ".sqlite")
        let kept = TestScratch.unique("uplinkdev-folder")
        let removed = TestScratch.unique("uplinkdev-folder")
        for path in [kept, removed] {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        }
        try await DirectoryPreferences.remember(removed, in: store)
        try await DirectoryPreferences.remember(kept, in: store)

        try FileManager.default.removeItem(atPath: removed)

        #expect(await DirectoryPreferences.recentFolders(from: store) == [kept])
        #expect(await DirectoryPreferences.storedFolders(in: store) == [kept, removed])
    }

    @Test("a folder on an unplugged volume survives a later write, because the write merges the stored list")
    func writingKeepsWhatIsMomentarilyUnreachable() async throws {
        let store = try Store(path: TestScratch.unique("uplinkdev-recent") + ".sqlite")
        let unreachable = TestScratch.unique("uplinkdev-volume")
        let opened = TestScratch.unique("uplinkdev-folder")
        for path in [unreachable, opened] {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        }
        try await DirectoryPreferences.remember(unreachable, in: store)
        try FileManager.default.removeItem(atPath: unreachable)

        try await DirectoryPreferences.remember(opened, in: store)

        #expect(await DirectoryPreferences.storedFolders(in: store) == [opened, unreachable])
    }

    @Test("what was remembered is what is read back, newest first")
    func roundTripsThroughTheSettingsTable() async throws {
        let store = try Store(path: TestScratch.unique("uplinkdev-recent") + ".sqlite")
        let present = TestScratch.unique("uplinkdev-folder")
        let other = TestScratch.unique("uplinkdev-folder")
        for path in [present, other] {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        }

        try await DirectoryPreferences.remember(other, in: store)
        try await DirectoryPreferences.remember(present, in: store)

        #expect(await DirectoryPreferences.recentFolders(from: store) == [present, other])

    }
}
