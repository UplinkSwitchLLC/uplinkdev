import Darwin
import Foundation
import Testing
@testable import Core

@Suite("A gateway port another program already listens on", .serialized)
struct GatewayForeignPortTests {
    private func foreignListener() throws -> (socket: Int32, port: UInt16) {
        let held = socket(AF_INET, SOCK_STREAM, 0)
        try #require(held >= 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(held, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        try #require(bound == 0)
        try #require(listen(held, 4) == 0)
        var read = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &read) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(held, $0, &length) }
        }
        return (held, UInt16(bigEndian: read.sin_port))
    }

    @Test func agentsAreHandedThePortUplinkDevBoundAndNeverTheTakenOne() async throws {
        let foreign = try foreignListener()
        defer { close(foreign.socket) }
        let service = GatewayService(configuration: GatewayConfiguration(port: foreign.port), secrets: .inMemory())
        await service.start()
        defer { service.stop() }

        let bound = try #require(service.status.port)
        let environment = try #require(service.environment(for: WorkspaceID("w")))

        #expect(bound != foreign.port)
        #expect(environment.baseURL == "http://127.0.0.1:\(bound)")
        #expect(environment.claudeCode["ANTHROPIC_BASE_URL"] == "http://127.0.0.1:\(bound)")
        #expect(environment.openAI["OPENAI_BASE_URL"] == "http://127.0.0.1:\(bound)/v1")
        #expect(!environment.claudeCode.values.contains { $0.contains(":\(foreign.port)") })
    }
}
