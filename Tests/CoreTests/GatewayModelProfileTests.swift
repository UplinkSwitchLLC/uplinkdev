import Foundation
import Testing
@testable import Core

@Suite("Model profiles: what the gateway knows of each model, and where it learned it", .tags(.agentProtocol))
struct GatewayModelProfileTests {
    private let key = GatewayProfileKey(provider: GatewayProviderID("lab"), model: "m")
    private let early = Date(timeIntervalSince1970: 1_000)
    private let later = Date(timeIntervalSince1970: 2_000)

    @Test("an owner edit wins and is never overwritten by learning, a probe or the provider")
    func ownerEditWins() {
        var profile = GatewayModelProfile(key: key)
        profile.set(\.maxOutputTokens, 8_000, from: .owner, at: early)
        let learned = profile.set(\.maxOutputTokens, 4_000, from: .learned, at: later)
        let declared = profile.set(\.maxOutputTokens, 2_000, from: .declared, at: later)
        #expect(!learned)
        #expect(!declared)
        #expect(profile.maxOutputTokens == GatewayFact(8_000, source: .owner, at: early))
        profile.forgetOwnerEdit(\.maxOutputTokens)
        #expect(profile.maxOutputTokens == nil)
    }

    @Test("a measurement replaces what the provider declared, and the provider's list does not undo it")
    func measurementOutranksDeclaration() {
        var profile = GatewayModelProfile(key: key)
        profile.set(\.contextWindow, 128_000, from: .declared, at: early)
        profile.set(\.contextWindow, 64_000, from: .learned, at: later)
        profile.set(\.contextWindow, 128_000, from: .declared, at: later)
        #expect(profile.contextWindow?.value == 64_000)
        #expect(profile.contextWindow?.source == .learned)
        profile.set(\.contextWindow, 96_000, from: .probed, at: later)
        #expect(profile.contextWindow?.source == .probed)
    }

    @Test("the app's table fills only what nobody else said")
    func tableIsLast() {
        var profile = GatewayModelProfile(key: GatewayProfileKey(provider: GatewayProviderID("p"), model: "gpt-6-luna"))
        GatewayModelCatalogue.fillFromTables(&profile, at: early)
        #expect(profile.inputPrice == GatewayFact(0.10, source: .table, at: early))
        #expect(profile.outputPrice?.value == 0.50)
        profile.set(\.inputPrice, 0.2, from: .declared, at: later)
        #expect(profile.inputPrice?.source == .declared)
        var claude = GatewayModelProfile(key: GatewayProfileKey(provider: GatewayProviderID("p"), model: "anthropic/claude-haiku-4-5-20251001"))
        GatewayModelCatalogue.fillFromTables(&claude, at: early)
        #expect(claude.inputPrice?.value == 1)
        #expect(claude.cachedInputPrice?.value == 0.10)
    }

    @Test("profiles survive a round trip through their setting, keyed by provider and model")
    func roundTrip() throws {
        var profiles = GatewayProfiles()
        profiles.edit(key) { profile in
            profile.set(\.tokenLimitParameter, .maxTokens, from: .learned, at: early)
            profile.refuse("temperature", from: .learned, at: early)
            profile.set(\.reasoning, GatewayReasoningControl(parameter: "reasoning_effort", values: ["low", "high"]), from: .probed, at: early)
        }
        profiles.catalogues[key.provider] = GatewayCatalogueStatus(provider: key.provider, fetchedAt: early, count: 3, failure: "no")
        let raw = try #require(profiles.encoded())
        #expect(raw.contains(#""max_tokens""#))
        #expect(GatewayProfiles.decode(raw) == profiles)
        #expect(GatewayProfiles.decode("not json") == GatewayProfiles())
        #expect(GatewayProfiles.settingKey == "gateway.profiles")
    }

    @Test("a definition typed by hand keeps every value it has, and the profile fills the rest")
    func definitionMerge() {
        var profile = GatewayModelProfile(key: key)
        profile.set(\.contextWindow, 200_000, from: .declared, at: early)
        profile.set(\.maxOutputTokens, 64_000, from: .declared, at: early)
        profile.set(\.tools, false, from: .probed, at: early)
        let manual = GatewayModelDefinition(model: "m", maxOutputTokens: 4_000)
        let merged = profile.definition(over: manual)
        #expect(merged.contextWindow == 200_000)
        #expect(merged.maxOutputTokens == 4_000)
        #expect(merged.supportsTools)
        let alone = profile.definition(over: nil)
        #expect(alone.maxOutputTokens == 64_000)
        #expect(!alone.supportsTools)
    }

