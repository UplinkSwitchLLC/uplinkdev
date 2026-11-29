import Darwin
import Foundation
import Testing
@testable import Core

@Suite("Listening ports on this Mac, for real", .tags(.subprocess))
struct ListeningPortsLiveTests {
    static func listen() throws -> (descriptor: Int32, port: Int) {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        try #require(descriptor >= 0)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        try #require(bound == 0)
        try #require(Darwin.listen(descriptor, 4) == 0)
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) }
        }
        try #require(named == 0)
        return (descriptor, Int(UInt16(bigEndian: address.sin_port)))
    }

    @Test("this test's own loopback listener is found and traced to the workspace it runs in")
    func findsItsOwnListener() async throws {
        let directory = FileManager.default.currentDirectoryPath
        try #require(AttributableWorkspace.isAttributable(directory))
        let (descriptor, port) = try Self.listen()
        defer { close(descriptor) }

        let workspace = Workspace(
            id: WorkspaceID("live"), repoID: RepoID("r"), name: "live", branch: "b", path: directory, baseBranch: "main"
        )
        let rows = try await ProcessCensus.ports(for: [workspace], databasePath: nil).get()
        let own = try #require(rows.first { $0.pid == getpid() && $0.port == port })
        #expect(own.address == "127.0.0.1")
        #expect(own.workspaceID == workspace.id)
        #expect(own.confidence == .workingDirectory)
        #expect(own.browserAddress == "http://localhost:\(port)")

        let memory = try await ProcessCensus.memory(for: [workspace], databasePath: nil, appPID: 1, topLimit: 50).get()
        let traced = try #require(memory.workspaces.first { $0.workspaceID == workspace.id })
        #expect(traced.footprint > 0)
        let process = try #require(traced.processes.first { $0.pid == getpid() })
        #expect(process.ports.contains(port))
        #expect(memory.host.total > memory.host.free)
    }
}
