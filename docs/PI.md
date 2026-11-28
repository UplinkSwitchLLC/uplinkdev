# The Pi RPC protocol

Ground truth, from `pi` 1.6.1 (`@earendil-works/pi-coding-agent`) on this machine on 2026-11-28: the
documentation shipped with the binary under `docs/` (`rpc.md`, `rpc-commands.md`,
`rpc-extension-ui.md`, `json.md`, `message-types.md`, `custom-provider.md`, `extensions.md`) and a
probe against the real process that sent no prompt to a model. Pi's RPC mode is neither ACP nor
JSON-RPC: it is its own strict JSONL, one object per line, with no `jsonrpc` member and no method
names. The code is `Sources/Core/Agent/Pi/`.

## How UplinkDev invokes it

```
pi --mode rpc [--model <provider/id>] [--thinking <level>] [--session <id>] [-e <extension file>]
```

The working directory is the worktree. The executable is `AgentCatalog.executable(for: .pi,
override:)` with the override from settings, as for every other CLI. The environment is built by
`AgentAccountEnvironment.apply(launching: .pi, ...)`, so no provider key the app inherited reaches
Pi, and anything of UplinkDev's is merged after it. stderr is diagnostics and is kept only as a
tail for the closing error; it is never parsed.

`--thinking` is passed only when the chat's effort is one of Pi's levels (`off`, `minimal`, `low`,
`medium`, `high`, `xhigh`, `max`); anything else is left off rather than refused. No setter command
is ever sent: `set_steering_mode` and `set_auto_compaction` were measured writing to
`~/.pi/agent/settings.json`, and the others are not known not to.

## Framing

A command is `{"id":"ud-7","type":"<command>", ...fields}`. A reply is
`{"id":"ud-7","type":"response","command":"<command>","success":true,"data":{...}}`, or
`"success":false` with an `error` string. Ids are optional on the wire and UplinkDev always sends
one, because replies are correlated by id and not by order. Events have a `type` and no id. An
event a command causes (`thinking_level_changed`, `queue_update`) arrives before that command's
reply. A line that is not a JSON object, a reply nobody is waiting for, and the id-less `parse`
failure are skipped. `PiClient` has a watchdog per command like `ACPClient`'s: two minutes, and ten
for `prompt` and `compact`.

## The handshake

There is none. Pi prints no ready line (measured), so UplinkDev starts the process and sends
`get_state`. Its reply carries `sessionId`, which is stored as the segment's `agentSessionID`, and
`model` (with `provider`, `id` and `contextWindow`), which names the model in the transcript and
gives the context window. A `system/init` row in Claude's shape is written then.

## A turn

`prompt` with `message` starts a run. Its reply means accepted, not finished: `data.disposition` is
`started`, `queued` or `handled`, and `handled` (an extension command consumed it) ends the turn at
once with an empty result. The run then streams:

- `message_update` with `assistantMessageEvent`: `text_delta` / `text_end`, `thinking_delta` /
  `thinking_end`, `toolcall_start` / `toolcall_delta` / `toolcall_end`. Deltas are live text; the
  `_end` content is authoritative and becomes the row.
- `message_end`: the finished message. An assistant message adds its `usage` to the turn's total,
  and supplies any text that never streamed.
- `tool_execution_start` / `tool_execution_end`: the call and its result (`result.content` text,
  `isError`).
- `agent_end`, and then `agent_settled`. Only `agent_settled` ends the turn, because retries,
  compaction recovery, steering and follow-ups all happen after `agent_end`.

Pi's built-in tools take Claude's names and inputs so the existing renderers and the inline diff
work: `read` is `Read {file_path}`, `bash` is `Bash {command}`, `write` is `Write {file_path,
content}`, `grep` is `Grep`, `find` is `Glob`, `ls` is `LS`. `edit` carries
`{path, edits:[{oldText, newText}]}`: one replacement becomes `Edit {file_path, old_string,
new_string}`, several become one `MultiEdit {file_path, edits:[{old_string, new_string}]}`, which
is what `ToolInputView` and `TurnScan` already draw and count. A relative path is made absolute
against the worktree. Any other tool, MCP tools (`mcp__server__tool`) included, keeps its own name
and arguments.

The turn ends with a `result` line carrying the summed `usage` (input, output, cache read, cache
write, reasoning), `total_cost_usd` from the messages' `usage.cost.total`, and the model's context
window under `modelUsage`, so `AgentEvent.decode` reads it exactly as it reads Claude's. An assistant
message that stopped with `error` or `length` makes the result an error with Pi's `errorMessage` as
its summary. `auto_retry_start` becomes a retry signal. Pi's `get_session_stats` also reports
`contextUsage`, which UplinkDev does not ask for: the window from `get_state` is what the session
row keeps, as for the other runners.

## Steering

A message sent while a turn runs goes to Pi at once as `steer`, which Pi delivers after the current
assistant turn finishes its tool calls and before the next model call. If Pi refuses it (the run
has just ended), the message starts a turn of its own with `prompt`.

## Compaction

`/compact`, optionally followed by instructions, is not sent as a prompt: the runner sends
`compact` (with `customInstructions` when there are any) and shows it as a `Compact` tool row whose
result says how many tokens it went from and to, or why it failed, and ends the turn with a result
carrying the summary call's usage. Automatic compaction (`compaction_start` and `compaction_end`
with reason `threshold` or `overflow`) is shown the same way, with a `compacting` status while it
runs. A manual compaction's own events are ignored, because the runner already shows it.

## Stop

