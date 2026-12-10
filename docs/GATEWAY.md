# The embedded gateway

UplinkDev runs its own model gateway inside the app. It listens on `127.0.0.1` only, starts when
the app starts and stops when it quits, and there is no second process to install or keep alive.
Any agent the app launches can be pointed at it, and so can a client the owner starts by hand.

What it is for: one place that holds provider keys, names models, routes a request to a provider
and falls back to another, translates between the three request formats agents speak, counts what
each workspace spent, and shows the traffic. Everything is in `Sources/Core/Gateway`, which imports
no UI framework, so every decision here has a test in `Tests/CoreTests/Gateway*Tests.swift`.

## Endpoints

| Method and path | Speaks |
| --- | --- |
| `POST /v1/chat/completions` | OpenAI Chat Completions |
| `POST /v1/responses` | OpenAI Responses |
| `POST /v1/messages` | Anthropic Messages |
| `POST /v1/messages/count_tokens` | Anthropic token counting |
| `GET /v1/models` | the OpenAI list, or Anthropic's when `anthropic-version` is sent |
| `GET /health` | `{"status":"ok"}`, with no token |

The `/v1` prefix is optional, because some clients are given a base URL that already ends in it.
So the OpenAI base URL is `http://127.0.0.1:<port>/v1` and the Anthropic base URL is
`http://127.0.0.1:<port>`. Settings, Providers & Gateway shows both with a copy button.

The port is `41414` unless Settings says otherwise. If it is taken the gateway tries the next
twenty and then any free port, and the status line says which one it got and that the first was
taken. `GatewayListener` binds with `requiredLocalEndpoint` set to the IPv4 loopback address, so
nothing off this Mac can connect.

`41414` is also the port Orca's gateway listens on, and other tools on a Mac that runs Orca point at
it there. When Orca holds it, UplinkDev binds the next free one, and everything it hands its own
agents (`GatewayService.environment(for:)`, the variables below) is built from the port it actually
bound, never from the one it asked for, so an agent of UplinkDev never reaches the other program's
listener. `GatewayForeignPortTests` holds that against a plain socket another program could have
opened. To stop the port moving from launch to launch, give UplinkDev a port of its own, either in
Settings or with `"gateway": {"port": 41500}` in the workspace setup file
([WORKSPACE-SETUP.md](WORKSPACE-SETUP.md)), which also writes providers, keys and aliases without a
window.

## Who is calling

Every endpoint but `/health` needs a token, sent as `Authorization: Bearer`, `x-api-key` or
`x-goog-api-key`, which between them cover what every client sends.

- **A workspace token** is minted per workspace by `GatewayTokens.token(for:)` and handed to the
  agent the app launches there. It lives in memory, names exactly one workspace, and is gone when
  the workspace is archived or the app quits. It is what lets a request be counted against the workspace that made it.
- **The owner token** is for a client the owner starts themselves. It is kept in the Keychain,
  shown in Settings behind a Show button, and can be regenerated there. Requests made with it are
  counted under the owner, and only the global budget applies to them.

A request with no token or a wrong one gets `401` in the error shape of the protocol it spoke.

## Providers

A provider is a base URL, a protocol, and optionally a key, extra headers and model definitions.
`GatewayProvider` is the value, stored with the app's settings under `gateway.configuration`.

| Protocol | Base URL example | Request goes to |
| --- | --- | --- |
| `openai_chat` | `https://api.openai.com/v1` | `<base>/chat/completions` |
| `openai_responses` | `https://api.openai.com/v1` | `<base>/responses` |
| `anthropic_messages` | `https://api.anthropic.com` | `<base>/v1/messages` |
| `gemini` | `https://generativelanguage.googleapis.com/v1beta` | `<base>/models/<model>:generateContent` |

**The key is in the Keychain and nowhere else.** `GatewaySecrets` reads and writes a generic
password under the build's own gateway service, named by the provider's `apiKeyRef`. The settings
row holds the reference, never the key. A debug build is signed ad hoc, so each new build is a new
program as far as the Keychain is concerned and it asks once before handing the key over; Always
Allow answers it for that build.

**No key reaches the inspector.** A provider's error is passed through `GatewaySecretRedaction`
before it reaches the telemetry ring, the wire inspector, a hop's reason or the client: every
non-empty credential the gateway sent that provider (its key and every header value), ignoring case,
and anything shaped like a `Bearer` token, an `sk-` key or an `api_key=` value become `[redacted]`.
The raw error body is redacted before it is decoded or cut to length, and a transport or stream error
is redacted the same way (`GatewayService+Redaction.swift`, and the same in `GatewayModelProbe`).
Captured bodies of answers that succeeded are kept as they came.

