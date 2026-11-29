# Model adaptation

## Repairs

Weaker models get the wire format wrong in a handful of recurring ways. The gateway repairs the
ones that are unambiguous, and every repair is a line in the request's notes, which the Wire tab
shows. It never rewords what the model said, never drops text other than the exact span it turned
into a tool call, and never touches the request's context, tools or cache breakpoints.

Everything is in `Sources/Core/Gateway`: `GatewayRepair` (arguments, ids, the stop reason) and
`GatewayRepair+TextToolCalls` (calls written as text) work on a whole answer, `GatewayStreamRepair`
on a stream of canonical events, `GatewayStreamTail` closes a relayed stream, and
`GatewayRelayRepair` is what the stream relay holds. Tests: `GatewayRepairTests`,
`GatewayStreamRepairTests`, `GatewayRepairServiceTests`, with recorded answers in
`GatewayRepairFixtures`.

| What the model got wrong | What the gateway does |
| --- | --- |
| Tool call arguments that are not valid JSON | Repairs only a code fence around the JSON, trailing commas, Python `True`/`False`/`None` outside strings, unescaped control characters inside strings, and one missing final `}` when the rest parses. Anything else is passed on unchanged and noted as invalid, so the harness reports the error to the model. A cut that lost more than the last brace (an answer stopped at its token limit) is never closed up into a call that runs half its edits. |
| A tool call written as text | Hermes and Qwen `<tool_call>{"name":…,"arguments":…}</tool_call>`, Qwen's `<function=name><parameter=key>…</parameter></function>` (values typed by the tool's schema), Llama's `<function=name>{…}</function>`, `<|tool_call|>[…]`, Mistral's `[TOOL_CALLS][…]` and `[TOOL_CALLS]name[ARGS]{…}`, and a bare `{"name":…,"arguments":…}` that is the whole answer. Converted **only when the name is a tool the request declared**; the span is taken out of the visible text and nothing else is. A span that names an undeclared tool, or whose arguments do not parse, stays text, and a `<tool_call>` wrapper converts only when everything inside it is a declared call; otherwise the whole wrapper stays as written. A marker inside a Markdown code fence or inline code is an example and is never converted, and nothing is converted when the request said `tool_choice: none`. |
| A missing or repeated call id | A stable id is made from the answer's id and the call's position (`call_` and 24 hex digits), so the same answer gets the same ids and the tool results the client sends back match them. The first call to use a repeated id keeps it. |
| Tool calls with stop reason `stop` / `end_turn` | The stop reason becomes tool use, so a client that waits for it runs the calls. |
| A stream that ends without its finish marker | On a translated stream the finish is synthesised: tool use when calls were sent, else end turn. On a relayed stream the gateway appends the client protocol's own close: Chat's `finish_reason` chunk and `[DONE]`, Anthropic's `content_block_stop` for an open block, `message_delta` and `message_stop`, Responses' `response.completed` built from the answer. A stream that broke (the connection failed, or the provider sent an error) is never dressed up as finished. |
| No usage in a stream | Noted; token counts are never invented. A streamed Chat Completions request that did not ask for usage gets `stream_options.include_usage`, noted, on a same protocol route too. |

### Where repairs run

- **Translated routes** always repair: the answer is decoded to the canonical form anyway.
- **A request for several choices** (`n` above one) on a same protocol route is never re-encoded,
  since the canonical form keeps only the first; the note says so.
- **Same protocol routes** relay the answer byte for byte, as `docs/GATEWAY.md` says. The only
  exceptions are the end-of-stream close above, which is appended after the provider's last byte,
  and models known to write tool calls as text.
- **Known to write tool calls as text** is a per route flag, `writesToolCallsAsText` on
  `GatewayRouteStats`, read into `Attempt.repairsToolCalls`. With it on, a same protocol answer is
  decoded and re-encoded through the canonical form so the repair can run (noted, since fields the
  canonical form has no name for do not survive that). The request is still sent as written.
  It is set by `GatewayRouteHealth.markWritesToolCallsAsText(_:)`, which a model profile can call,
  and by the gateway itself when it sees such a call: a non-streamed same protocol answer that
  needed the conversion is repaired there and then, and a relayed stream that carried one is passed
  on as written (it is already on the wire) with a note saying later requests will be repaired.

