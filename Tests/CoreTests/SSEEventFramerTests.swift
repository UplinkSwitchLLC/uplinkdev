import Foundation
import Testing
@testable import Core

@Suite("One SSE framer: complete events with their exact bytes, per the specification")
struct SSEEventFramerTests {
    static func frames(_ chunks: [String]) -> [SSEFrame] {
        var framer = SSEEventFramer()
        var out: [SSEFrame] = []
        for chunk in chunks { out += framer.append(Data(chunk.utf8)) }
        return out + framer.finish()
    }

    @Test("LF, CR and CRLF endings, mixed in one stream, each end a line, and the raw bytes are the event's own")
    func mixedEndings() {
        let one = "event: a\ndata: 1\n\n"
        let two = "event: b\r\ndata: 2\r\n\r\n"
        let three = "event: error\rdata: {\"x\":1}\r\r"
        let out = Self.frames([one + two + three])
        #expect(out.map { String(decoding: $0.raw, as: UTF8.self) } == [one, two, three])
        #expect(out.map(\.event) == [
            ServerSentEvent(event: "a", data: "1"), ServerSentEvent(event: "b", data: "2"),
            ServerSentEvent(event: "error", data: "{\"x\":1}"),
        ])
    }

    @Test("a CR at the end of a chunk waits for the next byte before it ends a line")
    func splitCRLF() {
        let out = Self.frames(["data: x\r", "\n\r", "\n"])
        #expect(out.count == 1)
        #expect(out[0].raw == Data("data: x\r\n\r\n".utf8))
        #expect(out[0].event?.data == "x")
    }

    @Test("a frame of comments only carries no event, and comments inside an event are kept in its bytes")
    func comments() {
        let out = Self.frames([": connected\n\n: note\ndata: y\n\n"])
        #expect(out.count == 2)
        #expect(out[0].event == nil)
        #expect(out[0].hasComment)
        #expect(out[0].raw == Data(": connected\n\n".utf8))
        #expect(out[1].event?.data == "y")
        #expect(out[1].raw == Data(": note\ndata: y\n\n".utf8))
    }

    @Test("several data lines join with a newline, one space after the colon is dropped, and a field split across chunks is whole")
    func multiLineData() {
        let out = Self.frames(["data: first\nda", "ta:second\ndata:  third\n\n"])
        #expect(out.count == 1)
        #expect(out[0].event?.data == "first\nsecond\n third")
    }

    @Test("an event with no blank line before the stream ends is still framed, and an event field alone dispatches nothing")
    func endOfStream() {
        let out = Self.frames(["event: ping\n\n", "data: last"])
        #expect(out.count == 2)
        #expect(out[0].event == nil)
        #expect(!out[0].hasComment)
        #expect(out[1].event?.data == "last")
        #expect(out[1].raw == Data("data: last".utf8))
    }
}