**Removing a provider in Settings deletes the key under its reference**, and so does Forget Key
(`GatewayModel.delete`, `forgetKey`). The same service holds MCP credentials, so a provider whose
reference an MCP server or a custom agent also uses should not be removed there; point it at another
reference first. The workspace setup file never deletes a key.

**Each build has a service of its own** (`GatewaySecrets.service(forBundleIdentifier:)`), because
the build that creates a Keychain item owns its access list, and an item a dev build made first is
one the installed app is asked about on every launch:

| Build | Bundle identifier | Service |
| --- | --- | --- |
| The installed app | `com.uplinkswitch.uplinkdev` | `UplinkDev Gateway` |
| UplinkDev (Dev) | `com.uplinkswitch.uplinkdev.dev` | `UplinkDev Gateway (com.uplinkswitch.uplinkdev.dev)` |
| A worktree's preview | `com.uplinkswitch.uplinkdev.dev.<slug>` | `UplinkDev Gateway (com.uplinkswitch.uplinkdev.dev.<slug>)` |
| Any other bundle, a probe | its identifier | `UplinkDev Gateway (<identifier>)` |
| No bundle (`swift run`, `.build/debug`) | none | `UplinkDev Gateway (unbundled)` |

The same holds for every `keychain:<reference>` an MCP server, a custom agent or the setup file
names: it is read from the service of the build that runs. A key saved in the dev copy before this
split sits under `UplinkDev Gateway` and is not read by the dev copy any more; save it again there.
`--workspace-summary` prints the service the build uses.

How the key is sent follows the protocol (`Authorization: Bearer` for both OpenAI formats,
`x-api-key` for Anthropic, `x-goog-api-key` for Gemini) unless the provider says otherwise:
`bearer`, `x_api_key`, or `none` when the extra headers carry it. Extra headers are sent on every
request and win over anything the gateway would have set.

**Models come from the provider.** The gateway reads the provider's `/models` when it starts, when
the provider is saved, and on **Refresh** (or **Test & Fetch Models** in the editor), and keeps each
model's id together with whatever the list says of it: the context window, the output limit, prices
and what it can do. A list that cannot be read is shown on the provider in red and the last list
read is kept. No screen asks for a model id to be typed: an alias, a fallback and a model definition
pick from the provider's list, and a text field appears only for a provider with no list the gateway
could read, saying so. A model can still be defined by hand, with a context window, a maximum
output, a price per million tokens for fresh input, cached input and output, and whether it takes
tool calls and reasoning; a value typed there wins over anything read. A model with no price is
still usable; it is shown as unpriced and is not counted against a budget. A known Claude or OpenAI
model whose list gives no price is priced from the app's own table in
`Sources/Core/Spend/ModelPrices.swift`, and marked as such.

What the gateway knows of each model, where it learned it, and how that is applied to a request is
`docs/MODEL-ADAPTATION.md`. Settings, Providers & Gateway, **Models…** on a provider lists them,
tests one, and edits what is known.

macOS refuses plain `http` to a named host from an app. The gateway's `Info.plist` allows local
networking, so `http://127.0.0.1:…`, `http://localhost:…`, an IP address or a `.local` name work
for a model server on this Mac or this network. A provider anywhere else needs `https`.

## Naming a model

A client's `model` is resolved by `GatewayRouter.resolve`, in this order:

1. **An alias.** A name with no slash, mapped to a provider's model.
2. **`provider/model`.** The provider's id, a slash, and whatever model id that provider expects,
   slashes included.
3. **A bare model name** that some enabled provider lists.

Anything else is `404`, and the message lists what does resolve.

### Aliases, fallbacks and sticky routing

An alias has a primary route and an ordered list of fallbacks. Each route is a provider, a model
and optionally a reasoning effort, which then replaces whatever the client asked for.

