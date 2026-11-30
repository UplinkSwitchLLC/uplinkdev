import Foundation
import Testing
@testable import Core

private actor KeychainCalls {
    private(set) var entries: [AgentAccountKeychain.Entry] = []

    func note(_ entry: AgentAccountKeychain.Entry) {
        entries.append(entry)
    }
}

@Suite("An account linked from another app's folder", .tags(.persistence), .scratchDirectory)
struct AgentAccountLinkTests {
    private let calls = KeychainCalls()

    private var recording: AgentAccountKeychain {
        let calls = calls
        return AgentAccountKeychain { entry in
            await calls.note(entry)
            return true
        }
    }

    private func linked(in store: Store) async throws -> AgentAccountHome {
        let directory = URL(filePath: TestScratch.unique("orca-profile"), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("{\"oauthAccount\":{\"emailAddress\":\"hello@example.com\"}}".utf8)
            .write(to: directory.appending(path: ".claude.json"))
        try Data("session".utf8).write(to: directory.appending(path: "transcript.jsonl"))
        let row = AgentAccountRow(id: AgentAccountID("hello-1a2b3c4d"), provider: .claudeCode, directory: directory.path, label: "hello")
        try await store.add(row)
        return AgentAccountHome(row)
    }

    private func standing(_ home: AgentAccountHome) -> AgentAccountStanding {
        AgentAccountStanding(
            home: home, identity: AgentAccountIdentity(email: "hello@example.com"), cliReport: .claimsNoSession,
            isolationDoubt: nil, directoryExists: true
        )
    }

    @Test func aFolderOutsideAnyAccountsFolderIsLinkedAndOneInsideIsOwned() {
        let support = URL(filePath: "/support", directoryHint: .isDirectory)
        let owned = AgentAccountCreation.plan(provider: .claudeCode, label: "work", existing: [], support: support).home
        let linked = AgentAccountHome(
            provider: .claudeCode, id: AgentAccountID("hello-1"),
            directory: URL(filePath: "/Users/me/Library/Application Support/orca/claude-profiles/x/home"), isDefault: false
        )
        let mine = AgentAccountHome.defaultHome(for: .claudeCode, home: URL(filePath: "/Users/me"))

        #expect(!AgentAccountLink.isLinked(owned))
        #expect(AgentAccountLink.isLinked(linked))
        #expect(mine.map(AgentAccountLink.isLinked) == false)
    }

    @Test func removingALinkedAccountForgetsItAndLeavesTheFolderAndTheKeychainAlone() async throws {
        let store = try makeTestStore("link-removal")
        let support = URL(filePath: store.path).deletingLastPathComponent()
        let home = try await linked(in: store)
        let before = try FileManager.default.contentsOfDirectory(atPath: home.directory.path).sorted()

        try await AgentAccountRemoval.remove(home, support: support, store: store, keychain: recording, processes: { [] })

        #expect(try await store.agentAccounts().isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: home.directory.path).sorted() == before)
        #expect(await calls.entries.isEmpty)
        #expect(AgentAccountRemoval.keychainEntries(of: home, support: support, environment: [:], username: "x").isEmpty)
    }

    @Test func aLinkedFolderIsNeverRemovedAsAnUnfinishedSignIn() async throws {
        let store = try makeTestStore("link-unfinished")
        let support = URL(filePath: store.path).deletingLastPathComponent()
        let home = try await linked(in: store)

        await #expect(throws: AgentAccountError.folderLeftAlone(home.directory.path)) {
            try await AgentAccountRemoval.removeUnfinished(home, support: support, keychain: recording, processes: { [] })
        }

        #expect(FileManager.default.fileExists(atPath: home.directory.appending(path: ".claude.json").path))
        #expect(await calls.entries.isEmpty)
    }

    @Test func nothingListsALinkedFolderAsAnOrphan() async throws {
        let store = try makeTestStore("link-orphans")
        let support = URL(filePath: store.path).deletingLastPathComponent()
        let home = try await linked(in: store)

        let found = AgentAccountOrphans.find(support: support, rows: try await store.agentAccounts(), defaults: [])

        #expect(!found.contains { TranscriptHome.isSame($0.directory, as: home.directory) })
    }

    @Test func settingsSaysRemovalOnlyForgetsAndOffersNoSignInAgain() throws {
        let home = AgentAccountHome(
            provider: .claudeCode, id: AgentAccountID("hello-1"),
            directory: URL(filePath: "/Users/me/orca/home", directoryHint: .isDirectory), isDefault: false, label: "hello"
        )
        let row = try #require(AgentAccountPanel.make(
            provider: .claudeCode, standings: [standing(home)], codexStorageMode: .file
        ).rows.first)

        #expect(row.removal?.message.hasPrefix(AgentAccountLink.removalMessage) == true)
        #expect(row.removal?.message.contains("deletes") == false)
        #expect(!row.offersSignInAgain)
        #expect(row.note?.contains("another app") == true)
        #expect(AgentAccountSignOut.recovery(provider: .claudeCode, standing: standing(home)) == AgentAccountLink.recovery)
    }
}
