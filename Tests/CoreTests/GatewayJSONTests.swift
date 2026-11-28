import Foundation
import Testing
@testable import Core

@Suite("Gateway JSON", .tags(.agentProtocol))
struct GatewayJSONTests {
    private func parse(_ text: String) throws -> GatewayJSON {
        try #require(GatewayJSON.parse(text))
    }

    private func nested(_ depth: Int) -> String {
        String(repeating: "[", count: depth) + String(repeating: "]", count: depth)
    }

    @Test("every value kind parses to its case")
    func parsesEveryKind() throws {
        #expect(try parse("null") == .null)
        #expect(try parse("true") == .bool(true))
        #expect(try parse("false") == .bool(false))
        #expect(try parse("42") == .number("42"))
        #expect(try parse("\"hi\"") == .string("hi"))
        #expect(try parse("[1,\"a\",null]") == .array([.number("1"), .string("a"), .null]))
        #expect(try parse("{\"a\":1}") == .object([GatewayJSONField("a", .number("1"))]))
        #expect(try parse("[]") == .array([]))
        #expect(try parse("{}") == .object([]))
    }

    @Test("parsing from Data gives the same value as parsing from text")
    func parsesData() throws {
        let text = "{\"a\":[1,2,{\"b\":null}]}"
        #expect(GatewayJSON.parse(Data(text.utf8)) == (try parse(text)))
    }

    @Test("object key order survives parse and text, with keys deliberately out of alphabetical order")
    func keepsKeyOrder() throws {
        let schema = "{\"type\":\"object\",\"properties\":{\"zeta\":{\"type\":\"string\"},\"alpha\":{\"type\":\"integer\"},"
            + "\"mid\":{\"type\":\"boolean\"}},\"required\":[\"zeta\",\"alpha\"],\"additionalProperties\":false}"
        let value = try parse(schema)
        #expect(value.text == schema)
        #expect(value["properties"]?.members?.map(\.key) == ["zeta", "alpha", "mid"])
    }

    @Test("duplicate looking nested objects and repeated keys keep their order and their first match")
    func keepsRepeatedKeys() throws {
        let text = "{\"a\":{\"x\":1,\"x\":2},\"b\":{\"x\":1,\"x\":2},\"a\":{\"x\":3}}"
        let value = try parse(text)
        #expect(value.text == text)
        #expect(value.members?.count == 3)
        #expect(value["a"]?["x"]?.int == 1)
    }

    @Test("number literals survive untouched")
    func keepsNumberLiterals() throws {
        let text = "[1.0,1e100,-0,12345678901234567890,0.1,-1.5E+3]"
        let value = try parse(text)
        #expect(value.text == text)
        #expect(value[0] == .number("1.0"))
        #expect(value[3] == .number("12345678901234567890"))
    }

    @Test("int and double read numbers, and a value too large for Int is nil rather than a trap")
    func readsNumbers() {
        #expect(GatewayJSON.number("42").int == 42)
        #expect(GatewayJSON.number("-0").int == 0)
        #expect(GatewayJSON.number("1.0").int == 1)
        #expect(GatewayJSON.number("12345678901234567890").int == nil)
        #expect(GatewayJSON.number("1e100").int == nil)
        #expect(GatewayJSON.number("-1e100").int == nil)
        #expect(GatewayJSON.number("9223372036854775807").int == Int.max)
        #expect(GatewayJSON.number("0.1").double == 0.1)
        #expect(GatewayJSON.number("1e100").double == 1e100)
        #expect(GatewayJSON.string("1").int == nil)
        #expect(GatewayJSON.string("1").double == nil)
    }

    @Test("accessors return nil for the wrong kind")
    func accessorsMismatch() throws {
        let value = try parse("{\"a\":[1,2],\"s\":\"x\",\"b\":true}")
        #expect(value["a"]?[1]?.int == 2)
        #expect(value["a"]?[2] == nil)
        #expect(value["a"]?[-1] == nil)
        #expect(value["s"]?.bool == nil)
        #expect(value["b"]?.bool == true)
        #expect(value["s"]?.string == "x")
        #expect(value["a"]?.string == nil)
        #expect(value["s"]?["x"] == nil)
        #expect(value["s"]?.items == nil)
        #expect(value["s"]?.members == nil)
        #expect(value["missing"] == nil)
        #expect(GatewayJSON.null.isNull)
        #expect(!GatewayJSON.bool(false).isNull)
    }

