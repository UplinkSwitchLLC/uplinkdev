import Foundation
import Testing
@testable import Core

@Suite("Seeding projects grouped by profile")
struct ProjectSeedTests {
    @Test("a seed creates its profiles, adds each repository once, and a second run changes nothing")
    func seedsOnce() async throws {
        let first = try await TempRepo()
        defer { first.cleanUp() }
        let second = try await TempRepo()
        defer { second.cleanUp() }
        let missing = TestScratch.unique("not-a-repository")
        try FileManager.default.createDirectory(atPath: missing, withIntermediateDirectories: true)
        let manager = WorkspaceManager(
            store: try makeTestStore("seed"), workspacesRoot: URL(filePath: TestScratch.unique("seed-root"))
        )
        let seed = try ProjectSeed.read(Data("""
            {"groups": [
              {"profile": "Uplink Switch LLC", "symbol": "bolt", "projects": ["\(first.path)", "\(missing)"]},
              {"profile": "Northwind LLC", "projects": ["\(second.path)", "\(first.path)"]}
            ]}
            """.utf8))

        let report = try await ProjectSeeder.apply(seed, manager: manager)

        let profiles = try await manager.store.profiles()
        let uplink = try #require(profiles.first { $0.name == "Uplink Switch LLC" })
        let northwind = try #require(profiles.first { $0.name == "Northwind LLC" })
        #expect(report.profilesCreated == ["Uplink Switch LLC", "Northwind LLC"])
        #expect(uplink.symbol == "bolt")
        #expect(northwind.symbol == ProjectSeeder.defaultSymbol)
        #expect(uplink.colour != northwind.colour)
        #expect(report.added.count == 2)
        #expect(report.elsewhere.count == 1)
        #expect(report.refused.map(\.path) == [missing])
        let repos = try await manager.store.repos()
        #expect(repos.count == 2)
        #expect(repos.contains { $0.profileID == uplink.id })
        #expect(repos.contains { $0.profileID == northwind.id })

        let again = try await ProjectSeeder.apply(seed, manager: manager)
        #expect(again.profilesCreated.isEmpty)
        #expect(again.added.isEmpty)
        #expect(again.kept.count == 2)
        #expect(try await manager.store.profiles().count == profiles.count)
        #expect(try await manager.store.repos().count == 2)
        #expect(again.lines.contains("Projects added: 0"))
    }
}
