# Model adaptation

The gateway (`docs/GATEWAY.md`) talks to many providers and many models, and they differ in ways
an agent should never have to know about: which name the output limit goes under, which parameters
a model refuses, how much output a reasoning model needs before it says anything at all. The gateway
learns these things, keeps them per model, and adjusts each request to fit. **Every adjustment is
named in that request's notes**, which the Wire tab shows, and every value it knows is shown in
Settings with where it came from. Nothing here adds a prompt, shortens a conversation, or changes a
message, a tool definition or schema, the system text, a thinking block or a `cache_control`
marker: only request parameters are renamed, left out or given another value, and when a model
cannot do what is asked without touching the context, the provider's refusal goes back as it was.

Everything is in `Sources/Core/Gateway` with tests in `Tests/CoreTests/GatewayModelProfileTests.swift`,
`GatewayAdaptationTests.swift` and `GatewayAdaptiveServiceTests.swift`.

## Models from the provider

`GatewayModelCatalogue` reads a provider's model list in each shape seen in practice, and keeps
for each model whatever the list declares:

| Shape | Window | Output limit | Prices | Capabilities |
| --- | --- | --- | --- | --- |
| OpenAI (`data[].id`) | none | none | none | none |
| OpenRouter | `context_length`, `top_provider.context_length` | `top_provider.max_completion_tokens` | `pricing.prompt`, `completion`, `input_cache_read` per token | `supported_parameters`, `architecture.input_modalities` |
| LiteLLM (`model_name`, `model_info`) | `max_input_tokens` | `max_output_tokens` | `input_cost_per_token`, `output_cost_per_token`, `cache_read_input_token_cost` | `supports_function_calling`, `supports_parallel_function_calling`, `supports_vision`, `supports_reasoning`, `supports_response_schema`, `supports_prompt_caching` |
| Anthropic (`/v1/models`) | `max_input_tokens` | `max_tokens` | none | `capabilities` where given |
| Gemini (`models[].name`) | `inputTokenLimit` | `outputTokenLimit` | none | `thinking`; a model without `generateContent` is left out |
| vLLM | `max_model_len` | none | none | none |

A price per token is converted to dollars per million. A model whose list gives no price is priced
from `ModelPrices` (Claude and OpenAI models by name, whichever protocol serves them) and that
price is marked as coming from the app's table; the repository has no table of context windows, so
none is guessed.

The list is read when the gateway starts with the app, when a provider is saved, and on Refresh
(`GatewayModel.refresh`, which calls `GatewayService.discover` over the gateway's own upstream
session rather than a new one per click). A failure is kept in `GatewayCatalogueStatus` and shown on
the provider; the models read last time stay offered. A provider whose list is switched off, or
whose list fails, still offers the models defined by hand, and those screens say why a text field
is there.

## Capability profiles

`GatewayModelProfile` is what is known of one provider's model, keyed by provider and model
(`GatewayProfileKey`), stored as JSON under the setting `gateway.profiles` (`GatewayProfiles`, no
table). `GatewayProfileBook` holds it in memory for the request path, writes it at most once every
two seconds, and once more when the gateway stops.

| Field | Means |
| --- | --- |
| `contextWindow`, `maxOutputTokens` | tokens |
| `inputPrice`, `cachedInputPrice`, `outputPrice` | dollars per million tokens |
| `tokenLimitParameter` | `max_tokens`, `max_completion_tokens` or `max_output_tokens`: the name the API takes |
| `tools`, `parallelToolCalls` | whether it calls tools, and several in one answer |
| `toolCalls` | whether a call arrives in the API's tool field or is written as text |
| `vision`, `structuredOutput`, `promptCaching` | as declared |
| `reasoning` | none, or the parameter (`reasoning_effort`, `reasoning.effort`, `thinking`, `output_config.effort`) and the levels it accepts |
| `minimumOutputBudget` | the least output limit at which it answers; below it a reasoning model spends the whole limit thinking and says nothing |
| `streamUsage` | whether a stream reports usage when `stream_options.include_usage` is sent |
| `rateLimitHeaders` | the rate limit headers its responses carry |
| `refusedParameters` | parameters it refuses, left out of every later request |