In a translated stream the text is held only from the point where a marker could begin (a `<` or
`[` that may grow into one of the markers above, or a `{` as the first thing in an answer to a
request with tools); everything before it reaches the client as it arrives. Tool call arguments are
held until the call is complete, so they can be repaired before the client sees them, and go out
whole with the call.

### Seen in practice

Probed on 2026-11-28 through the local proxy with two parallel calls and a nested object argument,
streamed and not: `glm-5.3-flash`, `deepseek-v4.1-flash`, `kimi-k3`, `cohere/command-a`,
`cohere/command-r7b-12-2024` and `nvidia/nemotron-3-nano-omni` all returned well formed calls with
ids, finish reasons and usage, because that proxy parses tool calls server side; the repairs matter
for providers that do not (a local server without a tool parser, a raw model endpoint). `kimi-k3`
refused the proxy's default reasoning level `medium`; `qwen3.8-max` and `qwen3.7-max` answered `403
insufficient_quota`, which is what routing by what works treats as out of credit.

## Routing by what works

`GatewayRouteHealth` keeps, per route (`provider/model`), the answers it gave, its failures by
kind, a smoothed time to first byte, and whether it is waiting out a cool-down. An alias with
fallbacks tries its routes in the configured order, except that a route which is cooling down goes
after the healthy ones until its cool-down ends, and the request's notes say so: `openrouter/x put
after the healthy routes: rate limited until 03:41.` When every route is cooling the configured
order stands. A single route is never reordered, and a sticky conversation stays on its pinned
route while that route is healthy.

| Kind | Read from | Cool-down |
| --- | --- | --- |
| rate limited | `429` | the `retry-after` (or `retry-after-ms`) it sent, up to an hour; without one, only after three failures in a row |
| out of credit | `402`, or `insufficient_quota`, a billing error or a credit balance message on any status | 15 minutes |
| overloaded | `529`, `503`, or "overloaded" | `retry-after` if sent, else after three in a row |
| failing | any other `5xx` | after three in a row |
| timing out | `408`, `504`, or a request that timed out | after three in a row |
| unreachable | no answer at all | after three in a row |

Three in a row means 60 seconds. An answer from the route ends any cool-down and resets the count,
unless a newer failure was recorded after that request was sent (a slow stream finishing after a
fresh `429`), in which case it counts as an answer and the newer wait stands.
Out of credit also fails over now, as a rate limit does; any other `4xx` is still the request's own
fault, returned as it is and not counted against the route.

When a route starts cooling down, the request's notes carry one sentence ready to show in the
chat: `openrouter/x is rate limited until 03:41; the gateway uses the next route meanwhile.` The
same sentence is `notice` on the route's stats. The Wire tab lists the routes in trouble above the
requests (waiting ones first, quiet ones left out), from `WireInspectorRow.health`.

Showing that sentence as a row in the chat of the workspace that made the request is not wired.
The pieces exist: a transcript `notice` row (`MessageKind.notice`, written with
`Store.appendNext`, drawn by `TranscriptRowView` from a typed payload as `ClaudeChromeNotice` and
`PiNotice` are). What is missing is that the gateway knows the workspace a token names but not
which chat in it made the request, and that the notice row has no payload type for it. Wiring it
needs a payload type with its row view, and either the workspace token carrying the session or the
app writing the notice into the workspace's running chat when the gateway reports it.

The state lives in memory, and a JSON summary is written under the setting
`gateway.routeHealth` at most once every five seconds, and once more when the gateway stops, so a
cool-down and a learned repair survive a restart. Tests: `GatewayRouteHealthTests` and the routing
case in `GatewayRepairServiceTests`.
