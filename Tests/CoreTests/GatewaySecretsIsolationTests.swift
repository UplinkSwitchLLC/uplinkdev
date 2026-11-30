import Testing
@testable import Core

@Suite("A probe or preview can keep its gateway secrets off the keychain")
struct GatewaySecretsIsolationTests {
    @Test("only the word memory isolates the secrets")
    func onlyMemoryIsolates() {
        #expect(GatewaySecrets.isIsolated([GatewaySecrets.isolationVariable: "memory"]))
        #expect(!GatewaySecrets.isIsolated([GatewaySecrets.isolationVariable: "keychain"]))
        #expect(!GatewaySecrets.isIsolated([GatewaySecrets.isolationVariable: ""]))
        #expect(!GatewaySecrets.isIsolated([:]))
    }

    @Test("isolated secrets are kept in the process and shared by every caller in it")
    func isolatedSecretsStayInTheProcess() throws {
        let environment = [GatewaySecrets.isolationVariable: "memory"]
        let reference = "probe.isolation.\(UInt64.random(in: 0...UInt64.max))"
        let writer = GatewaySecrets.keychain(environment: environment)
        try writer.write(reference, "kept in memory")
        #expect(GatewaySecrets.keychain(environment: environment).read(reference) == "kept in memory")
        try writer.delete(reference)
        #expect(GatewaySecrets.keychain(environment: environment).read(reference) == nil)
    }
}
