import Testing
import Foundation
@testable import Core

@Suite(.scratchDirectory)
struct PiGatewayExtensionTests {
    private let gateway = GatewayLaunch(
        environment: GatewayEnvironment(baseURL: "http://127.0.0.1:47123", token: "secret-gateway-token"),
        model: "fast",
        offered: ["smart", "cheap"]
    )

    @Test("the extension registers an OpenAI compatible provider on the gateway, with the key read from the environment")
    func text() {
        let text = PiGatewayExtension.text(for: gateway)
        #expect(text.contains("export default function (pi)"))
        #expect(text.contains(#"pi.registerProvider("uplinkdev", "#))
        #expect(text.contains(#""baseUrl":"http://127.0.0.1:47123/v1""#))
        #expect(text.contains(#""apiKey":"$UPLINKDEV_GATEWAY_TOKEN""#))
        #expect(text.contains(#""api":"openai-completions""#))
        #expect(!text.contains("secret-gateway-token"))
    }

    @Test("every offered model is declared, the chosen one first when the gateway did not offer it")
    func models() {
        #expect(PiGatewayExtension.modelNames(for: gateway) == ["fast", "smart", "cheap"])
        let text = PiGatewayExtension.text(for: gateway)
        for name in ["fast", "smart", "cheap"] { #expect(text.contains(#""id":"\#(name)""#)) }
        #expect(PiGatewayExtension.model(for: gateway) == "uplinkdev/fast")
    }

    @Test("a model name with a quote in it cannot break out of the string")
    func escaping() {
        let text = PiGatewayExtension.text(baseURL: "http://x/v1", models: [#"evil", "x": "y"#])
        #expect(text.contains(#""id":"evil\", \"x\": \"y""#))
    }

    @Test("the token travels in the environment under its own name")
    func environment() {
        #expect(PiGatewayExtension.environment(for: gateway) == ["UPLINKDEV_GATEWAY_TOKEN": "secret-gateway-token"])
    }

    @Test("the file goes into the agent scratch folder and holds no token")
    func written() throws {
        let base = TestScratch.unique("pi-gateway")
        let path = try PiGatewayExtension.write(for: gateway, sessionID: SessionID("s-1"), in: base)
        #expect(path.hasPrefix(AgentScratchDirectory.path(in: base)))
        #expect(path.hasSuffix(".ts"))
        let written = try String(contentsOfFile: path, encoding: .utf8)
        #expect(written == PiGatewayExtension.text(for: gateway))
        #expect(!written.contains("secret-gateway-token"))
        let session = try #require(PiSessionExtension.build(gateway: gateway, bridge: nil, servers: []))
        let own = try session.write(sessionID: SessionID("s-2"), in: base)
        #expect(try FileManager.default.attributesOfItem(atPath: own)[.posixPermissions] as? Int == 0o600)
        #expect(try session.write(sessionID: SessionID("s-2"), in: base) == own)
    }
}