    @Test("string escapes decode")
    func decodesEscapes() throws {
        #expect(try parse("\"a\\\"b\\\\c\\/d\\ne\\tf\\rg\\bh\\fi\"") == .string("a\"b\\c/d\ne\tf\rg\u{08}h\u{0C}i"))
        #expect(try parse("\"\\u00e9\\u0041\"") == .string("éA"))
        #expect(try parse("\"\\u0001\"") == .string("\u{01}"))
    }

    @Test("a surrogate pair decodes to one emoji")
    func decodesSurrogatePair() throws {
        let value = try parse("\"\\ud83d\\ude00\"")
        #expect(value == .string("😀"))
        #expect(value.string?.unicodeScalars.count == 1)
    }

    @Test("a lone surrogate does not crash and becomes the replacement character")
    func toleratesLoneSurrogates() throws {
        #expect(try parse("\"\\ud83d\"") == .string("\u{FFFD}"))
        #expect(try parse("\"\\ud83dx\"") == .string("\u{FFFD}x"))
        #expect(try parse("\"\\ude00\"") == .string("\u{FFFD}"))
        #expect(try parse("\"\\ud83d\\u0041\"") == .string("\u{FFFD}A"))
        #expect(try parse("\"\\ud83d\\ud83d\\ude00\"") == .string("\u{FFFD}😀"))
    }

    @Test("a malformed unicode escape is rejected")
    func rejectsBadUnicodeEscapes() {
        #expect(GatewayJSON.parse("\"\\u12\"") == nil)
        #expect(GatewayJSON.parse("\"\\uzzzz\"") == nil)
        #expect(GatewayJSON.parse("\"\\u+123\"") == nil)
        #expect(GatewayJSON.parse("\"\\u-123\"") == nil)
        #expect(GatewayJSON.parse("\"\\q\"") == nil)
    }

    @Test("strings are written with the needed escapes and non ASCII passes through unescaped")
    func writesStrings() {
        #expect(GatewayJSON.string("a\"b\\c\nd\te\rf").text == "\"a\\\"b\\\\c\\nd\\te\\rf\"")
        #expect(GatewayJSON.string("\u{01}\u{08}\u{1F}").text == "\"\\u0001\\u0008\\u001f\"")
        #expect(GatewayJSON.string("é 😀 日本").text == "\"é 😀 日本\"")
        #expect(GatewayJSON.string("/").text == "\"/\"")
        #expect(GatewayJSON.string("\u{7F}").text == "\"\u{7F}\"")
    }

    @Test("keys are escaped the same way as strings")
    func writesKeys() throws {
        let value = GatewayJSON.object([GatewayJSONField("a\"b\n", .null)])
        #expect(value.text == "{\"a\\\"b\\n\":null}")
        #expect(try parse(value.text) == value)
    }

    @Test("whitespace between tokens is tolerated")
    func toleratesWhitespace() throws {
        let value = try parse(" \t\r\n{ \"a\" : [ 1 , 2 ] ,\n\"b\" : { } } \n")
        #expect(value.text == "{\"a\":[1,2],\"b\":{}}")
    }

    @Test("invalid documents are rejected")
    func rejectsInvalid() {
        let cases = [
            "", "   ", "{} x", "[1,]", "{\"a\":1,}", "\"abc", "hello", "tru", "nul", "[1 2]", "{\"a\"}",
            "{\"a\":}", "{a:1}", "[", "{", "{\"a\":1", "\"a\nb\"", "-", "--1", "1e", "1.2.3", "nan", "[1,,2]",
            "'a'", "{\"a\" 1}",
        ]
        for text in cases {
            #expect(GatewayJSON.parse(text) == nil, "should reject \(text.debugDescription)")
        }
    }

