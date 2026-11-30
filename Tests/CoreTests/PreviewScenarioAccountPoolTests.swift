import Foundation
import Testing
@testable import Core

@Suite("A Claude account pool in a preview scenario")
struct PreviewScenarioAccountPoolTests {
    private let json = #"""
        {"projects":[{"name":"a"}],
         "accounts":[
           {"provider":"claudeCode","email":"ada@home.example","plan":"Max"},
           {"provider":"claudeCode","email":"ada@studio.example","plan":"Max","label":"studio"},
           {"provider":"claudeCode","email":"ada@lab.example","plan":"Pro","label":"lab"}],
         "agentSettings":{"pool":{
           "members":["default","studio","lab"],
           "limitedMinutes":{"lab":47},
           "activeWorkspaces":{"studio":2},
           "rotation":"automatic"}}}
        """#

    @Test("the pool names its members by label, with default for this Mac's own login")
    func membersByLabel() throws {
        let pool = try #require(try PreviewScenario.read(Data(json.utf8)).agentSettings?.pool)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let made = pool.pool(holder: .initial, at: now)
        #expect(made.members(of: .initial) == [
            AgentAccountHome.defaultID(for: .claudeCode),
            AgentAccountID("preview.claudeCode.studio"),
            AgentAccountID("preview.claudeCode.lab"),
        ])
        #expect(made.rotation == .automatic)
        #expect(made.autoPick)
        #expect(made.cooldown(of: AgentAccountID("preview.claudeCode.lab"), at: now)?.until == now.addingTimeInterval(47 * 60))
        #expect(made.cooldown(of: AgentAccountID("preview.claudeCode.studio"), at: now) == nil)
        #expect(pool.activity == [AgentAccountID("preview.claudeCode.studio"): 2])
    }

    @Test("a pool naming an account the scenario does not make, or a limit already over, is refused", arguments: [
        (#"{"members":["night"]}"#, "names night"),
        (#"{"activeWorkspaces":{"night":1}}"#, "names night"),
        (#"{"limitedMinutes":{"default":0}}"#, "has to end in the future"),
    ])
    func refuses(pool: String, reason: String) {
        let json = #"{"projects":[{"name":"a"}],"accounts":[{"provider":"claudeCode","email":"a@b.example"}],"agentSettings":{"pool":"#
            + pool + "}}"
        do {
            _ = try PreviewScenario.read(Data(json.utf8))
            Issue.record("\(pool) was accepted")
        } catch PreviewScenarioError.invalid(let problems) {
            #expect(problems.count == 1)
            #expect(problems.first?.contains(reason) == true)
        } catch {
            Issue.record("\(pool) failed to read rather than being judged: \(error)")
        }
    }
}
