import Foundation
@testable import Core

enum GatewayRepairFixtures {
    static let tools = #"""
        [{"type":"function","function":{"name":"read_file","description":"Read a file from disk","parameters":{"type":"object","properties":{"path":{"type":"string"}},"required":["path"]}}},{"type":"function","function":{"name":"write_note","description":"Write a note with metadata","parameters":{"type":"object","properties":{"path":{"type":"string"},"meta":{"type":"object","properties":{"tags":{"type":"array","items":{"type":"string"}},"priority":{"type":"integer"},"draft":{"type":"boolean"}},"required":["tags","priority","draft"]}},"required":["path","meta"]}}}]
        """#

    static let glmAnswer = #"""
        {"id":"chatcmpl_proxy_63a7f1e52dff43bbbf8fdf9d552650ce","object":"chat.completion","created":1795923328,"model":"glm-5.3-flash","choices":[{"index":0,"message":{"role":"assistant","content":null,"reasoning_content":"The user wants me to call both tools in parallel: read a.txt and write a note. These are independent calls, so I should make them in the same block.","tool_calls":[{"id":"call_e742d6ddce8243f1a45f1624","type":"function","function":{"name":"read_file","arguments":"{\"path\":\"a.txt\"}"}},{"id":"call_304672731e6f43c5873105da","type":"function","function":{"name":"write_note","arguments":"{\"meta\":{\"draft\": false, \"priority\": 2, \"tags\": [\"x\", \"y\"]},\"path\":\"notes/todo.md\"}"}}]},"logprobs":null,"finish_reason":"tool_calls"}],"usage":{"prompt_tokens":312,"completion_tokens":84,"total_tokens":396,"prompt_tokens_details":{"cached_tokens":0},"completion_tokens_details":{"reasoning_tokens":34}}}
        """#

    static let deepseekAnswer = #"""
        {"id":"chatcmpl_proxy_be73372713ea4edb884d4f59037b02e9","object":"chat.completion","created":1795923336,"model":"deepseek-v4.1-flash","choices":[{"index":0,"message":{"role":"assistant","content":"I'll call both tools now in parallel.\n\n","reasoning_content":"The user wants both tools called in parallel. But write_note requires meta and path only, no content? The schema has path, meta. Let's just call both.\n\nI should call read_file for a.txt and write_note for notes/todo.md.","tool_calls":[{"id":"chatcmpl-tool-b6e7842eca74cb8b","type":"function","function":{"name":"read_file","arguments":"{\"path\": \"a.txt\"}"}},{"id":"chatcmpl-tool-aada19600ccfc9f0","type":"function","function":{"name":"write_note","arguments":"{\"path\": \"notes/todo.md\", \"meta\": {\"tags\": [\"x\", \"y\"], \"priority\": 2, \"draft\": false}}"}}]},"logprobs":null,"finish_reason":"tool_calls"}],"usage":{"completion_tokens":168,"completion_tokens_details":{"reasoning_tokens":53},"prompt_tokens":448,"total_tokens":616}}
        """#

    static let cohereStream = #"""
        data: {"id":"chatcmpl-bae16955-8bf1-462a-92dd-fd372b8cdff4","object":"chat.completion.chunk","created":1795923406,"model":"cohere/command-r7b-12-2024","choices":[{"index":0,"delta":{"role":"assistant","content":null},"finish_reason":null}]}
        data: {"id":"chatcmpl-bae16955-8bf1-462a-92dd-fd372b8cdff4","object":"chat.completion.chunk","created":1795923406,"model":"cohere/command-r7b-12-2024","choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"read_file_9dme5jjdge9w","type":"function","function":{"name":"read_file","arguments":""}}]},"finish_reason":null}]}
        data: {"id":"chatcmpl-bae16955-8bf1-462a-92dd-fd372b8cdff4","object":"chat.completion.chunk","created":1795923406,"model":"cohere/command-r7b-12-2024","choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":""}}]},"finish_reason":null}]}
        data: {"id":"chatcmpl-bae16955-8bf1-462a-92dd-fd372b8cdff4","object":"chat.completion.chunk","created":1795923406,"model":"cohere/command-r7b-12-2024","choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"{\"path\":\"a.txt\"}"}}]},"finish_reason":null}]}
        data: {"id":"chatcmpl-bae16955-8bf1-462a-92dd-fd372b8cdff4","object":"chat.completion.chunk","created":1795923406,"model":"cohere/command-r7b-12-2024","choices":[{"index":0,"delta":{"tool_calls":[{"index":1,"id":"write_note_rahfzqce66b2","type":"function","function":{"name":"write_note","arguments":""}}]},"finish_reason":null}]}
        data: {"id":"chatcmpl-bae16955-8bf1-462a-92dd-fd372b8cdff4","object":"chat.completion.chunk","created":1795923406,"model":"cohere/command-r7b-12-2024","choices":[{"index":0,"delta":{"tool_calls":[{"index":1,"function":{"arguments":""}}]},"finish_reason":null}]}
        data: {"id":"chatcmpl-bae16955-8bf1-462a-92dd-fd372b8cdff4","object":"chat.completion.chunk","created":1795923406,"model":"cohere/command-r7b-12-2024","choices":[{"index":0,"delta":{"tool_calls":[{"index":1,"function":{"arguments":"{\"path\":\"notes/todo.md\",\"meta\":{\"tags\":[\"x\",\"y\"],\"priority\":2,\"draft\":false}}"}}]},"finish_reason":null}]}
        data: {"id":"chatcmpl-bae16955-8bf1-462a-92dd-fd372b8cdff4","object":"chat.completion.chunk","created":1795923406,"model":"cohere/command-r7b-12-2024","choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}
        data: {"id":"chatcmpl-bae16955-8bf1-462a-92dd-fd372b8cdff4","object":"chat.completion.chunk","created":1795923406,"model":"cohere/command-r7b-12-2024","choices":[],"usage":{"prompt_tokens":146,"completion_tokens":76,"total_tokens":222,"prompt_tokens_details":{"cached_tokens":146}}}
        data: [DONE]
        """#

    static var declared: [GatewayTool] {
        let body = GatewayJSON.parse(#"{"model":"m","messages":[],"tools":"# + tools + "}")
        return body.flatMap { try? OpenAIChatCodec.decodeRequest($0).tools } ?? []
    }

    static var cohereEvents: [ServerSentEvent] {
        cohereStream.split(separator: "\n").map { ServerSentEvent(data: String($0.dropFirst(6))) }
    }

    static func answer(_ text: String) -> GatewayCanonicalResponse {
        GatewayCanonicalResponse(id: "resp_1", model: "m", parts: [.text(text)], stop: .endTurn, usage: GatewayUsage(output: 5))
    }
}
