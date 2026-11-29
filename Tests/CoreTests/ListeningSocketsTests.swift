import Foundation
import Testing
@testable import Core

@Suite("Reading listening sockets out of lsof")
struct ListeningSocketsTests {
    static let fixture = """
        p665
        crapportd
        f10
        n*:49152
        f11
        n*:49152
        p1294
        cnode
        f12
        n127.0.0.1:3000
        f19
        n[::1]:3000
        f20
        n127.0.0.1:5173
        p2001
        cpostgres
        f7
        n[::]:5432
        f8
        n0.0.0.0:5432
        p77
        cvite dev server
        f3
        n192.168.1.20:8080
        garbage without a field
        x?!
        n127.0.0.1:not-a-port
        n127.0.0.1:70000
        n127.0.0.1:4000->127.0.0.1:5000
        pnope
        n127.0.0.1:9999

        """

    @Test("each process's ports come out once per address, in the order lsof gave them")
    func parses() {
        let sockets = ListeningSockets.parse(Self.fixture)
        #expect(sockets == [
            ListeningSocket(pid: 665, command: "rapportd", address: "*", port: 49_152),
            ListeningSocket(pid: 1_294, command: "node", address: "127.0.0.1", port: 3_000),
            ListeningSocket(pid: 1_294, command: "node", address: "::1", port: 3_000),
            ListeningSocket(pid: 1_294, command: "node", address: "127.0.0.1", port: 5_173),
            ListeningSocket(pid: 2_001, command: "postgres", address: "::", port: 5_432),
            ListeningSocket(pid: 2_001, command: "postgres", address: "0.0.0.0", port: 5_432),
            ListeningSocket(pid: 77, command: "vite dev server", address: "192.168.1.20", port: 8_080),
        ])
    }

    @Test("a name line before any process, a bad port, a connection and a bad pid are left out")
    func refusesGarbage() {
        #expect(ListeningSockets.parse("n127.0.0.1:3000\n").isEmpty)
        #expect(ListeningSockets.parse("").isEmpty)
        #expect(ListeningSockets.endpoint("127.0.0.1:0") == nil)
        #expect(ListeningSockets.endpoint("localhost") == nil)
        #expect(ListeningSockets.endpoint(":3000") == nil)
        #expect(ListeningSockets.endpoint("[fe80::1%lo0]:22").map { $0.1 } == 22)
    }

    @Test("only an address reachable on localhost gets a browser address")
    func browserAddress() {
        #expect(ListeningSocket(pid: 1, command: "", address: "*", port: 3_000).browserAddress == "http://localhost:3000")
        #expect(ListeningSocket(pid: 1, command: "", address: "::1", port: 80).browserAddress == "http://localhost:80")
        #expect(ListeningSocket(pid: 1, command: "", address: "127.0.0.2", port: 81).browserAddress == "http://127.0.0.2:81")
        #expect(ListeningSocket(pid: 1, command: "", address: "192.168.1.20", port: 8_080).browserAddress == nil)
    }

    @Test("a failed scan is a sentence, never an empty list")
    func troubleSays() {
        #expect(DiagnosticsTrouble.listenersTimedOut.sentence.contains("did not answer"))
        #expect(DiagnosticsTrouble.listenersUnreadable("permission denied").sentence.contains("permission denied"))
        #expect(!DiagnosticsTrouble.processesUnreadable.sentence.isEmpty)
    }
}
