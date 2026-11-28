import Foundation
import Testing
@testable import Core

@Suite("Gateway provider and configuration", .tags(.agentProtocol))
struct GatewayProviderTests {
    private func provider(
        _ wire: GatewayWireProtocol,
        base: String? = nil,
        auth: GatewayAuthStyle = .automatic,
        headers: [GatewayHeader] = []
    ) -> GatewayProvider {
        GatewayProvider(
            id: GatewayProviderID("p"),
            displayName: "P",
            wire: wire,
            baseURL: base ?? wire.defaultBaseURL,
            authStyle: auth,
            headers: headers
        )
    }

    private func decodeProvider(_ json: String) throws -> GatewayProvider {
        try JSONDecoder().decode(GatewayProvider.self, from: Data(json.utf8))
    }

    @Test("completionURL for the OpenAI protocols appends the path with or without a trailing slash")
    func openAICompletionURLs() {
        #expect(provider(.openAIChat, base: "https://api.example.com/v1").completionURL(model: "m", streams: false)?.absoluteString == "https://api.example.com/v1/chat/completions")
        #expect(provider(.openAIChat, base: "https://api.example.com/v1/").completionURL(model: "m", streams: true)?.absoluteString == "https://api.example.com/v1/chat/completions")
        #expect(provider(.openAIResponses, base: "https://api.example.com/v1").completionURL(model: "m", streams: false)?.absoluteString == "https://api.example.com/v1/responses")
        #expect(provider(.openAIResponses, base: " https://api.example.com/v1// ").completionURL(model: "m", streams: false)?.absoluteString == "https://api.example.com/v1/responses")
    }

    @Test("completionURL for Anthropic adds v1 unless the base already ends in it")
    func anthropicCompletionURLs() {
        #expect(provider(.anthropicMessages, base: "https://api.anthropic.com").completionURL(model: "m", streams: false)?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(provider(.anthropicMessages, base: "https://api.anthropic.com/").completionURL(model: "m", streams: false)?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(provider(.anthropicMessages, base: "https://proxy.example.com/v1").completionURL(model: "m", streams: false)?.absoluteString == "https://proxy.example.com/v1/messages")
        #expect(provider(.anthropicMessages, base: "https://proxy.example.com/v1/").completionURL(model: "m", streams: true)?.absoluteString == "https://proxy.example.com/v1/messages")
    }

    @Test("completionURL for Gemini names the model and picks the streaming method")
    func geminiCompletionURLs() {
        let gemini = provider(.gemini, base: "https://generativelanguage.googleapis.com/v1beta/")
        #expect(gemini.completionURL(model: "gemini-2.5-pro", streams: false)?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-pro:generateContent")
        #expect(gemini.completionURL(model: "gemini-2.5-pro", streams: true)?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-pro:streamGenerateContent?alt=sse")
        #expect(gemini.completionURL(model: "my model#1", streams: false)?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/models/my%20model%231:generateContent")
    }

    @Test("modelsURL follows the same base rules for every protocol")
    func modelsURLs() {
        #expect(provider(.openAIChat, base: "https://a.example/v1/").modelsURL?.absoluteString == "https://a.example/v1/models")
        #expect(provider(.openAIResponses, base: "https://a.example/v1").modelsURL?.absoluteString == "https://a.example/v1/models")
        #expect(provider(.gemini, base: "https://a.example/v1beta").modelsURL?.absoluteString == "https://a.example/v1beta/models")
        #expect(provider(.anthropicMessages, base: "https://a.example").modelsURL?.absoluteString == "https://a.example/v1/models")
        #expect(provider(.anthropicMessages, base: "https://a.example/v1/").modelsURL?.absoluteString == "https://a.example/v1/models")
    }

    @Test("automatic auth uses each protocol's own header")
    func automaticHeaders() {
        #expect(provider(.openAIChat).requestHeaders(apiKey: "k")["authorization"] == "Bearer k")
        #expect(provider(.openAIResponses).requestHeaders(apiKey: "k")["authorization"] == "Bearer k")
        let anthropic = provider(.anthropicMessages).requestHeaders(apiKey: "k")
        #expect(anthropic["x-api-key"] == "k")
        #expect(anthropic["authorization"] == nil)
        #expect(anthropic["anthropic-version"] == "2023-06-01")
        let gemini = provider(.gemini).requestHeaders(apiKey: "k")
        #expect(gemini["x-goog-api-key"] == "k")
        #expect(gemini["authorization"] == nil)
        #expect(gemini["anthropic-version"] == nil)
    }