    @Test("nesting up to the maximum parses and deeper nesting is nil rather than a stack overflow")
    func limitsNesting() {
        #expect(GatewayJSON.parse(nested(GatewayJSON.maximumNesting)) != nil)
        #expect(GatewayJSON.parse(nested(GatewayJSON.maximumNesting + 1)) == nil)
        #expect(GatewayJSON.parse(nested(200_000)) == nil)
        let objects = String(repeating: "{\"a\":", count: 200_000) + "1" + String(repeating: "}", count: 200_000)
        #expect(GatewayJSON.parse(objects) == nil)
    }

    @Test("setting replaces in place, appends when new, removes on nil and ignores non objects")
    func setsMembers() throws {
        let value = try parse("{\"a\":1,\"b\":2,\"c\":3}")
        #expect(value.setting("b", to: .string("x")).text == "{\"a\":1,\"b\":\"x\",\"c\":3}")
        #expect(value.setting("d", to: .bool(true)).text == "{\"a\":1,\"b\":2,\"c\":3,\"d\":true}")
        #expect(value.setting("a", to: nil).text == "{\"b\":2,\"c\":3}")
        #expect(value.setting("zzz", to: nil) == value)
        #expect(GatewayJSON.array([]).setting("a", to: .null) == .array([]))
    }

    @Test("removing drops the named keys and keeps the order of the rest")
    func removesMembers() throws {
        let value = try parse("{\"a\":1,\"b\":2,\"c\":3,\"d\":4}")
        #expect(value.removing(["b", "d", "nope"]).text == "{\"a\":1,\"c\":3}")
        #expect(GatewayJSON.string("x").removing(["a"]) == .string("x"))
    }

    @Test("fields skips nil values and keeps the written order")
    func buildsFields() {
        let value = GatewayJSON.fields(["z": .integer(1), "skipped": nil, "a": .null, "m": .string("x")])
        #expect(value.text == "{\"z\":1,\"a\":null,\"m\":\"x\"}")
    }

    @Test("decimal writes whole numbers without a fraction and non finite numbers as null")
    func decimalHelper() {
        #expect(GatewayJSON.decimal(3) == .number("3"))
        #expect(GatewayJSON.decimal(-2) == .number("-2"))
        #expect(GatewayJSON.decimal(0.25) == .number("0.25"))
        #expect(GatewayJSON.decimal(.nan) == .null)
        #expect(GatewayJSON.decimal(.infinity) == .null)
        #expect(GatewayJSON.decimal(1e20).double == 1e20)
    }

    @Test("integer writes the digits")
    func integerHelper() {
        #expect(GatewayJSON.integer(-7) == .number("-7"))
        #expect(GatewayJSON.integer(Int.max).int == Int.max)
    }

    @Test("realistic request bodies reparse to an equal value after being written")
    func roundTripsBodies() throws {
        let bodies = [
            "{\"model\":\"gpt-5\",\"messages\":[{\"role\":\"system\",\"content\":\"You are \\\"terse\\\".\"},"
                + "{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"line1\\nline2\\t\\u0001 😀\"}]}],"
                + "\"temperature\":0.7,\"max_tokens\":4096,\"stream\":true,\"stop\":null}",
            "{\"model\":\"claude\",\"tools\":[{\"name\":\"read\",\"input_schema\":{\"type\":\"object\",\"properties\":"
                + "{\"path\":{\"type\":\"string\"},\"limit\":{\"type\":\"integer\",\"minimum\":1e0}},\"required\":[\"path\"]},"
                + "\"cache_control\":{\"type\":\"ephemeral\"}}],\"tool_choice\":{\"type\":\"auto\"},\"top_p\":1.0}",
            "{\"contents\":[{\"role\":\"user\",\"parts\":[{\"text\":\"héllo\"}]}],\"generationConfig\":{\"maxOutputTokens\":12345678901234567890,"
                + "\"temperature\":-0,\"stopSequences\":[]}}",
            "[1,[2,[3,[4,{\"deep\":[true,false,null]}]]]]",
        ]
        for body in bodies {
            let value = try parse(body)
            let written = value.text
            #expect(try parse(written) == value)
            #expect(try parse(written).text == written)
            #expect(value.data == Data(written.utf8))
        }
    }
}
