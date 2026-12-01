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

    @Test("a CR at the end of a chunk ends its line at once, and the LF after it travels as bytes of the next frame")
    func splitCRLF() {
        let out = Self.frames(["data: x\r", "\n\r", "\n"])
        #expect(out.count == 2)
        #expect(out[0].raw == Data("data: x\r\n\r".utf8))
        #expect(out[0].event?.data == "x")
        #expect(out[1].raw == Data("\n".utf8))
        #expect(out[1].event == nil)
    }

    @Test("a comment line with no field pending is its own frame at once; one inside a pending event stays with it")
    func comments() {
        let out = Self.frames([": connected\n\ndata: y\n: note\ndata: z\n\n"])
        #expect(out.map { String(decoding: $0.raw, as: UTF8.self) } == [": connected\n", "\n", "data: y\n: note\ndata: z\n\n"])
        #expect(out[0].hasComment)
        #expect(out[0].event == nil)
        #expect(out[2].event?.data == "y\nz")
        #expect(out[2].hasComment)
        var framer = SSEEventFramer()
        #expect(framer.append(Data(": ping\n".utf8)).map(\.raw) == [Data(": ping\n".utf8)])
    }

    @Test("an event ended by CR at the very end of a read is delivered without waiting for another byte")
    func trailingCR() {
        var framer = SSEEventFramer()
        let out = framer.append(Data("event: a\rdata: 1\r\r".utf8))
        #expect(out.count == 1)
        #expect(out.first?.event == ServerSentEvent(event: "a", data: "1"))
    }

    @Test("for every way of cutting a mixed stream into chunks, the frames' bytes put together are the stream, and the events are the same")
    func everyChunking() {
        let input = ": hi\nevent: a\r\ndata: 1\r\n\r\n: k\rdata: 2\r\rdata: 3\n: in\ndata: 4\n\n\r\n"
        let bytes = Array(input.utf8)
        let whole = Self.frames([input])
        for first in 0 ... bytes.count {
            for second in first ... bytes.count where second == first || (second - first) % 3 == 0 {
                var framer = SSEEventFramer()
                var out = framer.append(Data(bytes[..<first]))
                out += framer.append(Data(bytes[first ..< second]))
                out += framer.append(Data(bytes[second...]))
                out += framer.finish()
                #expect(out.reduce(Data()) { $0 + $1.raw } == Data(bytes), "cut at \(first), \(second)")
                #expect(out.compactMap(\.event) == whole.compactMap(\.event), "cut at \(first), \(second)")
            }
        }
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