- **Failover.** A `429`, a `408`, any `5xx` or a provider that cannot be reached moves the request
  to the next route. A refusal that is the request's own fault (`400`, `401`, `403`, `404`) is
  returned as it is, with one exception: a `400` that names a parameter the model refuses is
  corrected and sent once more to the same route (`docs/MODEL-ADAPTATION.md`, Learning from
  responses). Failover only ever happens before the first byte has gone to the client: a
  stream that breaks half way ends there, and is never replayed elsewhere. A stream is held until
  its first event, so a provider that answers `200` and then opens with an `error` event (some
  proxies write a `: connected` comment before they hear from the model) is a refusal like any
  other: its status comes from the error type (`api_error` is `500`, `overloaded_error` `529`), it
  is counted against the route, it moves to the next route, and with none left the client is
  answered with that status and the provider's message rather than with an empty stream.

  **One framer.** `SSEEventFramer` turns the provider's bytes into complete events by the SSE
  specification (LF, CR and CRLF line endings, mixed; comment lines; several `data` lines joined
  with a newline). A line ends at its LF, CR or CRLF at once, even when a CR is the last byte read:
  an LF that then arrives first is swallowed as a line ending and travels as the first byte of the
  next frame, so the frames' bytes put together are always exactly the stream. A comment line that
  comes while no field of an event is pending is a frame of its own the moment it ends, so a
  provider's heartbeat (`: ping` with no blank line after it) reaches the client at once; a comment
  inside a pending event stays with that event. Each `SSEFrame` carries its
  exact raw bytes, the parsed event when one is dispatched, and whether it held a comment. One
  byte order mark at the very start is left out of the fields and kept in the bytes. The relay,
  the hold and the redaction read frames and nothing else: an ordinary event goes to a client of
  the same protocol as its raw bytes, untouched; a comment goes as it is, or as `: keepalive` on a
  translated stream, also when it shares its frame with an event. A frame is an error when its
  protocol's decoder reads one, or when its SSE event name is `error` whatever its payload (a
  payload that is not JSON becomes the message as it is). An error is redacted on its decoded
  fields with the credentials sent on that attempt: on the same protocol every string in the JSON
  (message, type, code, param) or the plain text, encoded again, so JSON escaping cannot hide a key
  and an answer in the same chunk keeps its bytes; when translated, both its type and its message.
  A Chat Completions or Gemini chunk with no answer fields, or of type `ping`, is not an event and
  starts nothing.

  **One refusal.** Every way a provider says no becomes a `GatewayUpstreamRefusal`, made by one
  constructor from the bytes, where they came from (an HTTP status of 400 or more, a `2xx` body
  that is an error envelope or cannot be read as an answer, or an SSE frame named `error` or read
  as a failure), the response headers and the credentials sent on that attempt. It parses JSON
  when it can and redacts the decoded values, keys included, so `\/` and other escapes cannot hide
  a key; otherwise it redacts the text; it redacts before it cuts the message to 2,000 characters;
  when the error names no message it uses the redacted payload; a number equal to a credential is
  redacted too. A frame is read with its protocol's own stream decoder, so a Responses
  `response.failed` keeps its status and a Gemini prompt block stays a `400`; a frame named `error`
  is a refusal even with no data. It keeps only validated metadata: `Retry-After` and the rate-limit
  headers the providers send (`x-ratelimit-*-requests|tokens`, `anthropic-ratelimit-*`,
  `ratelimit-*`), with finite numbers, durations or dates as values, and the route's cool-down is read
  from those alone. A refused frame touches no decoder or relay state. After the stream is
  committed, a refusal on the same protocol is the provider's own frame, sanitised in place: its
  decoded values redacted and serialised again, its event name kept only if it is one of that
  protocol's error or terminal names (`error`, and `response.failed` for Responses) and otherwise
  replaced by the protocol's error name, so the stream's ids and sequence numbers stay its own. A
  translated refusal goes through the relay's live encoder. A body past its read limit is an error,
  never a truncated answer. A refusal that looks like JSON but cannot be decoded (too deep, say) is replaced by a short generic error in the protocol's own shape. A stream that breaks before commit is charged for the usage it reported before the request fails over. Rate-limit header names are learned only
  from an accepted answer. `/v1/messages/count_tokens` returns only an exact, non-negative integer `input_tokens` from a
  `2xx`, a refusal through the same constructor, and an estimate otherwise. A body or stream that
  breaks before anything reached the client is an unreached route and fails over. What
  goes to a client of the same protocol is its sanitised body (for an HTTP refusal that was JSON),
  what goes to a translated client and to telemetry, route health and the hops is its sanitised
  type and message, and it is never accepted, so it records no success and teaches the profile
  nothing. A corrective `max_tokens` clamp also bounds the empty-answer retry, and the minimum
  output budget is learned only from a retry the route accepted.

  **The hold and acceptance.** Nothing goes to the client until the first event that carries part
  of an answer (not a comment, not a `ping`, not an error), 1 MB of framed bytes (checked as each frame is added, and committed in that
  step), or `GatewayService.firstEventDeadline` (5 seconds). Five seconds is above what a healthy
  upstream needs: the proxied Claude routes measured here sent their first event within 2.7
  seconds, and it stays far below the minute a client allows before giving up on headers. Once
  committed, every later frame is relayed and the request no longer fails over. A client that goes
  away during the hold cancels the upstream request. Acceptance is separate from commitment: a route
  has accepted a request when the framer has yielded its first event that decodes to part of an
  answer, or a non-streamed answer came back `2xx`. A `ping` decodes to nothing, so an error that
  follows one is still a refusal and still fails over. Only acceptance records a success in route
  health, pins a conversation and lets a corrected request teach its profile; a stream that commits
  at the deadline and then errors, breaks or is cancelled before an accepted event teaches nothing.
  The credentials used for redaction are the ones read when that attempt's request was built, kept
  with the attempt, so a key rotated while the provider answers is still the one removed.
  A provider that says it
  is out of credit (`402`, `insufficient_quota`) moves on too, and a route that is rate limited, out
  of credit or failing repeatedly is tried after the healthy ones until its cool-down ends
  (`docs/MODEL-ADAPTATION.md`, Routing by what works). The final error a client is given carries
  the provider's `retry-after` and rate limit headers, on either path.