    @Test("a launch through the gateway carries the window and output limit the provider listed, with nothing typed")
    func launchCarriesDiscoveredLimits() async {
        let provider = GatewayFixtures.provider("lab", wire: .openAIChat, base: "http://127.0.0.1:9")
        var withList = provider
        withList.discovered = ["m"]
        let book = GatewayProfileBook()
        book.edit(GatewayProfileKey(provider: provider.id, model: "m")) { profile in
            profile.set(\.contextWindow, 131_072, from: .declared, at: early)
            profile.set(\.maxOutputTokens, 16_384, from: .declared, at: early)
        }
        let service = GatewayService(
            configuration: GatewayConfiguration(port: 0, providers: [withList]), secrets: .inMemory(), profiles: book
        )
        await service.start()
        defer { service.stop() }
        let launch = service.launch(for: Session(workspaceID: WorkspaceID("w"), model: "gateway:lab/m"))
        #expect(launch?.definition?.contextWindow == 131_072)
        #expect(launch?.definition?.maxOutputTokens == 16_384)
    }

    @Test("the settings row says each value and where it came from, a hand value marked as the owner's")
    func row() {
        var provider = GatewayFixtures.provider("lab", wire: .openAIChat, base: "http://x", models: [GatewayModelDefinition(model: "a", contextWindow: 8_000)])
        provider.discovered = ["b"]
        var profiles = GatewayProfiles()
        profiles.edit(GatewayProfileKey(provider: provider.id, model: "b")) { profile in
            profile.set(\.maxOutputTokens, 4_000, from: .declared, at: early)
            profile.set(\.tools, true, from: .probed, at: early)
            profile.set(\.reasoning, GatewayReasoningControl.none, from: .learned, at: early)
        }
        let rows = GatewayModelRow.rows(for: provider, profiles: profiles)
        #expect(rows.map(\.key.model) == ["a", "b"])
        #expect(rows[0].isDefinedByHand)
        #expect(rows[0].facts.first?.isOwnerEdit == true)
        #expect(rows[1].facts.map(\.line) == ["output 4.0k, from the provider"])
        #expect(rows[1].capabilities.map(\.line) == ["tools, from a probe", "no reasoning, from a response"])
    }

    @Test("a provider whose list is switched off offers only the models defined by hand")
    func discoveryToggle() {
        var provider = GatewayFixtures.provider("lab", wire: .openAIChat, base: "http://x", models: [GatewayModelDefinition(model: "a")])
        provider.discovered = ["b"]
        #expect(provider.modelNames == ["a", "b"])
        provider.discoversModels = false
        #expect(provider.modelNames == ["a"])
    }
}

@Suite("Reading each provider's model list", .tags(.agentProtocol))
struct GatewayModelCatalogueTests {
    private func models(_ text: String, wire: GatewayWireProtocol = .openAIChat) throws -> [GatewayDiscoveredModel] {
        let json = try #require(GatewayJSON.parse(text))
        return try #require(GatewayModelCatalogue.models(in: json, wire: wire))
    }