`cancelNow()` answers any open extension dialog as cancelled, moves the session to cancelled and
sends `abort`, whose reply waits until Pi is idle. The run ends with `agent_settled` and
`aborted: true`, which is stored as a result that is not an error. The process stays alive, and the
next send waits for the abort to finish before it prompts, so a late settle cannot end the new turn.
`terminateNow()` closes stdin and sends SIGTERM, then SIGKILL after three seconds; Pi documents
closing stdin as the orderly shutdown.

If the process ends mid-turn the turn fails with the reason and the tail of stderr. The next send
starts a new process with `--session <id>`.

## Resume

`--session <id>` opens a stored session by id and resumes it in its own working directory, which is
the worktree. If Pi cannot open it (the process ends before `get_state` answers), the runner starts a
fresh session, stores the new id and resets the segment's cursor, so the next prompt carries the
whole conversation.

## Models

`PiModelCatalog.live` starts `pi --mode rpc --offline --no-session` in the agent scratch directory,
sends `get_available_models` and `get_state`, and stops it. Each model is named `provider/id`,
which is what `--model` takes. Efforts are Pi's thinking levels: a model with `reasoning: false`
offers none; one with a `thinkingLevelMap` offers the documented levels the map gives a value
(measured: `off` and `minimal` map to null on some models, and the map can name `ultra`, which is
not a level); one without a map offers `off` to `high`. The model `get_state` starts on is the
default.

## Permissions

Pi has no approval gate. Its own `security.md` says it "does not ask for approval before every tool
call", and that was confirmed: **without an extension, Pi runs every tool unasked, whatever the
chat's permission mode says.** The first time a chat on any mode other than bypass starts a Pi
session, the runner stores one `.notice` row saying so (`PiNotice`, stored the way
`ClaudeChromeNotice` is).

What Pi does have is extension dialogs. An extension's `ctx.ui.confirm`, `select`, `input` or
`editor` arrives as `extension_ui_request` and blocks until an `extension_ui_response` with the same
id comes back. UplinkDev maps the ones that map cleanly onto the permission card: `confirm` is
answered `{"confirmed": true|false}`, and a `select` with exactly two options is answered with the
first option for allow and the second for deny. `input`, `editor`, longer selects and any method it
does not know are answered `{"cancelled": true}` at once, so Pi never waits. A dialog with a
`timeout` resolves itself in Pi, and the card is closed then. `notify` becomes a notice row;
`setStatus`, `setWidget`, `setTitle` and `set_editor_text` expect no reply and are ignored.

## The gateway

When a chat's model is `gateway:<name>`, Pi is pointed at the embedded gateway without touching
`~/.pi`. The runner writes a small extension into a per-session file in the agent scratch
directory (`<tmp>/uplinkdev-agent-scratch/pi-session-<session>.ts`, mode 0600, never the worktree and never the
home directory), loads it with `-e`, and launches with `--model uplinkdev/<name>`. The file is
`PiGatewayExtension.text`, a pure function:

```ts
export default function (pi) {
  pi.registerProvider("uplinkdev", {"name":"UplinkDev gateway","baseUrl":"http://127.0.0.1:<port>/v1",
    "apiKey":"$UPLINKDEV_GATEWAY_TOKEN","api":"openai-completions","models":[{"id":"<name>", ...}]});
}
```

The token is never in the file and never in argv: it is `UPLINKDEV_GATEWAY_TOKEN` in the child's
environment, merged after `AgentAccountEnvironment.apply`. Every name the gateway offers is
declared, with `reasoning: false`, so `--thinking` is not passed for a gateway chat. The shape
follows these lines of the shipped documentation:

> "Call `pi.registerProvider()` from the extension factory. Pi waits for asynchronous factories
> before startup continues, so providers registered there are available to startup model selection"
> (`custom-provider.md`)

> "When a service implements a supported protocol but has its own model catalog, register the
> endpoint and only the models the service actually exposes" (`custom-provider.md`, followed by the
> `pi.registerProvider("acme", { name, baseUrl, apiKey: "$ACME_API_KEY", api: "openai-completions",
> models: [...] })` example)

> "`apiKey` - API key literal, environment interpolation (`$ENV_VAR` or `${ENV_VAR}`), or leading
> `!command`." and "`models` - Array of model definitions. If provided, replaces all existing models
> for this provider." (`extensions.md`, legacy config options)

> "`-e`, `--extension <path>`: Loads an extension file or directory ... and is repeatable."
> (`cli.md`)

The same route was measured: an extension calling `pi.registerProvider("gw", {...apiKey: "$GW_KEY",
api: "openai-completions"...})` loaded with `-e` made `get_state` report that provider and base URL.

## What Pi has no wire for

- **A per-launch MCP server flag.** No flag adds one; servers come from `~/.pi/agent/mcp.json`, a
  trust-gated `.pi/mcp.json` in the project, or `pi.registerMcpServer` from an extension. UplinkDev
  writes neither file: the session's generated extension (`PiSessionExtension`) calls
  `pi.registerMcpServer` for the workspace bridge, with `exposure: "direct"`, and for every server of
  the MCP hub, with secrets as `${VAR}` and their values in the child's environment. See
  `docs/MCP-HUB.md`.
- **A permission gate**, above.
- **Rewind.** Pi has `fork` and `get_fork_messages`, but UplinkDev does not offer rewind for Pi.
- **Usage limits.** Pi reports provider failures as an assistant `errorMessage` with no stable
  code, so `TurnStopCause` treats a Pi turn as `.other`.
