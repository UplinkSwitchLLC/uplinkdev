# The Kilo ACP protocol

Ground truth, captured from `kilo` 7.8.32 (npm `@kilocode/cli`, an OpenCode fork) on this machine on
2026-11-28. No prompt was ever sent: everything below was measured with the handshake, sessions and
read-only subcommands, and anything that needs a turn is said to be unmeasured.

## How UplinkDev invokes it

```
kilo acp
```

Nothing else goes on the command line, in any permission mode. Working directory is the worktree.
Input is JSON-RPC 2.0 on stdin, one object per line; every message carries `"jsonrpc":"2.0"`. stdout
has no banner. stderr is silent on success; on a JSON-RPC error Kilo also prints a pretty copy of the
failing request there, which is not JSON and is never parsed. Closing stdin ends the process with
status 0 in under a fifth of a second.

`clientCapabilities` is sent empty, as for Grok: Kilo has its own tools.

## Handshake

`initialize` answers, in full:

```json
{"protocolVersion":1,
 "agentCapabilities":{"loadSession":true,"mcpCapabilities":{"http":true,"sse":true},
   "promptCapabilities":{"embeddedContext":true,"image":true},
   "sessionCapabilities":{"close":{},"fork":{},"list":{},"resume":{}}},
 "authMethods":[{"description":"Run `kilo auth login` in the terminal","name":"Login with Kilo","id":"kilo-login"}],
 "agentInfo":{"name":"Kilo","version":"7.8.32"}}
```

No `_meta`. `ACPAgentCapabilities` reads it: `resume` is advertised, so a stored session is reopened
with `session/resume`; `close` is advertised, so an evicted runner closes its session.

`session/new` answers with exactly two keys, `sessionId` and `configOptions`. There is no `models`, no
`modes` and no `_meta.modelState`:

```json
{"sessionId":"ses_ddf572c29ffehbNZtDSUgOnY35",
 "configOptions":[
  {"id":"model","name":"Model","category":"model","type":"select","currentValue":"easycli/gpt-6-astra",
   "options":[{"value":"7api/claude-opus-5-5-max","name":"7api/claude-opus-5-5-max"},
              {"value":"easycli/gpt-6-astra","name":"AIUsage (CLIProxyAPI)/gpt-6-astra"}, ...]},
  {"id":"mode","name":"Session Mode","category":"mode","type":"select","currentValue":"code",
   "options":[{"value":"code",...},{"value":"ask",...},{"value":"debug",...},
              {"value":"orchestrator",...},{"value":"plan",...}]}]}
```

`ACPSession.decode` reads the models from the `model` option when neither of the older shapes is
there, with the option's `name` as the display name and `currentValue` as the default. The current
mode is the `mode` option's `currentValue`. Model values are `provider/model`, and some contain `:`,
`/` or `~`.

Straight after the reply Kilo sends `available_commands_update` with one `{name, description}` per
skill it found (258 on this Mac). `ACPClient.availableCommands()` keeps the latest list; nothing renders
it yet.

## Choosing the model and the mode

`session/set_config_option` with `configId` `model` or `mode` and a plain string `value`. The reply
echoes the whole `configOptions` list with the new `currentValue`, which the client keeps. An unknown
model is refused, never accepted silently:

```json
{"code":-32602,"message":"Invalid params: model not found: nope/none","data":{"providerId":"nope","modelId":"nope/none"}}
```

`session/set_mode` and `session/set_model` also answer, with `{}` and no echo, so UplinkDev does not
use them.

UplinkDev maps its permission modes onto Kilo's honestly: `plan` is `plan`, and every other mode is
`code`, which "executes tools based on configured permissions". An orchestrator always runs in
`code`. `ask`, `debug` and `orchestrator` are Kilo's own and are not offered.

## Permissions

Kilo resolves permissions as a list of rules, its defaults first, then the owner's configuration, and
the last rule that matches wins (`kilo debug agent code` prints the list). Its default for most tools
is allow. UplinkDev adds rules through the inline configuration below, and they land after the owner's:

| Mode | Rules added |
| --- | --- |
| Accept edits, Auto | `"bash": {"*": "ask"}`, `"webfetch": "ask"` |
| Plan, or an orchestrator | `"edit": {"*": "ask"}`, `"bash": {"*": "ask"}`, `"webfetch": "ask"` |
| Bypass | none |

