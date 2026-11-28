import Testing
import Foundation
@testable import Core

private let gateway = GatewayLaunch(
    environment: GatewayEnvironment(baseURL: "http://127.0.0.1:41414", token: "udgw-token"),
    model: "fast",
    offered: ["fast"]
)

private func inline(_ dialect: ACPDialect, _ gateway: GatewayLaunch?, _ mode: PermissionMode, asks: Bool = false) -> GatewayJSON? {
    let variable = dialect.inlineConfigurationVariable ?? ""
    return dialect.environment(for: gateway, permissionMode: mode, asksEveryCall: asks)[variable].flatMap(GatewayJSON.parse)
}

@Suite("Kilo dialect")
struct KiloDialectTests {
    @Test("Kilo starts as kilo acp with nothing else on the command line, whatever the mode")
    func launchShape() {
        let configuration = ACPClient.Configuration(
            dialect: .kilo, executable: "kilo", cwd: "/tmp/w", environment: ["PATH": "/usr/bin"],
            model: "easycli/gpt-6-sol", alwaysApprove: true
        )
        #expect(ACPClient.launch(configuration).arguments == ["acp"])
        #expect(ACPDialect.kilo.modelSelection == .configOption)
        #expect(ACPDialect.kilo.answersAsksWhenBypassing)
        #expect(!ACPDialect.grok.answersAsksWhenBypassing)
        #expect(!ACPDialect.antigravity.answersAsksWhenBypassing)
    }

    @Test("permission modes map onto Kilo's modes: plan is plan and everything else is code")
    func modes() {
        let dialect = ACPDialect.kilo
        #expect(dialect.mode(for: .plan, asksEveryCall: false) == "plan")
        for mode in [PermissionMode.auto, .acceptEdits, .autoReview, .bypassPermissions] {
            #expect(dialect.mode(for: mode, asksEveryCall: false) == "code")
        }
        #expect(dialect.mode(for: .plan, asksEveryCall: true) == "code")
        #expect(ACPDialect.openCode.mode(for: .plan, asksEveryCall: false) == "plan")
    }

    @Test("the asking modes ask for commands and fetches, plan and an orchestrator ask for edits too, and bypass sets nothing")
    func permissionPerMode() throws {
        let edits = try #require(inline(.kilo, nil, .acceptEdits)?["permission"])
        #expect(edits.members?.map(\.key) == ["bash", "webfetch"])
        #expect(edits["bash"]?["*"]?.string == "ask")
        #expect(edits["webfetch"]?.string == "ask")
        #expect(inline(.kilo, nil, .auto)?["permission"] == edits)
        #expect(inline(.kilo, nil, .autoReview)?["permission"] == edits)

        let plan = try #require(inline(.kilo, nil, .plan)?["permission"])
        #expect(plan.members?.map(\.key) == ["edit", "bash", "webfetch"])
        #expect(plan["edit"]?["*"]?.string == "ask")
        #expect(inline(.kilo, nil, .bypassPermissions, asks: true)?["permission"] == plan)

        #expect(ACPDialect.kilo.environment(for: nil, permissionMode: .bypassPermissions).isEmpty)
        #expect(ACPDialect.kilo.environment(for: nil).isEmpty)
    }

    @Test("the gateway's provider and the permission rules go to Kilo as one inline value")
    func oneInlineValue() throws {
        let environment = ACPDialect.kilo.environment(for: gateway, permissionMode: .acceptEdits)
        #expect(environment.keys.sorted() == ["KILO_CONFIG_CONTENT"])
        let content = try #require(environment["KILO_CONFIG_CONTENT"].flatMap(GatewayJSON.parse))
        #expect(content.members?.map(\.key) == ["provider", "permission"])
        #expect(content["provider"]?["uplinkdev"]?["options"]?["baseURL"]?.string == "http://127.0.0.1:41414/v1")
        #expect(content["permission"]?["bash"]?["*"]?.string == "ask")

        let bypass = try #require(ACPDialect.kilo.environment(for: gateway, permissionMode: .bypassPermissions)["KILO_CONFIG_CONTENT"])
        #expect(GatewayJSON.parse(bypass)?["permission"] == nil)
        #expect(GatewayJSON.parse(bypass)?["provider"] != nil)
        #expect(ACPDialect.kilo.model(for: gateway) == "uplinkdev/fast")
    }

    @Test("Grok and Antigravity are given no inline value in any mode")
    func othersUntouched() {
        for mode in PermissionMode.allCases {
            #expect(ACPDialect.grok.environment(for: gateway, permissionMode: mode).isEmpty)
            #expect(ACPDialect.antigravity.environment(for: nil, permissionMode: mode).isEmpty)
        }
    }
}