    @Test("an explicit auth style overrides the protocol's own for every protocol")
    func explicitAuthStyles() {
        for wire in GatewayWireProtocol.allCases {
            let bearer = provider(wire, auth: .bearer).requestHeaders(apiKey: "k")
            #expect(bearer["authorization"] == "Bearer k")
            #expect(bearer["x-api-key"] == nil)
            #expect(bearer["x-goog-api-key"] == nil)
            let key = provider(wire, auth: .apiKeyHeader).requestHeaders(apiKey: "k")
            #expect(key["x-api-key"] == "k")
            #expect(key["authorization"] == nil)
            let none = provider(wire, auth: .none).requestHeaders(apiKey: "k")
            #expect(none["authorization"] == nil)
            #expect(none["x-api-key"] == nil)
            #expect(none["x-goog-api-key"] == nil)
        }
    }

    @Test("no key, or an empty key, means no auth header at all")
    func missingKey() {
        for wire in GatewayWireProtocol.allCases {
            for key in [nil, ""] as [String?] {
                let headers = provider(wire).requestHeaders(apiKey: key)
                #expect(headers["authorization"] == nil)
                #expect(headers["x-api-key"] == nil)
                #expect(headers["x-goog-api-key"] == nil)
            }
        }
        #expect(provider(.anthropicMessages).requestHeaders(apiKey: nil)["anthropic-version"] == "2023-06-01")
    }

    @Test("custom headers override the computed ones in any case, can replace anthropic-version, and empty names are skipped")
    func customHeaders() {
        let custom = [
            GatewayHeader(name: "Authorization", value: "Token z"),
            GatewayHeader(name: "Anthropic-Version", value: "2024-01-01"),
            GatewayHeader(name: "X-Org", value: "acme"),
            GatewayHeader(name: "", value: "ignored"),
        ]
        let headers = provider(.anthropicMessages, auth: .bearer, headers: custom).requestHeaders(apiKey: "k")
        #expect(headers["authorization"] == "Token z")
        #expect(headers["anthropic-version"] == "2024-01-01")
        #expect(headers["x-org"] == "acme")
        #expect(headers.fields.filter { $0.name.lowercased() == "anthropic-version" }.count == 1)
        #expect(headers.fields.filter { $0.name.lowercased() == "authorization" }.count == 1)
        #expect(!headers.fields.contains { $0.value == "ignored" })
        let carrying = provider(.openAIChat, auth: .none, headers: [GatewayHeader(name: "api-key", value: "secret")]).requestHeaders(apiKey: nil)
        #expect(carrying["api-key"] == "secret")
    }

    @Test("modelNames lists custom models first and drops duplicates between custom and discovered")
    func modelNames() {
        var value = provider(.openAIChat)
        value.models = [GatewayModelDefinition(model: "a"), GatewayModelDefinition(model: "b")]
        value.discovered = ["b", "c", "a", "c"]
        #expect(value.modelNames == ["a", "b", "c"])
        #expect(value.definition(of: "b")?.model == "b")
        #expect(value.definition(of: "c") == nil)
    }

    @Test("a model with no prices has no price")
    func unpricedModel() {
        let model = GatewayModelDefinition(model: "m", cachedInputPrice: 1)
        #expect(!model.isPriced)
        #expect(model.price == nil)
    }

    @Test("a priced model prices cached input at the cached rate, falling back to the input rate")
    func pricedModel() throws {
        let both = try #require(GatewayModelDefinition(model: "m", inputPrice: 3, cachedInputPrice: 0.3, outputPrice: 15).price)
        #expect(both.input == 3)
        #expect(both.cacheRead == 0.3)
        #expect(both.output == 15)
        #expect(both.cacheWriteShort == 3)
        #expect(both.cacheWriteLong == 3)
        let fallback = try #require(GatewayModelDefinition(model: "m", inputPrice: 2, outputPrice: 8).price)
        #expect(fallback.cacheRead == 2)
        let outputOnly = try #require(GatewayModelDefinition(model: "m", outputPrice: 8).price)
        #expect(outputOnly.input == 0)
        #expect(outputOnly.cacheRead == 0)
        #expect(outputOnly.output == 8)
    }

    @Test("titles fall back to the identifier")
    func titles() {
        #expect(GatewayModelDefinition(model: "m").title == "m")
        #expect(GatewayModelDefinition(model: "m", displayName: "Model").title == "Model")
        var value = provider(.openAIChat)
        value.displayName = ""
        #expect(value.title == "p")
    }