Every field is a `GatewayFact`: the value, its source and when. The sources, lowest first, are the
app's table, the provider's list (`declared`), a probe or a response (`probed`, `learned`, which are
equal), and the owner (`owner`). A value is replaced only by one from a source at least as high, so
the provider's list never undoes a measurement, and **an owner edit is never overwritten by
anything the gateway learns**. Forget My Edits hands each field back.

The profile reaches the rest of the app through `GatewayResolvedTarget.profile`, which
`GatewayRouter.resolve(_:in:profiles:)` fills. `GatewayResolvedTarget.definition` is the model's
hand definition with any value it lacks taken from the profile, so the codecs, the cost guard,
pricing and `GatewayLaunch.definition` (the native agent's and Pi's `maxOutputTokens`) all see the
discovered window and output limit without anything typed. `HandoffPlan.contextWindow` still
resolves without profiles and sees only hand definitions.

Before each attempt, `GatewayAdaptation.apply` fits the upstream body to the profile, on the
same-protocol path as well as the translated one: the learned token-limit name replaces the other
Chat Completions name, refused parameters are left out, an output limit below the minimum budget
is raised to it, and one above a learned or owner-set ceiling is lowered to it. Each change is one
note naming the model and the source of what it acted on.

Settings, Providers & Gateway, **Models…** on a provider (`GatewayModelsSheet`) lists every model
with its window, output limit, price and capabilities and the source of each (an owner edit is
marked with a person), Refresh, and per model Test Model and Edit.

## Probes

`GatewayModelProbe` is a fixed battery of cheap requests over the provider's own protocol, each
built as a canonical request and encoded by that protocol's codec, so one battery covers every
protocol:

1. **Output limit.** "What is 17 times 23? Reply with the number only." at 16, 256, 1024 and 4096
   tokens, stopping at the first that answers without running into the limit. A reasoning model
   spends a tiny limit thinking and answers empty or cut off, so running into the limit counts as
   too small. The smallest limit is tried three times and passes only if all three answer: measured
   on `gpt-6-luna` through the local proxy, the same request at 16 tokens alternated between an
   answer and an empty reply (the proxy spreads it over backends that reason differently). The
   first limit that answered is the minimum budget. The token-limit name that was accepted is recorded too.
2. **Other token-limit parameter** (Chat Completions only). The same at the working limit under the
   other name, to learn whether both are accepted.
3. **Forced tool call.** One tool, `tool_choice` required: did the call come in the tool field, as
   text, or not at all. A call written as text marks the route in `GatewayRouteHealth`, so its
   answers are repaired from then on (Repairs, below).
4. **Parallel tool calls.** Two cities, `parallel_tool_calls` true: one call or two.
5. **Usage in a stream.** A stream at the working limit: was usage reported.
6. **Reasoning parameter.** Effort `low`: was the parameter accepted, and did the model reason.

The working limit for 2 to 6 is the minimum budget, or 128 tokens when that is smaller, so every
probe stays tiny except the one about the limit. A refusal during a probe is corrected once, as a
real request would be, and learned. Each result updates the profile with source `probed`. The
battery is about ten requests.

It runs when the owner presses Test Model, and once by itself in the background the first time a
model is used through the gateway (`GatewayService.probeOnFirstUse`, on only when the service is
built from the store), never holding up that request.

## Learning from responses

Two things a real response can say are corrected once, before any byte has gone to the client, then
remembered with source `learned` so later requests are right from the start:

