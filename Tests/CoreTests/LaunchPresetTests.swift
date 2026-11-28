import Foundation
import Testing
@testable import Core

@Suite("Launch presets")
struct LaunchPresetTests {
    static let currentBuild = """
        {"presets":[{"id":"a","name":"Opus 5 High","model":"opus","effort":"high","backend":"claudeCode",\
        "outputStyle":"Explanatory","permissionMode":"bypassPermissions"},{"id":"b","name":"Sol Low",\
        "model":"gpt-5.6-sol","effort":"low","backend":"codex","outputStyle":"default","permissionMode":"autoReview"}],\
        "defaultID":"a"}
        """

    static func object(_ raw: String?) throws -> NSDictionary {
        let data = try #require(raw?.data(using: .utf8))
        return try #require(try JSONSerialization.jsonObject(with: data) as? NSDictionary)
    }

    @Test("A list a current build wrote loads and encodes back to the same JSON, with no new keys")
    func oldJSONRoundTrips() throws {
        let list = ModelPresetList.decode(Self.currentBuild)
        #expect(list.presets.count == 2)
        #expect(try Self.object(list.encoded()) == Self.object(Self.currentBuild))
        let presets = try #require(try Self.object(list.encoded())["presets"] as? [NSDictionary])
        let keys = Set(presets.flatMap { $0.allKeys.compactMap { $0 as? String } })
        #expect(keys == ["id", "name", "model", "effort", "backend", "outputStyle", "permissionMode"])
    }

    @Test("Every launch field is unset on a stored preset that never had one")
    func newFieldsDefault() throws {
        let preset = try #require(ModelPresetList.decode(Self.currentBuild).presets.first)
        #expect(preset.account == nil)
        #expect(preset.mcpServers == nil)
        #expect(preset.skills == nil)
        #expect(preset.baseBranch == nil)
        #expect(preset.count == nil)
        #expect(preset.parallelCount == 1)
        #expect(preset.launchSkills.isEmpty)
        #expect(preset.launchBaseBranch == nil)
        #expect(preset.launchAccount == nil)
    }

    @Test("Launch fields survive a save and a load")
    func launchFieldsRoundTrip() {
        let preset = ModelPreset(
            name: "Review", model: "gateway:abliterated", effort: "high", backend: .kilo, permissionMode: .auto,
            account: .named(AgentAccountID("work")), mcpServers: [MCPServerID("github")], skills: ["review-diff"],
            baseBranch: "release", count: 3
        )
        let list = ModelPresetList(presets: [preset])
        #expect(ModelPresetList.decode(list.encoded()) == list)
    }

    @Test("The account is written as an object, so no account id can be mistaken for the pool")
    func accountCoding() throws {
        let pool = try JSONEncoder().encode(LaunchAccount.pool)
        let named = try JSONEncoder().encode(LaunchAccount.named(AgentAccountID("pool")))
        #expect(String(decoding: pool, as: UTF8.self) == #"{"kind":"pool"}"#)
        #expect(try JSONDecoder().decode(LaunchAccount.self, from: named) == .named(AgentAccountID("pool")))
        #expect(try JSONDecoder().decode(LaunchAccount.self, from: pool) == .pool)
    }

    @Test("The count is held to one to eight, and settling drops what is the default")
    func settling() {
        var preset = ModelPreset(name: "P", model: "opus", effort: "high", backend: .codex, permissionMode: .auto)
        preset.count = 12
        preset.skills = []
        preset.baseBranch = "  "
        preset.account = .pool
        preset.mcpServers = [MCPServerID("b"), MCPServerID("a"), MCPServerID("b")]
        #expect(preset.parallelCount == 8)
        let settled = preset.settlingLaunchFields()
        #expect(settled.count == 8)
        #expect(settled.skills == nil)
        #expect(settled.baseBranch == nil)
        #expect(settled.account == nil)
        #expect(settled.mcpServers == [MCPServerID("a"), MCPServerID("b")])
        preset.count = 0
        #expect(preset.parallelCount == 1)
        #expect(preset.settlingLaunchFields().count == nil)
    }
}
