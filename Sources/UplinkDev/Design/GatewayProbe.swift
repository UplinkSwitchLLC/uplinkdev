import AppKit
import Core
import SwiftUI

#if DEBUG
@MainActor
enum GatewayProbe {
    private static let flag = "--gateway-probe"

    static var isRequested: Bool { CommandLine.arguments.contains(flag) }

    static func runAndExit() -> Never {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { await run() }
        RunLoop.main.run()
        exit(1)
    }

    private static var directory: String {
        ProbeHarness.text(flag, or: NSTemporaryDirectory() + "uplinkdev-gateway")
    }

    private struct Scene {
        var name: String
        var size: CGSize
        var view: AnyView
    }

    private static let lab = GatewayProvider(
        id: GatewayProviderID("lab"), displayName: "Lab server", wire: .openAIChat, baseURL: "http://10.0.0.5:8080/v1",
        apiKeyRef: "provider.lab",
        models: [GatewayModelDefinition(
            model: "local-27b", contextWindow: 131_072, maxOutputTokens: 8_192,
            inputPrice: 0.2, cachedInputPrice: 0.05, outputPrice: 0.6
        )],
        discovered: ["local-27b", "local-9b", "embed-small"]
    )

    private static let relay = GatewayProvider(
        id: GatewayProviderID("relay"), displayName: "Relay", wire: .anthropicMessages, baseURL: "https://relay.example",
        apiKeyRef: "provider.relay", headers: [GatewayHeader(name: "x-team", value: "tools")],
        discovered: ["claude-opus-5-5", "claude-sonnet-5-5"]
    )

    private static var configuration: GatewayConfiguration {
        GatewayConfiguration(
            providers: [lab, relay],
            aliases: [
                GatewayModelAlias(
                    alias: "abliterated",
                    primary: GatewayRouteTarget(provider: lab.id, model: "local-27b", reasoningEffort: "high"),
                    fallbacks: [GatewayRouteTarget(provider: relay.id, model: "claude-sonnet-5-5")],
                    maxRequestCost: 0.5
                ),
                GatewayModelAlias(alias: "fast", primary: GatewayRouteTarget(provider: lab.id, model: "local-9b")),
            ],
            budget: GatewayBudgetLimits(globalDaily: 40, workspaceDaily: 8),
            capturesBodies: true
        )
    }

    private static var profiles: GatewayProfiles {
        let date = Date(timeIntervalSince1970: 1_795_900_000)
        var profiles = GatewayProfiles()
        profiles.edit(GatewayProfileKey(provider: lab.id, model: "local-9b")) { profile in
            profile.set(\.contextWindow, 131_072, from: .declared, at: date)
            profile.set(\.maxOutputTokens, 16_384, from: .learned, at: date)
            profile.set(\.minimumOutputBudget, 256, from: .probed, at: date)
            profile.set(\.tokenLimitParameter, .maxTokens, from: .learned, at: date)
            profile.refuse("temperature", from: .learned, at: date)
            profile.set(\.tools, true, from: .probed, at: date)
            profile.set(\.toolCalls, .field, from: .probed, at: date)
            profile.set(\.parallelToolCalls, false, from: .probed, at: date)
            profile.set(\.reasoning, GatewayReasoningControl(parameter: "reasoning_effort"), from: .probed, at: date)
            profile.set(\.streamUsage, true, from: .probed, at: date)
            profile.set(\.inputPrice, 0.1, from: .owner, at: date)
            profile.set(\.outputPrice, 0.4, from: .owner, at: date)
            profile.probedAt = date
        }
        profiles.edit(GatewayProfileKey(provider: lab.id, model: "embed-small")) { profile in
            profile.set(\.contextWindow, 8_192, from: .declared, at: date)
        }
        profiles.catalogues[lab.id] = GatewayCatalogueStatus(provider: lab.id, fetchedAt: date, count: 3)
        profiles.catalogues[relay.id] = GatewayCatalogueStatus(provider: relay.id, fetchedAt: date, count: 2, failure: "The provider answered 401: invalid x-api-key")
        return profiles
    }

    private static var reports: [GatewayProfileKey: GatewayProbeReport] {
        let key = GatewayProfileKey(provider: lab.id, model: "local-9b")
        return [key: GatewayProbeReport(key: key, results: [
            GatewayProbeResult(name: "Output limit", outcome: .passed, detail: "Ran out of output at 16 tokens, having spent them on reasoning; answered with 256."),
            GatewayProbeResult(name: "Forced tool call", outcome: .passed, detail: "The call arrived in the API's tool field."),
            GatewayProbeResult(name: "Parallel tool calls", outcome: .failed, detail: "1 call came back where two were asked for."),
        ], requests: 8, finishedAt: Date(timeIntervalSince1970: 1_795_900_000))]
    }

