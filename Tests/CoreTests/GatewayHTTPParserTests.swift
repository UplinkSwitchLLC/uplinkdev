import Foundation
import Testing
@testable import Core

@Suite("Gateway HTTP parser", .tags(.agentProtocol))
struct GatewayHTTPParserTests {
    private static let post = "POST /v1/chat/completions?x=1 HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/json\r\n"
        + "Content-Length: 11\r\n\r\nhello world"

    private static let chunked = "POST /v1/messages HTTP/1.1\r\nHost: localhost\r\nTransfer-Encoding: chunked\r\n\r\n"
        + "5;ext=1\r\nhello\r\n6;a=b;c\r\n world\r\n0\r\nX-Trailer: yes\r\nX-Other: 2\r\n\r\n"

    private func request(_ text: String, maximumBodyBytes: Int = 1024) throws -> GatewayHTTPRequest {
        var parser = GatewayHTTPParser(maximumBodyBytes: maximumBodyBytes)
        parser.append(Data(text.utf8))
        return try #require(try parser.next())
    }

    private func requestBySplitting(_ bytes: [UInt8], at index: Int) throws -> GatewayHTTPRequest? {
        var parser = GatewayHTTPParser()
        parser.append(Data(bytes[0 ..< index]))
        let early = try parser.next()
        if index < bytes.count { #expect(early == nil) }
        parser.append(Data(bytes[index...]))
        return try early ?? parser.next()
    }

    private func failure(_ text: String, maximumBodyBytes: Int = 1024) -> GatewayHTTPParseError? {
        var parser = GatewayHTTPParser(maximumBodyBytes: maximumBodyBytes)
        parser.append(Data(text.utf8))
        do {
            _ = try parser.next()
            return nil
        } catch let error as GatewayHTTPParseError {
            return error
        } catch {
            return nil
        }
    }

    @Test("a request with a Content-Length body parses from one piece")
    func parsesOnePiece() throws {
        let parsed = try request(Self.post)
        #expect(parsed.method == "POST")
        #expect(parsed.target == "/v1/chat/completions?x=1")
        #expect(String(decoding: parsed.body, as: UTF8.self) == "hello world")
        #expect(parsed.headers["content-type"] == "application/json")
    }

    @Test("the same request arrives byte by byte and split at every boundary")
    func parsesSplit() throws {
        let whole = try request(Self.post)
        let bytes = Array(Self.post.utf8)
        for index in 0 ... bytes.count {
            #expect(try requestBySplitting(bytes, at: index) == whole)
        }
        var parser = GatewayHTTPParser()
        var found: [GatewayHTTPRequest] = []
        for byte in bytes {
            parser.append(Data([byte]))
            if let parsed = try parser.next() { found.append(parsed) }
        }
        #expect(found == [whole])
        #expect(parser.isIdle)
    }

    @Test("a request with no body and no Content-Length has an empty body")
    func parsesNoBody() throws {
        let parsed = try request("GET /v1/models HTTP/1.1\r\nHost: localhost\r\n\r\n")
        #expect(parsed.method == "GET")
        #expect(parsed.body.isEmpty)
        #expect(try request("get / HTTP/1.1\r\n\r\n").method == "GET")
    }

    @Test("a chunked body with extensions and trailers is decoded, at every split point")
    func parsesChunked() throws {
        let parsed = try request(Self.chunked)
        #expect(String(decoding: parsed.body, as: UTF8.self) == "hello world")
        #expect(parsed.headers["x-trailer"] == nil)
        let bytes = Array(Self.chunked.utf8)
        for index in 0 ... bytes.count {
            #expect(try requestBySplitting(bytes, at: index) == parsed)
        }
        var parser = GatewayHTTPParser()
        var found: [GatewayHTTPRequest] = []
        for byte in bytes {
            parser.append(Data([byte]))
            if let next = try parser.next() { found.append(next) }
        }
        #expect(found == [parsed])
        #expect(parser.isIdle)
    }

    @Test("a chunked request leaves a following pipelined request intact")
    func chunkedThenAnother() throws {
        var parser = GatewayHTTPParser()
        parser.append(Data((Self.chunked + "GET /next HTTP/1.1\r\n\r\n").utf8))
        let first = try #require(try parser.next())
        let second = try #require(try parser.next())
        #expect(String(decoding: first.body, as: UTF8.self) == "hello world")
        #expect(second.target == "/next")
        #expect(parser.isIdle)
    }

    @Test("two pipelined requests in one buffer come out in order and the parser is then idle")
    func parsesPipelined() throws {
        var parser = GatewayHTTPParser()
        parser.append(Data((Self.post + "GET /second HTTP/1.1\r\nHost: x\r\n\r\n").utf8))
        #expect(!parser.isIdle)
        let first = try #require(try parser.next())
        let second = try #require(try parser.next())
        let third = try parser.next()
        #expect(first.method == "POST")
        #expect(second.target == "/second")
        #expect(third == nil)
        #expect(parser.isIdle)
    }

    @Test("a partial request is not idle")
    func partialIsNotIdle() throws {
        var parser = GatewayHTTPParser()
        #expect(parser.isIdle)
        parser.append(Data("GET / HT".utf8))
        #expect(!parser.isIdle)
        #expect(try parser.next() == nil)
        parser.append(Data("TP/1.1\r\nContent-Length: 3\r\n\r\nab".utf8))
        #expect(try parser.next() == nil)
        #expect(!parser.isIdle)
        parser.append(Data("c".utf8))
        let parsed = try #require(try parser.next())
        #expect(String(decoding: parsed.body, as: UTF8.self) == "abc")
        #expect(parser.isIdle)
    }

    @Test("Expect 100-continue is reported exactly once per request")
    func reportsContinueOnce() throws {
        var parser = GatewayHTTPParser()
        let head = "POST /x HTTP/1.1\r\nExpect: 100-continue\r\nContent-Length: 5\r\n\r\n"
        parser.append(Data(head.utf8))
        let first = try parser.needsContinue()
        let second = try parser.needsContinue()
        #expect(first)
        #expect(!second)
        #expect(try parser.next() == nil)
        parser.append(Data("hello".utf8))
        let parsed = try #require(try parser.next())
        #expect(String(decoding: parsed.body, as: UTF8.self) == "hello")
        parser.append(Data((head + "world").utf8))
        let again = try parser.needsContinue()
        #expect(again)
        let nextParsed = try #require(try parser.next())
        #expect(String(decoding: nextParsed.body, as: UTF8.self) == "world")
    }

    @Test("a request without Expect never needs a continue, and an incomplete head does not either")
    func noContinueWithoutExpect() throws {
        var parser = GatewayHTTPParser()
        let empty = try parser.needsContinue()
        #expect(!empty)
        parser.append(Data("POST /x HTTP/1.1\r\nContent-Length: 1\r\n\r\n".utf8))
        let plain = try parser.needsContinue()
        #expect(!plain)
    }

    @Test("header lookup is case insensitive and keeps the order and repeats")
    func headerLookup() throws {
        let parsed = try request("GET / HTTP/1.1\r\nX-First: 1\r\nauthorization:   Bearer abc  \r\nX-First: 2\r\nAccept: */*\r\n\r\n")
        #expect(parsed.headers["X-FIRST"] == "1")
        #expect(parsed.headers["Authorization"] == "Bearer abc")
        #expect(parsed.headers.fields.map(\.name) == ["X-First", "authorization", "X-First", "Accept"])
        #expect(parsed.headers["missing"] == nil)
    }

    @Test("a header setter replaces every case variant and removes on nil")
    func headerSetter() {
        var headers = GatewayHTTPHeaders(["A": "1", "b": "2"])
        headers["a"] = "3"
        #expect(headers.fields.map(\.name) == ["b", "a"])
        headers["B"] = nil
        #expect(headers["b"] == nil)
        #expect(headers["a"] == "3")
    }

    @Test("a token is found in a comma separated header value without regard to case")
    func headerTokens() {
        let headers = GatewayHTTPHeaders(["Connection": "Keep-Alive, Upgrade", "Transfer-Encoding": "gzip, Chunked"])
        #expect(headers.contains("connection", token: "upgrade"))
        #expect(headers.contains("transfer-encoding", token: "chunked"))
        #expect(!headers.contains("connection", token: "close"))
        #expect(!headers.contains("absent", token: "x"))
    }

    @Test("malformed request lines, headers and lengths throw malformed")
    func rejectsMalformed() {
        #expect(failure("BAD\r\n\r\n") == .malformed)
        #expect(failure("GET /\r\n\r\n") == .malformed)
        #expect(failure("GET / HTTP/1.1 extra\r\n\r\n") == .malformed)
        #expect(failure("GET / FTP/1.1\r\n\r\n") == .malformed)
        #expect(failure("GET / HTTP/1.1\r\nNoColonHere\r\n\r\n") == .malformed)
        #expect(failure("GET / HTTP/1.1\r\n: empty\r\n\r\n") == .malformed)
        #expect(failure("GET / HTTP/1.1\r\nBad Name: v\r\n\r\n") == .malformed)
        #expect(failure("POST / HTTP/1.1\r\nContent-Length: -1\r\n\r\n") == .malformed)
        #expect(failure("POST / HTTP/1.1\r\nContent-Length: abc\r\n\r\n") == .malformed)
        #expect(failure("POST / HTTP/1.1\r\nContent-Length: 1.5\r\n\r\n") == .malformed)
        #expect(failure("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\nzz\r\n") == .malformed)
        #expect(failure("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabcXY") == .malformed)
        #expect(failure("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n-1\r\n") == .malformed)
    }

    @Test("a head beyond the maximum throws headTooLarge, complete or still arriving")
    func rejectsLargeHead() throws {
        let filler = String(repeating: "a", count: GatewayHTTPParser.maximumHeadBytes + 10)
        #expect(failure("GET / HTTP/1.1\r\nX: \(filler)\r\n\r\n") == .headTooLarge)
        #expect(failure("GET / HTTP/1.1\r\nX: \(filler)") == .headTooLarge)
        #expect(GatewayHTTPParseError.headTooLarge.status == 431)
        var parser = GatewayHTTPParser()
        parser.append(Data("GET / HTTP/1.1\r\nX: ok\r\n\r\n".utf8))
        #expect(try parser.next() != nil)
    }

    @Test("a body beyond the configured maximum throws bodyTooLarge for Content-Length and for chunked")
    func rejectsLargeBody() {
        #expect(failure("POST / HTTP/1.1\r\nContent-Length: 11\r\n\r\nhello world", maximumBodyBytes: 10) == .bodyTooLarge)
        #expect(failure("POST / HTTP/1.1\r\nContent-Length: 999999999999\r\n\r\n", maximumBodyBytes: 10) == .bodyTooLarge)
        #expect(failure("POST / HTTP/1.1\r\nContent-Length: 10\r\n\r\n", maximumBodyBytes: 10) == nil)
        let chunked = "POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n6\r\nabcdef\r\n6\r\nghijkl\r\n0\r\n\r\n"
        #expect(failure(chunked, maximumBodyBytes: 10) == .bodyTooLarge)
        #expect(failure(chunked, maximumBodyBytes: 12) == nil)
        #expect(failure("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\nFFFFFFF\r\n", maximumBodyBytes: 10) == .bodyTooLarge)
        #expect(GatewayHTTPParseError.bodyTooLarge.status == 413)
        #expect(GatewayHTTPParseError.malformed.status == 400)
    }

    @Test("path drops the query and one trailing slash and leaves the root alone")
    func requestPath() {
        func path(_ target: String) -> String { GatewayHTTPRequest(method: "GET", target: target).path }
        #expect(path("/v1/models?x=1") == "/v1/models")
        #expect(path("/v1/models/") == "/v1/models")
        #expect(path("/v1/models/?x=1") == "/v1/models")
        #expect(path("/") == "/")
        #expect(path("/?x=1") == "/")
        #expect(path("/a//") == "/a/")
        #expect(path("/plain") == "/plain")
    }

    @Test("query decodes percent encoding and tolerates bare keys and empty values")
    func requestQuery() {
        func query(_ target: String) -> [String: String] { GatewayHTTPRequest(method: "GET", target: target).query }
        #expect(query("/x?a=b%20c&d=%E2%9C%93&e&f=&g=1=2") == ["a": "b c", "d": "✓", "e": "", "f": "", "g": "1=2"])
        #expect(query("/x?%6Bey=v") == ["key": "v"])
        #expect(query("/x") == [:])
        #expect(query("/x?") == [:])
    }

    @Test("bearerToken reads Authorization with any scheme case, then x-api-key, then x-goog-api-key")
    func bearerToken() {
        func token(_ pairs: KeyValuePairs<String, String>) -> String? {
            GatewayHTTPRequest(method: "POST", target: "/", headers: GatewayHTTPHeaders(pairs)).bearerToken
        }
        #expect(token(["Authorization": "Bearer abc"]) == "abc")
        #expect(token(["authorization": "BEARER abc"]) == "abc")
        #expect(token(["Authorization": "bearer   abc  "]) == "abc")
        #expect(token(["x-api-key": "k1"]) == "k1")
        #expect(token(["X-Goog-Api-Key": "g1"]) == "g1")
        #expect(token(["Authorization": "Bearer a", "x-api-key": "b"]) == "a")
        #expect(token(["x-api-key": "b", "x-goog-api-key": "c"]) == "b")
        #expect(token(["Authorization": "Basic abc"]) == nil)
        #expect(token(["Authorization": "Bearer"]) == nil)
        #expect(token(["Authorization": "Basic abc", "x-api-key": "k"]) == "k")
        #expect(token(["x-api-key": ""]) == nil)
        #expect(token([:]) == nil)
    }

    @Test("wantsClose is true only when Connection lists close")
    func wantsClose() {
        func closes(_ value: String?) -> Bool {
            let headers = value.map { GatewayHTTPHeaders(["Connection": $0]) } ?? GatewayHTTPHeaders()
            return GatewayHTTPRequest(method: "GET", target: "/", headers: headers).wantsClose
        }
        #expect(closes("close"))
        #expect(closes("Close"))
        #expect(closes("keep-alive, close"))
        #expect(!closes("keep-alive"))
        #expect(!closes(nil))
    }

    @Test("an encoded response has a correct status line, Content-Length, Connection and body")
    func encodesResponse() {
        let response = GatewayHTTPResponse(status: 404, headers: GatewayHTTPHeaders(["X-Test": "yes"]), body: Data("hi".utf8))
        let text = String(decoding: response.encoded(keepAlive: false), as: UTF8.self)
        #expect(text.hasPrefix("HTTP/1.1 404 Not Found\r\n"))
        #expect(text.contains("\r\nX-Test: yes\r\n"))
        #expect(text.contains("\r\ncontent-length: 2\r\n"))
        #expect(text.contains("\r\nconnection: close\r\n"))
        #expect(text.hasSuffix("\r\n\r\nhi"))
        let alive = String(decoding: response.encoded(keepAlive: true), as: UTF8.self)
        #expect(alive.contains("\r\nconnection: keep-alive\r\n"))
        #expect(!alive.contains("close"))
    }

    @Test("an encoded response replaces a stale Content-Length and drops Transfer-Encoding")
    func encodesOverridesLength() {
        let headers = GatewayHTTPHeaders(["content-length": "999", "Transfer-Encoding": "chunked", "Connection": "upgrade"])
        let text = String(decoding: GatewayHTTPResponse(status: 200, headers: headers, body: Data("abc".utf8)).encoded(keepAlive: true), as: UTF8.self)
        #expect(text.lowercased().contains("content-length: 3\r\n"))
        #expect(!text.contains("999"))
        #expect(!text.lowercased().contains("transfer-encoding"))
        #expect(!text.contains("upgrade"))
        #expect(text.lowercased().components(separatedBy: "content-length").count == 2)
    }

    @Test("CR and LF are stripped from header names and values so a value cannot inject a header")
    func stripsHeaderInjection() {
        let headers = GatewayHTTPHeaders(["X-Test": "a\r\nInjected: yes", "X-Bad\r\nName": "v", "X-Lf": "a\nb\rc"])
        let data = GatewayHTTPResponse(status: 200, headers: headers).encoded(keepAlive: true)
        let lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\r\n")
        #expect(!lines.contains { $0.hasPrefix("Injected") })
        #expect(lines.contains("X-Test: aInjected: yes"))
        #expect(lines.contains("X-BadName: v"))
        #expect(lines.contains("X-Lf: abc"))
    }

    @Test("streamHead announces chunked encoding with no Content-Length")
    func streamHead() {
        let headers = GatewayHTTPHeaders(["Content-Type": "text/event-stream", "Content-Length": "5"])
        let text = String(decoding: GatewayHTTPResponse.streamHead(status: 200, headers: headers, keepAlive: true), as: UTF8.self)
        #expect(text.hasPrefix("HTTP/1.1 200 OK\r\n"))
        #expect(text.contains("Content-Type: text/event-stream\r\n"))
        #expect(text.contains("transfer-encoding: chunked\r\n"))
        #expect(text.contains("connection: keep-alive\r\n"))
        #expect(!text.lowercased().contains("content-length"))
        #expect(text.hasSuffix("\r\n\r\n"))
        let closing = String(decoding: GatewayHTTPResponse.streamHead(status: 200, headers: headers, keepAlive: false), as: UTF8.self)
        #expect(closing.contains("connection: close\r\n"))
    }

    @Test("a chunk is the hex size, the data and CRLF, and an empty chunk is no bytes at all")
    func chunks() {
        #expect(GatewayHTTPResponse.chunk(Data("hello".utf8)) == Data("5\r\nhello\r\n".utf8))
        #expect(GatewayHTTPResponse.chunk(Data(repeating: 0x61, count: 26)).prefix(4) == Data("1a\r\n".utf8))
        #expect(GatewayHTTPResponse.chunk(Data()).isEmpty)
        #expect(GatewayHTTPResponse.lastChunk == Data("0\r\n\r\n".utf8))
    }

    @Test("a stream built from the response helpers decodes back through the parser as chunked")
    func chunkStreamDecodes() throws {
        var wire = Data("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n".utf8)
        wire += GatewayHTTPResponse.chunk(Data("ab".utf8))
        wire += GatewayHTTPResponse.chunk(Data())
        wire += GatewayHTTPResponse.chunk(Data("cde".utf8))
        wire += GatewayHTTPResponse.lastChunk
        var parser = GatewayHTTPParser()
        parser.append(wire)
        let parsed = try #require(try parser.next())
        #expect(String(decoding: parsed.body, as: UTF8.self) == "abcde")
    }

    @Test("json sets the content type, replacing any other case of it, and writes the body")
    func jsonResponse() throws {
        let value = GatewayJSON.fields(["b": .integer(1), "a": .string("x")])
        let plain = GatewayHTTPResponse.json(200, value)
        #expect(plain.status == 200)
        #expect(plain.headers["content-type"] == "application/json")
        #expect(plain.body == value.data)
        let replaced = GatewayHTTPResponse.json(429, value, headers: GatewayHTTPHeaders(["Content-Type": "text/plain", "Retry-After": "3"]))
        #expect(replaced.headers.fields.filter { $0.name.lowercased() == "content-type" }.count == 1)
        #expect(replaced.headers["content-type"] == "application/json")
        #expect(replaced.headers["retry-after"] == "3")
    }

    @Test("reason phrases cover the statuses the gateway sends")
    func reasons() {
        #expect(GatewayHTTPResponse.reason(for: 200) == "OK")
        #expect(GatewayHTTPResponse.reason(for: 401) == "Unauthorized")
        #expect(GatewayHTTPResponse.reason(for: 413) == "Content Too Large")
        #expect(GatewayHTTPResponse.reason(for: 529) == "Overloaded")
        #expect(GatewayHTTPResponse.reason(for: 418) == "Error")
    }

    @Test("a request that gives two framings is refused, because two readers would disagree about where it ends", arguments: [
        "POST / HTTP/1.1\r\nContent-Length: 4\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n",
        "POST / HTTP/1.1\r\nContent-Length: 4\r\nContent-Length: 9\r\n\r\nabcd",
        "POST / HTTP/1.1\r\nTransfer-Encoding: gzip\r\n\r\nabcd",
    ])
    func ambiguousFramingIsRefused(raw: String) {
        var parser = GatewayHTTPParser()
        parser.append(Data(raw.utf8))
        #expect(throws: GatewayHTTPParseError.malformed) { _ = try parser.next() }
    }

    @Test("trailers after the last chunk are bounded like a head, so a client cannot feed them for ever")
    func trailersAreBounded() throws {
        var parser = GatewayHTTPParser()
        parser.append(Data("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n".utf8))
        #expect(try parser.next() == nil)
        let line = Data(("X-Pad: " + String(repeating: "a", count: 1_000) + "\r\n").utf8)
        var refused = false
        for _ in 0 ..< 200 {
            parser.append(line)
            do {
                _ = try parser.next()
            } catch {
                #expect(error as? GatewayHTTPParseError == .headTooLarge)
                refused = true
                break
            }
        }
        #expect(refused)
    }

    @Test("a chunk size line that never ends is refused instead of buffered")
    func endlessChunkSizeLine() {
        var parser = GatewayHTTPParser()
        parser.append(Data("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n".utf8))
        parser.append(Data(repeating: 0x31, count: GatewayHTTPParser.maximumChunkLineBytes + 1))
        #expect(throws: GatewayHTTPParseError.malformed) { _ = try parser.next() }
    }
}