    @Test("slug lowercases, joins words with hyphens and avoids taken identifiers")
    func slugs() {
        #expect(GatewayProvider.slug(for: "My Provider!", taken: []).rawValue == "my-provider")
        #expect(GatewayProvider.slug(for: "  OpenAI -- Proxy  ", taken: []).rawValue == "openai-proxy")
        #expect(GatewayProvider.slug(for: "!!!", taken: []).rawValue == "provider")
        let taken: Set<GatewayProviderID> = [GatewayProviderID("openai"), GatewayProviderID("openai-2")]
        #expect(GatewayProvider.slug(for: "OpenAI", taken: taken).rawValue == "openai-3")
    }

    @Test("a provider with every optional key omitted gets the defaults and reads the wire from the key protocol")
    func providerDefaults() throws {
        let value = try decodeProvider("{\"id\":\"x\",\"protocol\":\"anthropic_messages\",\"baseURL\":\"https://a.example\"}")
        #expect(value.id.rawValue == "x")
        #expect(value.wire == .anthropicMessages)
        #expect(value.displayName == "")
        #expect(value.apiKeyRef == nil)
        #expect(value.authStyle == .automatic)
        #expect(value.headers.isEmpty)
        #expect(value.discoversModels)
        #expect(value.models.isEmpty)
        #expect(value.discovered.isEmpty)
        #expect(value.isEnabled)
        let encoded = String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
        #expect(encoded.contains("\"protocol\":\"anthropic_messages\""))
        #expect(!encoded.contains("\"wire\""))
    }

    @Test("a provider without a protocol or a base URL fails to decode")
    func providerRequiredKeys() {
        #expect(throws: DecodingError.self) { try decodeProvider("{\"id\":\"x\",\"baseURL\":\"https://a\"}") }
        #expect(throws: DecodingError.self) { try decodeProvider("{\"id\":\"x\",\"protocol\":\"gemini\"}") }
        #expect(throws: DecodingError.self) { try decodeProvider("{\"id\":\"x\",\"protocol\":\"nope\",\"baseURL\":\"https://a\"}") }
    }

    @Test("a model definition with only a name gets the defaults")
    func modelDefaults() throws {
        let value = try JSONDecoder().decode(GatewayModelDefinition.self, from: Data("{\"model\":\"m\"}".utf8))
        #expect(value == GatewayModelDefinition(model: "m"))
        #expect(value.supportsTools)
        #expect(!value.supportsReasoning)
        #expect(value.contextWindow == nil)
    }

    @Test("a configuration with every key omitted gets the defaults, as does an alias with only its required keys")
    func configurationDefaults() throws {
        let empty = try JSONDecoder().decode(GatewayConfiguration.self, from: Data("{}".utf8))
        #expect(empty == GatewayConfiguration())
        #expect(empty.isEnabled)
        #expect(empty.port == GatewayConfiguration.defaultPort)
        #expect(empty.captureLimit == GatewayConfiguration.defaultCaptureLimit)
        #expect(!empty.capturesBodies)
        let alias = try JSONDecoder().decode(
            GatewayModelAlias.self,
            from: Data("{\"alias\":\"fast\",\"primary\":{\"provider\":\"p\",\"model\":\"m\"}}".utf8)
        )
        #expect(alias.fallbacks.isEmpty)
        #expect(alias.pinsConversations)
        #expect(alias.failsOver)
        #expect(alias.maxRequestCost == nil)
        #expect(alias.primary.reasoningEffort == nil)
        #expect(alias.targets == [alias.primary])
        #expect(alias.primary.label == "p/m")
    }

    @Test("decoding nil, an empty string or garbage gives the default configuration")
    func decodeFallsBack() {
        #expect(GatewayConfiguration.decode(nil) == GatewayConfiguration())
        #expect(GatewayConfiguration.decode("") == GatewayConfiguration())
        #expect(GatewayConfiguration.decode("not json at all") == GatewayConfiguration())
        #expect(GatewayConfiguration.decode("{\"providers\":[{\"id\":1}]}") == GatewayConfiguration())
    }

    private func sampleConfiguration() -> GatewayConfiguration {
        var value = provider(.anthropicMessages, base: "https://a.example/v1")
        value.apiKeyRef = "key-1"
        value.headers = [GatewayHeader(name: "X-A", value: "1")]
        value.models = [GatewayModelDefinition(model: "m", displayName: "M", contextWindow: 200_000, inputPrice: 3, cachedInputPrice: 0.3, outputPrice: 15, supportsReasoning: true)]
        value.discovered = ["m", "n"]
        var other = provider(.gemini)
        other.id = GatewayProviderID("g")
        other.isEnabled = false
        return GatewayConfiguration(
            isEnabled: false,
            port: 5_050,
            providers: [value, other],
            aliases: [
                GatewayModelAlias(
                    alias: "smart",
                    primary: GatewayRouteTarget(provider: GatewayProviderID("p"), model: "m", reasoningEffort: "high"),
                    fallbacks: [GatewayRouteTarget(provider: GatewayProviderID("g"), model: "gem")],
                    pinsConversations: false,
                    failsOver: false,
                    maxRequestCost: 0.5
                ),
            ],
            budget: GatewayBudgetLimits(globalDaily: 10, workspaceDaily: 2.5),
            capturesBodies: true,
            captureLimit: 50
        )
    }