- **Sticky.** With "Keep a conversation on the provider that answered it" on, the gateway hashes
  the workspace, the alias, the system prompt and the first user message, and remembers which
  route answered. Later turns of that conversation try that route first, so the provider's prompt
  cache is reused instead of being rebuilt on another machine. `cache_control` markers are left
  out of the hash, because clients move them from turn to turn. A new conversation starts on the
  primary again.
- **The cost guard.** "Most a fallback may cost per request" skips a fallback whose worst case is
  over it: the request's size in bytes over four as input tokens, plus the output ceiling, at that
  model's price. The primary is never skipped, and a skipped fallback is named in the request's
  notes. A fallback with no price cannot be estimated and is not skipped.

## Translation

When the client's protocol is the provider's protocol, **the body is forwarded as it was written**.
Only the `model` field changes, plus the effort when the alias sets one. Keys keep their order,
numbers keep their spelling, and the answer comes back byte for byte. `GatewayJSON` exists for this:
it is a JSON value that keeps object keys in order, which the standard decoders do not.

When the two differ, the request goes through a canonical form (`GatewayCanonicalRequest`) and one
codec per protocol:

| Codec | From a client | To a provider |
| --- | --- | --- |
| `AnthropicMessagesCodec` | yes | yes |
| `OpenAIChatCodec` | yes | yes |
| `OpenAIResponsesCodec` | yes | yes |
| `GeminiCodec` | no | yes |

What is carried across, for requests, answers and streams alike:

- **Tool definitions**, with the JSON schema untouched and in the order it was written.
- **Tool calls and results**, including several in parallel. A streamed tool call is reassembled
  from its argument fragments by index, whichever way the provider chunks them.
- **Thinking.** Anthropic `thinking` blocks, OpenAI `reasoning_content` and Responses `reasoning`
  items map onto one another. A signature only means something to the protocol that issued it, so
  when one crosses to another protocol's client it is tagged with where it came from
  (`GatewaySignature`), and on the way back it is sent only to that protocol. A signed block is
  never sent to a provider that could not verify it.
- **`cache_control`**, kept exactly on system blocks, message blocks, tool calls, tool results and
  tools.
- **Usage**, normalised to fresh input, cached input, cache writes and output. OpenAI's prompt
  total includes the cached tokens and Anthropic's does not; `GatewayUsage` holds them apart.
- **Codex's free-form tools.** A Responses `custom` tool such as `apply_patch` is a function tool
  with one `input` string on the other side, and comes back as a `custom_tool_call`.

Answers are repaired where a model got the format wrong (broken tool call arguments, tool calls
written as text, missing ids, a stream with no finish), each repair named in the notes;
`docs/MODEL-ADAPTATION.md` has the list and where they run.

**Nothing is added, cut or summarised.** The gateway never inserts a system prompt and never
shortens a conversation. What one protocol cannot say in another (a provider-hosted tool, a
response format, a field the target has no name for) is left out and **named in the request's
notes**, which the Wire tab shows. Two fields are added because the protocol requires them:
`max_tokens` on an Anthropic request that had none (the model's own ceiling when known, from its
definition or its profile, else 8192), and `stream_options.include_usage` on a streamed Chat
Completions request, without which the provider reports no usage. Every change made to fit a model
(a renamed token limit, a parameter it refuses, a raised output limit, an alias's effort on the
same-protocol path) is named in the notes too.

Anthropic's `anthropic-version` and `anthropic-beta` headers and OpenAI's `openai-beta` are passed
through to a provider of the same protocol. On a same-protocol route the provider's response
headers come back too, rate limit headers included, since Claude Code reads them.

