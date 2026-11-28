# The UplinkDev Agent

The UplinkDev Agent (`AgentKind.native`) is an agent loop that runs inside the app. There is no CLI
to install and no third-party harness between the owner and the model: the app sends the
conversation to the embedded gateway, runs the tools the model asks for in the workspace's
worktree, and sends the results back. It exists for custom and abliterated models, which are best
run at their own speed with a prompt the owner can read in full.

Everything is in `Sources/Core/Agent/Native`, which imports no UI framework, and every decision
there has a test in `Tests/CoreTests/Native*Tests.swift`. None of those tests reaches the network or
a real model: the transport is a scripted `GatewayUpstream` that answers each round with Anthropic
server-sent events.

## How it reaches a model

One wire format. Every round is `POST {gateway base URL}/v1/messages` with `stream: true`, the
headers `Authorization: Bearer <gateway token>` and `anthropic-version: 2023-06-01`, and `model` set
to the gateway's name for the chat's model. The gateway translates to whatever the provider speaks,
so the agent never needs a second format.

The body is built as a `GatewayCanonicalRequest` and encoded by `AnthropicMessagesCodec`, so keys
keep their order (tool schemas included) and the request is the same shape the gateway itself
decodes. The stream is read with `ServerSentEventParser`, `AnthropicMessagesStreamDecoder` and
`GatewayResponseAssembler`, the three types the gateway uses. `NativeModelClient` is that much and
no more.

A chat whose model is not a `gateway:` model, or whose gateway is off, has no `GatewayLaunch`. Its
send fails with `NativeAgentRunnerError.noGateway`, a sentence telling the owner to choose a gateway
model, and nothing is written, launched or requested.

## The loop

`NativeAgentLoop` is the turn, and takes no store, so it is tested on its own.

1. The owner's message (with the hand-off delta in front of it when the chat came from another
   agent, exactly as `docs/CHAT-SEGMENTS.md` describes) is appended to the conversation and
   recorded as a `native_prompt` row.
2. A request goes out. Text and thinking stream into the transcript as `.streamDelta` while they
   arrive, and each finished block is then stored as its own row, the way the other runners do.
3. If the reply holds tool calls, each is shown as a `tool_use` row, run (or asked about, below),
   and answered with a `tool_result` row. All results of one round go back in one user message.
4. That repeats until the model stops without a tool call, the round limit is reached, the owner
   presses Stop, or a request fails.

When several calls arrive in one reply and every one of them only reads (`read_file`, `glob`,
`grep`), they run at the same time. Otherwise they run in the order the model gave them.

The turn ends with a `result` row: usage summed over every round, cost from the price the runner
was given for the model, the number of rounds as `num_turns`, and `total_cost_usd`. A provider
error ends the turn as failed with the provider's own sentence as the result, including "prompt is
too long"; the history is never cut or summarised to make it fit. Reaching the round limit ends it
with `error_max_turns` and a sentence saying so.

Thinking blocks keep their signatures, including the `udgw:` wrapping the gateway puts on a
signature from another provider, and go back to the gateway unchanged.

## Stop

Stop cancels the turn's task. A request in flight is cancelled with it, a running `shell_exec` has
its whole process group terminated, and an open approval card is closed as stopped. Text that had
already streamed is kept as a row. A tool call that did not finish is recorded with a stopped
result, and any call that still has no result when the next request is built (after a crash, for
example) gets a synthetic "the owner stopped the turn" result, so the provider accepts the history.
The session moves to cancelled and the next message carries on the same conversation.

## Tools

The model sees the names on the left. The transcript shows each call under the Claude Code name on
the right, with Claude Code's input keys, so the existing per-tool rows and the inline diff work
unchanged. The model's own name and arguments are carried in the row under `nativeCall`, which is
what a rebuilt conversation sends back.

| Model tool | Arguments | Transcript row |
| --- | --- | --- |
| `read_file` | `path`, `offset?`, `limit?` | `Read` with `file_path`, `offset`, `limit` |
| `edit_file` | `path`, `old_string`, `new_string`, `replace_all?` | `Edit` with the same keys and `file_path` |
| `write_file` | `path`, `content` | `Write` with `file_path`, `content` |
| `delete_file` | `path` | `ApplyPatch` holding one file change of kind delete, with the removed text |
| `glob` | `pattern`, `path?` | `Glob` with `pattern`, `path` |
| `grep` | `pattern`, `path?`, `glob?`, `case_insensitive?`, `context?` | `Grep` with `pattern`, `path`, `glob`, `-i`, `-C` |
| `shell_exec` | `command`, `timeout_seconds?` | `Bash` with `command` and `timeout` in milliseconds |
| `mcp__uplinkdev__<name>` | the bridge tool's own schema | the same name, as any MCP call is shown |

Limits, each of which the model is told in the tool's description and sees a note about when it is
reached:

- `read_file` returns numbered lines, at most 2,000 lines and 256,000 bytes at a time, with any line
  longer than 2,000 characters cut. A binary file is reported by its size and not read.
- `edit_file` fails when `old_string` is empty, absent, the same as `new_string`, or present more
  than once without `replace_all`. The file's permissions are kept.
- `write_file` creates missing folders. `delete_file` removes one file, never a folder.
- `glob` matches the pattern against paths relative to `path` (`**/` is any number of folders, `*`
  part of one name, `{a,b}` either), leaves out what git ignores by listing with
  `git ls-files --cached --others --exclude-standard` when the worktree is a repository, and
  returns at most 1,000 paths, sorted.
