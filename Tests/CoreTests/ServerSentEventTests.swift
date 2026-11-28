import Foundation
import Testing
@testable import Core

@Suite("Server sent event parser", .tags(.agentProtocol))
struct ServerSentEventTests {
    private static let stream = "event: first\ndata: one\n\ndata: two\ndata: three\n\n: a comment\nevent:named\ndata:tight\nretry: 5\nid: 7\n\n"

    private static let expected = [
        ServerSentEvent(event: "first", data: "one"),
        ServerSentEvent(data: "two\nthree"),
        ServerSentEvent(event: "named", data: "tight"),
    ]

    private func run(_ chunks: [Data]) -> [ServerSentEvent] {
        var parser = ServerSentEventParser()
        var out: [ServerSentEvent] = []
        for chunk in chunks { out += parser.append(chunk) }
        out += parser.finish()
        return out
    }

    private func run(_ text: String) -> [ServerSentEvent] {
        run([Data(text.utf8)])
    }

    private func splits(of text: String) -> [[Data]] {
        let bytes = Array(text.utf8)
        return (0 ... bytes.count).map { [Data(bytes[0 ..< $0]), Data(bytes[$0...])] }
    }

    @Test("a whole stream parses into its events")
    func parsesWhole() {
        #expect(run(Self.stream) == Self.expected)
    }

    @Test("events split across two appends at every boundary come out the same")
    func splitsAtEveryBoundary() {
        for chunks in splits(of: Self.stream) {
            #expect(run(chunks) == Self.expected)
        }
    }

    @Test("one byte at a time gives the same events")
    func byteByByte() {
        #expect(run(Array(Self.stream.utf8).map { Data([$0]) }) == Self.expected)
    }

    @Test("CRLF and bare CR line endings give the same events at every boundary")
    func otherLineEndings() {
        let crlf = Self.stream.replacingOccurrences(of: "\n", with: "\r\n")
        let cr = Self.stream.replacingOccurrences(of: "\n", with: "\r")
        for text in [crlf, cr] {
            #expect(run(text) == Self.expected)
            for chunks in splits(of: text) {
                #expect(run(chunks) == Self.expected)
            }
            #expect(run(Array(text.utf8).map { Data([$0]) }) == Self.expected)
        }
    }

    @Test("a CRLF event is delivered by append alone, without waiting for finish")
    func deliversCRLFPromptly() {
        var parser = ServerSentEventParser()
        let events = parser.append(Data("data: a\r\n\r\n".utf8))
        #expect(events == [ServerSentEvent(data: "a")])
    }

    @Test("a CR at the end of one append followed by LF at the start of the next is one line ending")
    func crThenLFAcrossAppends() {
        var parser = ServerSentEventParser()
        let first = parser.append(Data("data: a\r".utf8))
        let second = parser.append(Data("\ndata: b\r\n\r\n".utf8))
        let rest = parser.finish()
        #expect(first.isEmpty)
        #expect(second == [ServerSentEvent(data: "a\nb")])
        #expect(rest.isEmpty)
    }

    @Test("multi line data is joined with a newline and blank data lines are kept")
    func joinsData() {
        #expect(run("data: a\ndata:\ndata: c\n\n") == [ServerSentEvent(data: "a\n\nc")])
    }

    @Test("comment lines and unknown fields are ignored")
    func ignoresComments() {
        #expect(run(": ping\n\n") == [])
        #expect(run(": ping\ndata: x\nfoo: bar\nid: 3\nretry: 10\n\n") == [ServerSentEvent(data: "x")])
    }

    @Test("a field with no space after the colon and a field with no colon at all")
    func fieldsWithoutSpace() {
        #expect(run("data:x\n\n") == [ServerSentEvent(data: "x")])
        #expect(run("data\n\n") == [ServerSentEvent(data: "")])
        #expect(run("data:  two spaces\n\n") == [ServerSentEvent(data: " two spaces")])
        #expect(run("data: a:b\n\n") == [ServerSentEvent(data: "a:b")])
    }

    @Test("the event name does not leak into the next event")
    func eventNameResets() {
        let events = run("event: a\ndata: 1\n\ndata: 2\n\n")
        #expect(events.map(\.event) == ["a", nil])
    }

    @Test("blank lines with no data produce no event")
    func blankLinesProduceNothing() {
        #expect(run("\n\n\nevent: x\n\n") == [])
    }

    @Test("finish flushes a final event that had no trailing blank line")
    func finishFlushes() {
        var parser = ServerSentEventParser()
        #expect(parser.append(Data("data: tail".utf8)).isEmpty)
        #expect(parser.finish() == [ServerSentEvent(data: "tail")])
        #expect(parser.finish().isEmpty)
        #expect(run("event: e\ndata: a\n") == [ServerSentEvent(event: "e", data: "a")])
        #expect(run("data: a\r") == [ServerSentEvent(data: "a")])
    }

    @Test("a multi byte character split across appends is intact")
    func splitsMultiByteCharacters() {
        let bytes = Array("data: 日本😀\n\n".utf8)
        for index in 0 ... bytes.count {
            #expect(run([Data(bytes[0 ..< index]), Data(bytes[index...])]) == [ServerSentEvent(data: "日本😀")])
        }
    }

    @Test("encoded writes the event name and one data line per line")
    func encodes() {
        #expect(String(decoding: ServerSentEvent(event: "x", data: "l1\nl2").encoded, as: UTF8.self) == "event: x\ndata: l1\ndata: l2\n\n")
        #expect(String(decoding: ServerSentEvent(data: "").encoded, as: UTF8.self) == "data: \n\n")
    }

    @Test("encoded events round trip through the parser, including multi line and empty line data")
    func roundTrips() {
        let events = [
            ServerSentEvent(event: "message_start", data: "{\"a\":1}"),
            ServerSentEvent(data: "line one\nline two\n\nafter blank"),
            ServerSentEvent(data: ""),
            ServerSentEvent(event: "tail", data: "trailing newline\n"),
            ServerSentEvent(data: " leading space"),
        ]
        let wire = events.reduce(Data()) { $0 + $1.encoded }
        #expect(run([wire]) == events)
        for index in 0 ... wire.count {
            #expect(run([Data(wire.prefix(index)), Data(wire.suffix(from: index))]) == events)
        }
    }
}