- **A refused parameter.** `GatewayParameterRefusal` reads a `400` or `422` naming one of the
  adjustable parameters (the three token-limit names, `temperature`, `top_p`, `top_k`,
  `reasoning_effort`, `reasoning`, `output_config.effort`, `parallel_tool_calls`, `stream_options`,
  the penalties, `seed`, `logprobs`, `n`, `user`, `metadata`, `service_tier`, `store`, `logit_bias`,
  `prompt_cache_key`, `safety_identifier`, `verbosity`) and decides one change: rename the token
  limit to the name the provider asks for, lower it to the bound the message names, give an effort
  the nearest level the message lists, or leave the parameter out. The matcher was written from real
  texts (OpenAI's "Use 'max_completion_tokens' instead", "Only the default (1) value is supported",
  the local proxy's "max_output_tokens must be an integer between 1 and 131072" and "valid levels:
  low, medium, high, xhigh, max", Anthropic's "does not support the effort parameter" and "cannot
  both be specified", vLLM and Mistral's "Extra inputs are not permitted", LiteLLM's
  `UnsupportedParamsError`, DeepSeek's "valid range of max_tokens is [1, 8192]"). A refusal that
  holds only in a condition ("only allowed when tools are specified") or is about a value range is
  corrected for that request and not remembered. The Anthropic token limit is never removed, since
  the protocol requires it. A second refusal goes back to the client as the provider wrote it.
- **A thinking mode.** Anthropic Messages has two ways to ask for thinking: `thinking: {type:
  enabled, budget_tokens}` for Claude models before 4.6 (Haiku 4.5, Sonnet 4.5, Opus 4.5 and older),
  and `thinking: {type: adaptive}` with `output_config.effort` for Opus and Sonnet 4.6 and later, the
  5.x models, Fable and Mythos, which refuse a budget with a `400`. `AnthropicThinking` decides which.
  A `reasoning` fact decides it only when it was probed, learned from a response or set by the
  owner (`thinking` means a budget, `output_config.effort` means adaptive): a catalogue's generic
  "supports reasoning" is recorded as `declared` and says nothing about the mode. Otherwise the
  model's name decides (`AnthropicThinking.tableMode`): a context suffix such as `[1m]` is dropped,
  `claude-` must start the id or follow `/`, `.`, `:` or `@`, the version is read next to the family
  in either form (`claude-opus-5.5`, `claude-opus-4-6`, `claude-3-7-sonnet`) and a date after it is
  ignored. A model it cannot place keeps a budget. The encoder sends what the name says, and
  `GatewayAdaptation.apply` converts a body to what the route's model takes, after the output limit
  is settled. One rule, `AnthropicThinking.fitted`, fits a budget below the final `max_tokens` or,
  when even the smallest budget (1,024) cannot fit, leaves thinking out. Thinking never raises a
  limit the caller set; only when the request set none does the encoder choose one above the
  budget. The empty-answer retry raising a limit is its own policy (below). Every body is made
  ready by one step, `GatewayAdaptation.prepared`, in a fixed order: convert thinking to the mode
  the route takes (or the mode a correction chose for this request), fit the budget under the
  limit, then leave out the parameters the route refused. Every send runs it, in the gateway and
  in the probe: the first attempt, a corrective retry and an empty-answer retry, so a correction
  can never put back an `output_config.effort` the route turned down. A `400` or `422`
  naming thinking ("requires adaptive thinking", "adaptive thinking is not supported",
  `budget_tokens` refused), as an HTTP status or as the first event of a stream, is corrected once to
  the other mode. The correction is remembered as the `reasoning` fact only after the corrected
  request is accepted (a first event that is neither a comment nor an error, or a `2xx` body), and
  only for a mode the accepted request actually carried; a route that refuses both forms keeps its
  profile, in the gateway and in the probe, and the second refusal goes to the client. Adaptive takes the effort
  the client named, or the nearest level to its budget (`minimal` is sent as `low`).
- **An empty answer.** No text and no tool call, with the finish reason being the output limit or
  all of the output spent on reasoning (`GatewayEmptyAnswer`). It is sent once more with eight times
  the limit (at least 1024, at most the model's output limit or 32,000), the empty attempt is kept
  as a hop in the Wire tab and its tokens are charged, and the limit that worked becomes the minimum
  budget. A stream is held back for this only when its limit is at most 8192 tokens: it is buffered
  until the first text or tool call (or 1 MB) and relayed from there, so a client with a generous
  limit never waits.

Failover is unchanged and still decides on the status of the attempt. Rate limit headers a response
carries are recorded on the profile, and the final error reply passes `retry-after` and the rate
limit headers to the client on both paths. The provider key is read from the Keychain once and kept
in memory until the configuration changes or a key is saved or forgotten.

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