    @Test("encoded then decode reproduces the configuration")
    func roundTrips() throws {
        let value = sampleConfiguration()
        let text = try #require(value.encoded())
        #expect(GatewayConfiguration.decode(text) == value)
        #expect(text.contains("\"protocol\":\"anthropic_messages\""))
        #expect(value.provider(GatewayProviderID("g"))?.isEnabled == false)
        #expect(value.provider(GatewayProviderID("zz")) == nil)
        #expect(value.alias(named: "smart")?.targets.count == 2)
        #expect(value.alias(named: "other") == nil)
    }

    @Test("a sound configuration has no problems")
    func soundConfiguration() {
        #expect(sampleConfiguration().problems.isEmpty)
        #expect(GatewayConfiguration().problems.isEmpty)
    }

    @Test("problems reports each kind of mistake")
    func problems() {
        let good = provider(.openAIChat, base: "https://a.example/v1")
        let target = GatewayRouteTarget(provider: good.id, model: "m")
        func problems(_ aliases: [GatewayModelAlias], providers: [GatewayProvider]? = nil) -> [GatewayConfiguration.Problem] {
            GatewayConfiguration(providers: providers ?? [good], aliases: aliases).problems
        }
        #expect(problems([GatewayModelAlias(alias: "  ", primary: target)]) == [.emptyAlias])
        #expect(problems([GatewayModelAlias(alias: "fast", primary: target), GatewayModelAlias(alias: "fast", primary: target)]) == [.duplicateAlias("fast")])
        #expect(problems([GatewayModelAlias(alias: "a/b", primary: target)]) == [.aliasShadowsProvider("a/b")])
        let unknown = GatewayRouteTarget(provider: GatewayProviderID("nope"), model: "m")
        #expect(problems([GatewayModelAlias(alias: "x", primary: unknown)]) == [.unknownProvider(alias: "x", provider: GatewayProviderID("nope"))])
        #expect(problems([GatewayModelAlias(alias: "x", primary: target, fallbacks: [unknown])]) == [.unknownProvider(alias: "x", provider: GatewayProviderID("nope"))])
        #expect(problems([GatewayModelAlias(alias: "x", primary: GatewayRouteTarget(provider: good.id, model: " "))]) == [.emptyModel(alias: "x")])
        #expect(problems([], providers: [provider(.openAIChat, base: "ftp://a.example")]) == [.badBaseURL(good.id)])
        #expect(problems([], providers: [provider(.openAIChat, base: "localhost:11434")]) == [.badBaseURL(good.id)])
        #expect(problems([], providers: [provider(.openAIChat, base: "")]) == [.badBaseURL(good.id)])
        #expect(problems([], providers: [provider(.openAIChat, base: "HTTP://localhost:11434")]).isEmpty)
        #expect(!GatewayConfiguration.Problem.emptyAlias.sentence.isEmpty)
        #expect(GatewayConfiguration.Problem.badBaseURL(good.id).sentence.contains("p"))
    }

    @Test("save then load against a store returns the configuration, and an empty store loads the default")
    func storeRoundTrip() async throws {
        let store = try makeTestStore("gateway-configuration")
        let before = await GatewayConfiguration.load(from: store)
        #expect(before == GatewayConfiguration())
        let value = sampleConfiguration()
        try await value.save(to: store)
        let after = await GatewayConfiguration.load(from: store)
        #expect(after == value)
        let changed = GatewayConfiguration(port: 6_000)
        try await changed.save(to: store)
        let reloaded = await GatewayConfiguration.load(from: store)
        #expect(reloaded == changed)
    }

    @Test("the protocol labels and default base URLs are filled in")
    func protocolMetadata() {
        for wire in GatewayWireProtocol.allCases {
            #expect(!wire.label.isEmpty)
            #expect(wire.defaultBaseURL.hasPrefix("https://"))
            #expect(wire.id == wire.rawValue)
        }
        for style in GatewayAuthStyle.allCases { #expect(!style.label.isEmpty) }
    }

    @Test("host reads the host of the base URL and falls back to the text")
    func hosts() {
        #expect(provider(.openAIChat, base: "https://api.example.com:8443/v1/").host == "api.example.com")
        #expect(provider(.openAIChat, base: "not a url").host == "not a url")
    }
}