    private static var records: [GatewayRequestRecord] {
        let workspace = GatewayCaller.workspace(WorkspaceID("w1"))
        var first = GatewayRequestRecord(
            caller: workspace, clientWire: .anthropicMessages, path: "/v1/messages",
            requestedModel: "abliterated", isStreaming: true
        )
        first.alias = "abliterated"
        first.provider = lab.id
        first.upstreamModel = "local-27b"
        first.upstreamHost = "10.0.0.5"
        first.upstreamWire = .openAIChat
        first.status = 200
        first.firstTokenAfter = 0.38
        first.duration = 6.4
        first.usage = GatewayUsage(freshInput: 2_400, cacheRead: 41_000, output: 820)
        first.cost = 0.0031
        first.notes = ["left out: metadata"]
        first.requestBody = Data(#"{"model":"local-27b","messages":[{"role":"system","content":"You are a coding agent."},{"role":"user","content":"open a.txt"}],"tools":[{"type":"function","function":{"name":"read_file","parameters":{"type":"object","required":["path"],"properties":{"path":{"type":"string"}}}}}],"stream":true}"#.utf8)

        var second = GatewayRequestRecord(
            caller: workspace, clientWire: .anthropicMessages, path: "/v1/messages",
            requestedModel: "abliterated", isStreaming: true
        )
        second.alias = "abliterated"
        second.provider = relay.id
        second.upstreamModel = "claude-sonnet-5-5"
        second.upstreamHost = "relay.example"
        second.upstreamWire = .anthropicMessages
        second.status = 200
        second.firstTokenAfter = 1.2
        second.duration = 14.9
        second.usage = GatewayUsage(freshInput: 900, cacheRead: 0, cacheWrite: 52_000, output: 2_100)
        second.cost = 0.2284
        second.hops = [GatewayHop(provider: lab.id, model: "local-27b", host: "10.0.0.5", status: 429, reason: "queue full")]

        var third = GatewayRequestRecord(
            caller: workspace, clientWire: .openAIResponses, path: "/v1/responses",
            requestedModel: "fast", isStreaming: true
        )
        third.alias = "fast"
        third.provider = lab.id
        third.upstreamModel = "local-9b"
        third.upstreamHost = "10.0.0.5"
        third.upstreamWire = .openAIChat

        var fourth = GatewayRequestRecord(
            caller: workspace, clientWire: .openAIChat, path: "/v1/chat/completions",
            requestedModel: "nope", isStreaming: false
        )
        fourth.status = 404
        fourth.duration = 0.002
        fourth.failure = "No alias or provider model is called \"nope\". Use an alias, or provider/model."
        return [fourth, first, second, third]
    }

    private static func scenes() -> [Scene] {
        let configuration = configuration
        let list = records
        return [
            Scene(name: "settings", size: CGSize(width: 720, height: 1_620), view: AnyView(
                GatewaySettingsView().environment(AppModel())
            )),
            Scene(name: "provider-editor", size: CGSize(width: 560, height: 680), view: AnyView(
                GatewayProviderEditor(
                    draft: GatewayProviderDraft(provider: lab, taken: [], hasKey: true), onSave: { _, _ in }, onCancel: {}
                )
            )),
            Scene(name: "models", size: CGSize(width: 640, height: 640), view: AnyView(
                GatewayModelsSheet(providerID: lab.id, onDone: {})
            )),
            Scene(name: "models-failed", size: CGSize(width: 640, height: 400), view: AnyView(
                GatewayModelsSheet(providerID: relay.id, onDone: {})
            )),
            Scene(name: "profile-editor", size: CGSize(width: 480, height: 600), view: AnyView(
                GatewayProfileEditor(
                    row: GatewayModelRow.row(
                        for: GatewayProfileKey(provider: lab.id, model: "local-9b"), provider: lab,
                        profile: profiles[GatewayProfileKey(provider: lab.id, model: "local-9b")]
                    ),
                    profile: profiles[GatewayProfileKey(provider: lab.id, model: "local-9b")]
                        ?? GatewayModelProfile(key: GatewayProfileKey(provider: lab.id, model: "local-9b")),
                    wire: lab.wire, onSave: { _ in }, onCancel: {}
                )
            )),
            Scene(name: "alias-editor", size: CGSize(width: 520, height: 640), view: AnyView(
                GatewayAliasEditor(
                    draft: GatewayAliasDraft(alias: configuration.aliases[0]), providers: configuration.providers,
                    onSave: { _ in }, onCancel: {}
                )
            )),
            Scene(name: "wire-list", size: CGSize(width: 380, height: 420), view: AnyView(
                WireInspectorBody(records: list, selected: .constant(nil), isCapturing: true, onClear: {})
            )),
            Scene(name: "wire-detail", size: CGSize(width: 380, height: 760), view: AnyView(
                WireInspectorBody(records: list, selected: .constant(list[1].id), isCapturing: true, onClear: {})
            )),
            Scene(name: "wire-empty", size: CGSize(width: 380, height: 300), view: AnyView(
                WireInspectorBody(records: [], selected: .constant(nil), isCapturing: false, onClear: {})
            )),
        ]
    }

    private static func run() async {
        do {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        } catch {
            FileHandle.standardError.write(Data("\(directory): \(error)\n".utf8))
            exit(1)
        }
        GatewayModel.shared.seed(
            configuration,
            status: GatewayStatus(state: .running(port: 41_415), preferredPort: 41_414),
            keyed: [lab.id, relay.id],
            spentToday: 3.4172,
            profiles: profiles,
            reports: reports
        )
        var written = 0
        var wanted = 0
        for scene in scenes() {
            for scheme in [ColorScheme.light, .dark] {
                wanted += 1
                guard let drawn = await OffscreenSnapshot.png(
                    of: scene.view, size: scene.size, scheme: scheme, background: Palette.surface
                ) else { continue }
                do {
                    try drawn.write(to: URL(filePath: directory + "/\(scene.name)-\(scheme).png"))
                    written += 1
                } catch {
                    FileHandle.standardError.write(Data("\(scene.name): \(error)\n".utf8))
                }
            }
        }
        FileHandle.standardError.write(Data("wrote \(written) of \(wanted)\n".utf8))
        exit(written == wanted ? 0 : 1)
    }
}
#endif