- `grep` uses `rg` when it is on the path, otherwise `git grep`, otherwise a search in Swift with
  `NSRegularExpression`. It returns at most 1,000 lines and 64,000 bytes, as `path:line:text`.
- `shell_exec` runs `/bin/zsh -c` in the worktree with the environment the terminal gets (the
  workspace's `*_WORKSPACE_PATH`, `*_PORT` and the rest from `WorkspaceManager.environment`, and the
  profile's GitHub sign-in), with every variable `AgentAccountEnvironment.apply` strips taken out,
  so no provider key reaches the model's shell. Standard error is merged into the output. The
  timeout is 120 seconds unless the call asks for another, and never more than 600. Output beyond
  30,000 characters is cut. A non-zero exit is an error result that ends with its status.

Every path is resolved against the worktree and must stay inside it. A path with a `..` component
is refused, an absolute path is accepted only inside the worktree, and a symlink is followed only
when where it lands is still inside: `NativeWorktreeScope` resolves the deepest part of the path
that exists through `ContainedPath`, the same canonical containment check the setup copier and
local page access use, and refuses a dangling symlink outright. The refusal is a tool result the
model reads.

The workspace bridge: when the chat has one, the runner starts the bridge shim it names as a child
process, launched through `AgentLaunch` with `AgentAccountEnvironment.apply(launching: .native, ...)`
and the bridge's three variables, and speaks MCP to it over stdio (`initialize`,
`notifications/initialized`, `tools/list`, `tools/call`, one JSON-RPC message per line). Its tools
are offered as `mcp__uplinkdev__<name>` with their schemas passed through untouched. If the shim
cannot be started, the turn goes on without those tools; if it stops later, each call to it fails
with a sentence the model sees.

## Approvals

The chat's permission mode decides, with the app's own vocabulary. Read-only tools never ask.

| Mode | Edits and writes | `delete_file` | `shell_exec` | Bridge tools |
| --- | --- | --- | --- | --- |
| Bypass permissions | run | run | run | run |
| Accept edits | run | ask | ask | ask |
| Auto | ask | ask | ask | ask |
| Plan | refused | refused | refused | ask |

Auto has no risk classifier here, so the nearest honest thing is to ask for anything that changes
the worktree or runs a command. Plan refuses with a sentence the model sees, telling it to finish
the plan instead. An orchestrator's chat uses `OrchestratorToolGuard`'s mode and refusals, as every
runner does.

An ask is a `permissionAsk` event that the existing approval card shows with the tool's transcript
name and input, answered through `answer(requestID:decision:)`. Allow always for the session
answers the same call itself for the rest of the runner's life; allow always for the project is
recorded through `SessionGrants` as a grant, exactly as `ACPRunner` does, and answers later chats
too. A denied call returns a tool result with the owner's sentence, and the loop goes on.

## The system prompt

The default is about ten lines: who the agent is, to use the tools, read before editing, run the
project's checks, say what it did. It is `NativeSystemPrompt.defaultText`, and the owner's own text
replaces it when stored under the settings key `native.systemPrompt`. What is sent is exactly the
stored text, a blank line, and one generated line naming the working directory and the date.

Nothing else is ever added: no hidden reminders, no truncation, no rewording of the owner's
messages. The one text the app puts in front of a message is the hand-off delta when the chat came
from another agent (and an orchestrator's role, as for every agent), and each request's user text
is stored verbatim in the `native_prompt` row, so what the model was sent can always be read back.

The round limit is the settings key `native.maxRounds`, 200 unless the owner sets another, between
1 and 10,000.

## Prompt caching

Each request carries the standard three cache breakpoints, `cache_control: {"type": "ephemeral"}`
on the system block, on the last tool definition, and on the last block of the last user message.
That last one moves forward every round, so each round reads the previous round's prefix from the
cache. A provider that does not cache ignores them.

## Memory, resume and compaction

The conversation is rebuilt from the chat's stored rows, which are Claude-shaped: every row the
agent writes carries the conversation key (the segment's `agent_session_id`, `native-<uuid>`, made
on the first send), and only rows with that key are read back. So after a restart the next send
rebuilds the same conversation, and rows written by another agent in the same chat are never
mistaken for this one's; they arrive as the hand-off delta instead.

`/compact` is the one way history gets shorter, and only when the owner sends it. It runs a visible
turn asking the model for a summary, records it as a `native_compaction` row, and from then on the
conversation starts from that summary.

## What it never does

- It never sends a request anywhere but the embedded gateway.
- It never adds text to the system prompt or to a message that the owner cannot read back.
- It never cuts, drops or summarises history on its own.
- It never reads or writes outside the worktree through its file tools, and never hands the shell
  a provider's credentials.

`shell_exec` is a shell, and a shell is not confined: a command can read and write whatever the
owner's account can, exactly as the terminal pane can. The worktree is where it starts, not a wall.
What stands between the model and a command is the permission mode, which is why every mode but
Bypass asks before one runs. The file tools' containment check is likewise a check and not an
operating system sandbox: it stops a path the model wrote from leaving the worktree, and does not
defend against another process on this Mac swapping a directory for a link while a call is in
flight. `docs/ARCHITECTURE.md` says the same of every worktree here.
- It never runs a tool the permission mode says to ask about without the owner's answer.