## Budgets

Two optional daily limits in dollars: one for every workspace together, one for each workspace.
When a limit is spent the gateway answers `402` **before the provider is called**, with a sentence
saying what was spent and where to raise the limit. Spend is the request's usage at the model's
price, added when the request finishes, a failed or cancelled stream included, since those tokens
were used. It is kept per day and per workspace under the setting `gateway.spend` for 35 days, so
a restart does not reset the day. The day is this Mac's calendar day. The setting is written at most
once every two seconds however many requests finish in between, and once more when the gateway stops,
because every settings write wakes each part of the window that watches settings.

A request in flight is counted too, at the price of its input alone (its size in bytes over four),
which is known when it arrives. So a burst cannot all pass on the same balance, and what a burst can
still go over by is the output of the requests already admitted. It is a breaker, not a meter.

## The wire inspector

`GatewayTelemetry` keeps the last 200 requests in memory (the number is a setting). For each: the
workspace, the alias and the route taken, the provider's host, every provider tried first and what
it answered, time to first token, total time, tokens per second, usage, cache hit rate, cost, and
the notes. A workspace whose agents have called the gateway gets a **Wire** tab in the inspector
that lists them live. The list is read again at most four times a second: a watcher that falls behind
is woken once for everything it missed.

Request and response bodies are kept only when "Keep request and response bodies" is on, in memory
only, cut at 2 MB each. That is the switch to turn on when a tool call arrives broken or a
provider returns an error nobody can read. Keys and tokens travel in headers and are never
recorded.

## Streaming and backpressure

A stream is relayed chunk by chunk as it arrives. When the client reads more slowly than the provider
writes, the gateway holds at most about 1 MB of the provider's answer and then pauses the provider's
request until the client has caught up, so a stalled client cannot make the app buffer a whole answer.
When the client hangs up, the provider's request is cancelled, and the request is recorded as a failure
that says the client went away. `docs/PERFORMANCE.md` has the measurements.

## Environment handed to an agent

`GatewayService.environment(for:)` gives a workspace its address and token:

| Variable | Value | Read by |
| --- | --- | --- |
| `ANTHROPIC_BASE_URL` | `http://127.0.0.1:<port>` | Claude Code |
| `ANTHROPIC_AUTH_TOKEN` | the workspace token | Claude Code |
| `OPENAI_BASE_URL` | `http://127.0.0.1:<port>/v1` | OpenAI-compatible clients |
| `OPENAI_API_KEY` | the workspace token | the same |

`docs/AGENTS-INTEGRATION.md` says which harness is given which.

## Settings keys

| Key | Holds |
| --- | --- |
| `gateway.configuration` | providers, aliases, port, budgets, inspector switches, as JSON |
| `gateway.spend` | dollars spent per day and workspace |
| `gateway.routeHealth` | per route answers, failures by kind, time to first byte, cool-downs and learned repairs, written at most every five seconds (`docs/MODEL-ADAPTATION.md`) |
| `gateway.profiles` | what is known of each provider's model, every value with its source and date, and each provider's last list read, as JSON (`GatewayProfiles`) |

The gateway adds no table and no migration, on purpose: this is a fork, and a migration of its own
would take the number upstream's next migration is going to use.

## Verifying it

```shell
./Tools/test-core.sh Gateway ServerSentEvent
```

`GatewayLiveTests` is the same thing against a real provider, and it spends tokens, so it is off
unless asked for:

```shell
UD_LIVE_GATEWAY=1 UD_GATEWAY_LIVE_KEY_FILE=<file holding the key> \
  UD_GATEWAY_LIVE_BASE=https://api.uplinkswitch.com/v1 UD_GATEWAY_LIVE_MODEL=<model> \
  ./Tools/test-core.sh GatewayLive
```

`GatewayLiveAdaptationTests` in the same file reads the proxy's model list in both list shapes, runs
the probe battery on several models, and sends a request with a limit too small for a reasoning
model and one with a limit the provider refuses, printing each profile it learned. The first suite
sends a pass-through request, a translated stream, a translated tool call and a Responses
request, then runs the real `claude` binary for one turn through the gateway on that model, under
an empty config directory so the owner's own settings and hooks play no part.

`GatewayServiceTests` starts the real listener on a free port and a second one as a stand-in
provider, and drives them over loopback with `URLSession`: pass-through fidelity, translation in
both directions, a translated stream, sticky failover on `429`, the cost guard, both budgets, port
fallback, and that a stopped gateway refuses connections.