    @Test("a plain OpenAI list gives names and nothing else")
    func plainOpenAI() throws {
        let found = try models(#"{"object":"list","data":[{"id":"gpt-6-luna","object":"model","owned_by":"openai"}]}"#)
        #expect(found.map(\.model) == ["gpt-6-luna"])
        #expect(found[0].declaresAnything == false)
    }

    @Test("OpenRouter's list gives the window, the output limit, per-token prices as per million, and capabilities")
    func openRouter() throws {
        let found = try models(#"""
            {"data":[{"id":"z-ai/glm-5","name":"Z.ai: GLM 5","context_length":202752,
            "architecture":{"input_modalities":["text","image"],"output_modalities":["text"]},
            "pricing":{"prompt":"0.0000006","completion":"0.0000022","input_cache_read":"0.00000011"},
            "top_provider":{"context_length":202752,"max_completion_tokens":131072,"is_moderated":false},
            "supported_parameters":["tools","tool_choice","reasoning","include_reasoning","max_tokens","response_format","structured_outputs"]}]}
            """#)
        let glm = try #require(found.first)
        #expect(glm.displayName == "Z.ai: GLM 5")
        #expect(glm.contextWindow == 202_752)
        #expect(glm.maxOutputTokens == 131_072)
        #expect(glm.inputPrice == 0.6)
        #expect(glm.outputPrice == 2.2)
        #expect(glm.cachedInputPrice == 0.11)
        #expect(glm.tools == true)
        #expect(glm.vision == true)
        #expect(glm.reasoning == true)
        #expect(glm.structuredOutput == true)
        #expect(glm.promptCaching == true)
        #expect(glm.parallelToolCalls == nil)
    }

    @Test("a LiteLLM model list gives max input and output tokens, costs and support flags")
    func liteLLM() throws {
        let found = try models(#"""
            {"data":[{"model_name":"deepseek-v4","litellm_params":{"model":"deepseek/deepseek-chat"},
            "model_info":{"max_input_tokens":131072,"max_output_tokens":8192,"input_cost_per_token":2.7e-07,
            "output_cost_per_token":1.1e-06,"cache_read_input_token_cost":7e-08,"supports_function_calling":true,
            "supports_parallel_function_calling":true,"supports_vision":false,"supports_reasoning":false,
            "supports_response_schema":true,"supports_prompt_caching":true}}]}
            """#)
        let model = try #require(found.first)
        #expect(model.model == "deepseek-v4")
        #expect(model.contextWindow == 131_072)
        #expect(model.maxOutputTokens == 8_192)
        #expect(model.inputPrice == 0.27)
        #expect(model.outputPrice == 1.1)
        #expect(model.cachedInputPrice == 0.07)
        #expect(model.tools == true)
        #expect(model.parallelToolCalls == true)
        #expect(model.vision == false)
        #expect(model.reasoning == false)
        #expect(model.structuredOutput == true)
        #expect(model.promptCaching == true)
    }

    @Test("Anthropic's list, as the local proxy answers it, gives max input tokens and max tokens")
    func anthropic() throws {
        let found = try models(#"""
            {"data":[{"created_at":"2026-11-29T01:35:09Z","display_name":"claude-haiku-4-5-20251001",
            "id":"claude-haiku-4-5-20251001","max_input_tokens":200000,"max_tokens":64000,"object":"model",
            "owned_by":"anthropic","type":"model"},{"type":"model","id":"claude-sonnet-5-5","display_name":"Claude Sonnet 5.5"}],
            "first_id":"claude-haiku-4-5-20251001","has_more":false}
            """#, wire: .anthropicMessages)
        #expect(found.map(\.model) == ["claude-haiku-4-5-20251001", "claude-sonnet-5-5"])
        #expect(found[0].displayName == nil)
        #expect(found[0].contextWindow == 200_000)
        #expect(found[0].maxOutputTokens == 64_000)
        #expect(found[1].displayName == "Claude Sonnet 5.5")
    }

    @Test("Gemini's list gives token limits and thinking, and leaves out models that cannot generate")
    func gemini() throws {
        let found = try models(#"""
            {"models":[{"name":"models/gemini-3-flash","displayName":"Gemini 3 Flash","inputTokenLimit":1048576,
            "outputTokenLimit":65536,"supportedGenerationMethods":["generateContent","countTokens"],"thinking":true},
            {"name":"models/text-embedding-005","supportedGenerationMethods":["embedContent"]}]}
            """#, wire: .gemini)
        #expect(found.map(\.model) == ["gemini-3-flash"])
        #expect(found[0].displayName == "Gemini 3 Flash")
        #expect(found[0].contextWindow == 1_048_576)
        #expect(found[0].maxOutputTokens == 65_536)
        #expect(found[0].reasoning == true)
    }

    @Test("what the list declares goes into the profile as declared, and the table fills the price it left out")
    func appliedToProfile() throws {
        let found = try models(#"{"data":[{"id":"gpt-6-luna","context_length":400000}]}"#)
        var profile = GatewayModelProfile(key: GatewayProfileKey(provider: GatewayProviderID("p"), model: "gpt-6-luna"))
        let date = Date(timeIntervalSince1970: 5)
        GatewayModelCatalogue.apply(found[0], to: &profile, wire: .openAIChat, at: date)
        #expect(profile.contextWindow == GatewayFact(400_000, source: .declared, at: date))
        #expect(profile.inputPrice?.source == .table)
        #expect(profile.maxOutputTokens == nil)
    }
}