Measured with `kilo debug agent code`:

- The object form merges into the owner's own object. Where the owner already has a `"*"` pattern it
  is replaced in place, so their more specific rules after it still win. The string form
  (`"bash": "ask"`) replaces the owner's whole object, deny rules included, so it is never used.
- `webfetch` takes only a plain action. `"webfetch": {"*": "ask"}` makes Kilo discard the **whole**
  inline configuration without a word, gateway provider included (`kilo models uplinkdev` then
  answers "Provider not found").
- A catch-all `"*": "allow"` lands after the owner's deny rules and overrides them, because the last
  match wins. So bypass adds no rule at all: Kilo's defaults already allow, the owner's deny rules
  stay denied, and any question Kilo still asks because of the owner's own `ask` rules is answered
  "allow once" by the runner, which is what `kilo run --auto` documents ("auto-approve permissions
  that are not explicitly denied"). A rule that adds `"*": "ask"` to a tool the owner only has deny
  patterns for turns those denies into questions, which still stop for the owner.

Questions arrive as `session/request_permission` and are answered like Grok's. The exact payload
Kilo sends was not measured, because it needs a turn.

## The inline configuration

`KILO_CONFIG_CONTENT` carries a JSON object that Kilo applies over the owner's configuration for that
process alone. `OPENCODE_CONFIG_CONTENT` and `OPENCODE_CONFIG` do nothing in Kilo; `KILO_CONFIG=<file>`,
`<cwd>/kilo.json`, `<cwd>/.kilo/kilo.json` and `<cwd>/opencode.json` also work. `ACPDialect.environment`
builds the one value from the gateway and the permission mode together: the gateway's provider
(`uplinkdev`, `@ai-sdk/openai-compatible`, the gateway's OpenAI base URL and token, every name the
gateway resolves) and the rules above. The model is then chosen as `uplinkdev/<name>` with
`set_config_option`. The owner's own providers stay listed beside it (99 became 100).

## A turn

`session/prompt` is held open until the turn ends. Not measured, because it costs tokens; UplinkDev
reads what the ACP specification and OpenCode's agent describe, tolerantly:

- `agent_message_chunk`, `agent_thought_chunk`
- `tool_call` and `tool_call_update`. A call may first arrive with an empty `rawInput`; the runner
  waits for an update that describes it before writing the `tool_use` row, and keeps the name from
  the first sighting. Names map onto Claude's: `read` Read, `edit`/`patch` Edit, `write` Write,
  `bash` Bash, `glob` Glob, `grep` Grep, `list` LS, `webfetch` WebFetch, `task` Task, `todowrite`
  TodoWrite, falling back to the ACP `kind`. Input keys `filePath`, `oldString`, `newString` and
  `replaceAll` read as Claude's. A `diff` content item (`path`, `oldText`, `newText`) fills an Edit,
  or a Write when there was no old text, so the inline diff viewer shows it.
- `usage_update`: `used` and `size` of the context window, and an optional cumulative `cost`.
- The prompt reply's `usage` gives the turn's tokens.

Cost: when the chat runs through the gateway the gateway counts it, so the result row carries tokens
only. Otherwise a cost Kilo reports in `usage_update` is counted per turn as the difference from the
turn before.

`session/cancel` is a notification. Stop answers pending questions as cancelled first.

## Resuming and closing

`session/resume` with `sessionId`, `cwd` and `mcpServers` works across processes, because Kilo keeps
sessions in its own database. Its reply is `configOptions` alone, with Kilo's default model and `code`
again rather than what was chosen, so the runner sets the model and the mode again before every prompt.
`session/load` gives the same reply. `session/list` answers `sessionId, cwd, title, updatedAt`, newest
first. `session/close` answers `{}`.

Every `session/new` adds a row to Kilo's own session store, which is why the model list comes from one
short session that is closed at once, cached for fifteen minutes (`KiloModelCatalog`).

## MCP

`mcpServers` on `session/new` takes the workspace bridge as a stdio server, `command`, `args` and `env`
as an array of `{name, value}`. Measured: a `session/new` carrying one was accepted without an error.
Whether the model can then call it was not measured.
