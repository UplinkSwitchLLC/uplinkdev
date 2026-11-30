# The UplinkDev Agent

**Tools added for fewer steps (design note).** Besides the file, search and shell tools, the agent
has `todo_write` (its own task list), `run_tests` and `diagnostics` (the project's tests and checks,
summarised rather than dumped), four git tools (`git_status`, `git_diff`, `git_log`, `git_commit`),
and, behind an owner switch that is off by default, `web_fetch` and `web_search`. All of it is Core,
in `Sources/Core/Agent/Native`: `NativeTodoTool`, `NativeProjectCommand` (finding the command),
`NativeCommandCapture` (running it), `NativeTestReport` and `NativeDiagnostic` (the parsers),
`NativeCheckTools`, `NativeGitStatus` and `NativeGitTools`, `NativeWebSwitch`,
`NativeWebSearchSetting`, `NativeWebAddress`, `NativeWebTransport`, `NativeHTMLText` and
`NativeWebTools`, with the schemas in `NativeToolSchemas`. The settings keys are `native.webTools`
(the switch) and `native.webSearch` (the provider), both saved only from
`Sources/UplinkDev/Views/Chrome/Settings/NativeWebToolsSection.swift`; a Brave Search key lives in the
Keychain under the gateway's service as `webSearch.brave`. The project file `.uplinkdev/settings.toml`
gains `scripts.test` and `scripts.check`. No bridge tool and no command line verb is added: these are
the built-in agent's own tools, not tools other agents call back in with.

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

When several calls arrive in one reply, `NativeToolSchedule` splits them into batches in the order
the model gave them. Reads (`read_file`, `glob`, `grep`, `git_status`, `git_diff`, `git_log`, and
`todo_write`, which touches no file) and edits or writes (`edit_file`, `write_file`) join one batch and run at the same time as long as no two of them touch the same
resolved path (a `glob`, `grep` or git read over a folder counts as touching everything inside it, and a
write inside it starts a new batch). `run_tests`, `diagnostics`, `git_commit`, `web_fetch` and
`web_search` run alone. `shell_exec`, `delete_file`, bridge and hub tools, a call whose
arguments are not JSON, a path the scope refuses, and any call the permission mode would ask about
or refuse each run alone, after everything before them has finished. Every call, in a batch or alone,
goes through the same `NativeToolPolicy` check, so concurrency never widens the permission mode.
Results go back to the model in the order it gave the calls, whatever order they finished in.

### The output limit

The output limit sent is the model's own, `GatewayLaunch.definition.maxOutputTokens`, when the
gateway knows it, and 8,192 when it does not. When the chat has an effort, its thinking budget
(`GatewayReasoning.budget(forEffort:)`) is fitted inside that limit with room left for the answer
(`NativeOutputBudget`); with no known limit the request is raised to the budget plus 4,096, as
before.

### Empty and cut off replies

`NativeReplyShape` reads every reply before anything is recorded:

- an empty reply (no text and no tool call, which from a reasoning model usually means the thinking
  used the whole budget),
- a reply stopped at the output limit with text and no tool call,
- a reply stopped at the output limit holding a tool call, which is taken to be cut off and is
  never run.

Each is asked again once, with the output limit raised to the model's maximum, or, when the limit
is already the maximum or the maximum is not known, with the thinking budget halved so the answer
has more room (with no thinking budget and no known maximum there is nothing to raise). The chat
shows one line saying what happened and what is
being sent next. The discarded reply is not recorded and its tokens are still counted. If the second
reply has the same trouble, or nothing could be raised, the turn ends as failed with a sentence
saying so; a cut off text reply is kept as far as it got.

### How full the window is

When the usage the provider reports for a round reaches 80 per cent of
`GatewayLaunch.definition.contextWindow`, the chat shows one line, once per turn, saying how full the
window is and that `/compact` will summarise it. Nothing is ever cut, dropped or summarised on its
own. When the provider says the prompt is too long (`NativeContextGauge.isOverflow`), the turn ends
with the provider's sentence followed by the same advice.

### Notices in the chat

Everything the agent adapts on its own is shown as a `notice` row holding a `NativeNotice`
(`type: native_notice`, a subject of `servers`, `retry` or `context`, and the sentence), drawn by
`NativeNoticeRowView`. A notice row carries no conversation key, so it is never sent to the model.

The turn ends with a `result` row: usage summed over every round, cost from the price the runner
was given for the model, the number of rounds as `num_turns`, and `total_cost_usd`. A provider
error ends the turn as failed with the provider's own sentence as the result, including "prompt is
too long"; the history is never cut or summarised to make it fit. When the gateway names the route
that answered (`x-uplinkdev-upstream`), the sentence says which provider, status and model it was,
as in "The provider orca answered 500 for claude-sonnet-5-5: Upstream service unavailable.", or
"stopped mid-answer" when the answer had begun; a refusal from the gateway itself, such as an
unknown alias or a spent budget, keeps the gateway's own sentence (`NativeModelFailure`). Reaching the round limit ends it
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
| `todo_write` | `todos` (each `content`, `status` of `pending`, `in_progress` or `done`, `active_form?`) | `TodoWrite` with `todos`, `done` written as `completed` |
| `run_tests` | `filter?`, `timeout_seconds?` | `Bash` with the test command it runs, a `description` naming where it came from, and `timeout` |
| `diagnostics` | `timeout_seconds?` | `Bash` with the check commands, joined by `; `, and a `description` |
| `git_status` | none | `Bash` with `git status` |
| `git_diff` | `staged?`, `paths?` | `Bash` with the `git diff` command line it runs |
| `git_log` | `count?`, `paths?` | `Bash` with the `git log` command line it runs |
| `git_commit` | `message`, `paths?` | `Bash` with `git add ... && git commit -m ...` |
| `web_fetch` | `url` | `WebFetch` with `url` (offered only with the web switch on) |
| `web_search` | `query`, `count?` | `WebSearch` with `query` (offered only with the switch on and a provider set) |
| `mcp__uplinkdev__<name>` | the bridge tool's own schema | the same name, as any MCP call is shown |

Limits, each of which the model is told in the tool's description and sees a note about when it is
reached. The figures below are the standard ones, used for a window of 256,000 tokens or more and when
the window is not known. For a smaller window `NativeToolLimits.fitting(contextWindow:)` scales them
down (a read to the window in bytes, about a quarter of it in tokens; grep and shell output to a
quarter of that), and the descriptions sent say the limits actually in force: a 32,000 token model
reads 500 lines and 32,000 bytes at a time, lists 250 paths, and sees 200 grep lines in 8,000 bytes
and 8,000 characters of shell output.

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

- `todo_write` keeps at most 50 items, each cut at 500 characters, and answers with the list as the
  model should now read it. It is held in the conversation and nowhere else: the call and its answer
  are rows like any other, so a rebuilt conversation has the list and nothing is stored beside it.
- `run_tests` runs `scripts.test` from the project's settings files when one is set (the
  usual layering: home files, then `.uplinkdev/settings.toml`, then `settings.local.toml`, the last
  one that sets it wins), and otherwise the first of: `swift test` for `Package.swift`; the
  lockfile's package manager (`pnpm`, `yarn`, `bun`, else `npm`) with `test` when `package.json` has
  a `scripts.test` that is not npm's placeholder; `cargo test`; `go test -v ./...`; `pytest` for
  `pytest.ini`, `pyproject.toml`, `setup.cfg` or `tox.ini` (through `uv run` or `poetry run` when
  their lockfile is there, else `python3 -m pytest`); `make test` when the Makefile has a `test`
  target. `filter` is quoted and handed to the runner's own option (`--filter`, `-run`, `-k`, `--`).
  It runs exactly as `shell_exec` does, same shell, same stripped environment, and it is trusted
  exactly as much: the worktree's settings files are files the agent can write, so a test or check
  command is treated as a shell command the agent chose. That is why both tools are in the shell's
  permission class and the approval card shows the command that will run. The time limit is 600
  seconds unless the call asks for another, never more than 1,800. The output is kept (up to 4 MB, then
  the last 400 lines) and read by `NativeTestReport` for Swift Testing, XCTest, Jest, Vitest, cargo,
  go and pytest; what comes back is the verdict, the passed and failed counts, at most 30 failing
  tests each with its first error line (cut at 300 characters), and, when it failed or nothing could
  be read, the last 40 lines (at most 6,000 characters).
- `diagnostics` runs `scripts.check` when set, otherwise `swift build`; or `tsc --noEmit --pretty false`
  and `eslint -f json .` through the package manager's runner when there is a `tsconfig.json` or an
  ESLint configuration; or `cargo check --message-format=short`; or `go vet ./...`. It has the same
  time limit, environment and process as `run_tests`. Each command's output is parsed by
  `NativeDiagnostic` into `file:line:column: severity[code]: message` rows, paths relative to the
  worktree, duplicates dropped, errors first, at most 200 rows and 400 characters a message. A command
  that failed with nothing readable shows its tail instead.
- `git_status`, `git_diff` and `git_log` run git with `core.fsmonitor=false`, and the last two with
  `--no-ext-diff --no-textconv`. What git can still start on its own is a clean or smudge filter
  (Git LFS is the usual one), and a filter is named in git's configuration: the owner's global file,
  or the repository's `.git/config`, which the file tools refuse to write (below). So a filter the
  agent planted needs `shell_exec`, which asks, and the ones that run are the owner's. `git_status` lists at most 200 entries of each kind. `git_diff` returns at most 60,000
  characters. `git_log` lists 20 commits unless asked for more, at most 100. Every path given must be
  inside the worktree.
- `git_commit` stages the paths given, or everything with `git add -A`, and commits with the message.
  It refuses an empty message (and one longer than 10,000 characters), and says so when nothing is
  staged. It never pushes, never amends, never passes `--no-verify` and never rewrites history; the
  repository's hooks run, with the same stripped environment as the shell, and a commit may take 600
  seconds. In Bypass permissions a commit with hooks runs unasked, as every tool does in that mode.
- `web_fetch` takes http and https only, with no user name or password in the address, and GET only.
  The host is resolved first, and the call is refused when any address it resolves to is not public:
  loopback, private ranges (10/8, 172.16/12, 192.168/16, 100.64/10, fc00::/7), link-local (which
  holds the 169.254.169.254 metadata address), multicast, the documentation and benchmark ranges, and
  IPv6 forms that carry such an IPv4 address. Redirects are not followed by the transport: each
  `Location` is resolved and checked again, at most 5 times. A response is read up to 2,000,000 bytes
  and 30 seconds; only text, JSON and XML are read; HTML is turned into plain text by `NativeHTMLText`
  (scripts, styles and the head dropped, block elements on their own lines) and cut at 60,000
  characters. The answer names the address, status and title, and the text is fenced with
  `BridgeUntrustedText.wrap`. No cookies, cache, stored credentials or system proxy are used. The
  name is checked as this Mac resolves it just before the request, and the connection is checked
  again afterwards: the transport reads the address it actually connected to from the task's metrics,
  and when that address is not public (a name that answered differently a moment later, which is DNS
  rebinding) nothing that came back is shown and the call is refused. The request itself has then
  already been sent, so a GET did reach that address; what it answered never reaches the model.
- `web_search` asks Brave Search (`X-Subscription-Token` with the owner's key) or the owner's SearXNG
  (`/search?format=json`), 8 results unless asked for more, at most 20, each as title, address and a
  snippet cut at 500 characters, fenced as untrusted. The provider's own address is the owner's choice,
  so a SearXNG on this Mac or the local network is allowed; the private address check is for
  `web_fetch`.

Every path is resolved against the worktree and must stay inside it. A path with a `..` component
is refused, an absolute path is accepted only inside the worktree, and a symlink is followed only
when where it lands is still inside: `NativeWorktreeScope` resolves the deepest part of the path
that exists through `ContainedPath`, the same canonical containment check the setup copier and
local page access use, and refuses a dangling symlink outright. `edit_file`, `write_file` and
`delete_file` also refuse any path with a `.git` component, so the file tools cannot plant a hook or
change the repository's configuration that the git tools would then run. The refusal is a tool result
the model reads.

The workspace bridge: when the chat has one, the runner starts the bridge shim it names as a child
process, launched through `AgentLaunch` with `AgentAccountEnvironment.apply(launching: .native, ...)`
and the bridge's three variables, and speaks MCP to it over stdio (`initialize`,
`notifications/initialized`, `tools/list`, `tools/call`, one JSON-RPC message per line). Its tools
are offered as `mcp__uplinkdev__<name>` with their schemas passed through untouched. If it stops
later, each call to it fails with a sentence the model sees.

The owner's MCP hub servers (`MCPInjection.native`) are offered the same way as
`mcp__<server>__<tool>`, over stdio or HTTP.

### Connecting, and not waiting on a dead server

`NativeMCPServers` holds the bridge and every hub server. All of them are started at once, the moment
the runner is made, not one after another inside the first send. Each turn takes a snapshot before
its first request and waits only for servers still starting, and only until
`NativeMCPClient.connectDeadline` (12 seconds) after they began; that deadline is apart from the
120 second watchdog on every call (`NativeMCPClient.requestTimeout`). Then:

- a server that answered has its tools offered for the whole turn;
- a server still starting keeps starting in the background and its tools are offered from the next
  message, never in the middle of a turn, so the tool definitions (and the prompt cache over them)
  stay the same for every round of a turn;
- a server that failed is started again at the beginning of the next message.

The chat shows one line naming every server that is not available and why, for example "Not
available for this message: notes (still starting; its tools join from the next message)". The same
line is not repeated while nothing changes. Nothing about it is added to the model's prompt.

## Approvals

The chat's permission mode decides, with the app's own vocabulary. Read-only tools never ask.

| Mode | Edits, writes and `git_commit` | `delete_file` | `shell_exec`, `run_tests`, `diagnostics` | `web_fetch`, `web_search` | Bridge tools |
| --- | --- | --- | --- | --- | --- |
| Bypass permissions | run | run | run | run | run |
| Accept edits | run (`git_commit` asks when a hook would run) | ask | ask | ask | ask |
| Auto | ask | ask | ask | ask | ask |
| Plan | refused | refused | refused | ask | ask |

`todo_write`, `git_status`, `git_diff` and `git_log` never ask, like the other read-only tools.
`todo_write` runs in plan mode too: it changes no file, only the list the model keeps in the
conversation, which is part of planning.
`git_commit` is an edit, but a commit runs the repository's hooks, and a hook is a program; so
before running one unasked in Accept edits, `NativeToolbox.verdict(for:mode:)` asks git where the
hooks are (`rev-parse --git-path hooks`, which honours `core.hooksPath`) and asks the owner instead
when an executable `pre-commit`, `prepare-commit-msg`, `commit-msg` or `post-commit` is there.
The web tools reach off the machine, so they follow the mode in every case, plan mode included, where
they ask as the bridge tools do. A project grant for `WebFetch` is recorded with the rule
`domain:<host>`.

Auto has no risk classifier here, so the nearest honest thing is to ask for anything that changes
the worktree or runs a command. Plan refuses with a sentence the model sees, telling it to finish
the plan instead. An orchestrator's chat uses `OrchestratorToolGuard`'s mode and refusals, as every
runner does.

An ask is a `permissionAsk` event that the existing approval card shows with the tool's transcript
name and input, answered through `answer(requestID:decision:)`. Allow always for the session
answers the same call itself for the rest of the runner's life; allow always for the project is
recorded through `SessionGrants` as a grant, exactly as `ACPRunner` does, and answers later chats
too. A denied call returns a tool result with the owner's sentence, and the loop goes on.

## The web switch

`web_fetch` and `web_search` exist only when the owner turns them on, in Settings, Agents, Gateway,
the section **UplinkDev Agent on the web** below the UplinkDev Agent's own. `NativeWebSwitch` holds
it under the settings key `native.webTools`, off when the key is absent, and `NativeWebSearchSetting`
holds the provider under `native.webSearch`: none, Brave Search, or a SearXNG address (http or https,
no credentials in it). The Brave key is written to the Keychain through `GatewaySecrets`, the way
gateway provider keys are, under the reference `webSearch.brave`, and never into a setting. With the
switch off, `NativeWebTools.load` returns nothing, neither tool is in the request's tool list, and a
call by either name is answered as an unknown tool. With it on and no provider (or Brave chosen with
no key saved), only `web_fetch` is offered. The runner reads the switch when it builds a turn, so a
change applies from the next message.

`Tools/house-rules.sh` holds both keys to that one view: saving or naming either type's key, or
writing either key's literal, anywhere else under `Sources` fails the lint. The bridge writes no
settings at all, and the reach suite (`OrchestratorUnaskedReachTests`) calls every bridge tool with
values naming both keys, and plants both keys in every settings file an agent can write, and checks
that the switch and the provider are still unset afterwards.

The section is photographed offscreen, switch off and on with each provider, light and dark, by the
debug build's `--native-web-probe <dir>` (`Sources/UplinkDev/Design/NativeWebToolsProbe.swift`); the
pictures are `docs/previews/native-web-*.png`. An offscreen switch is drawn as in an inactive window,
so the on state shows untinted.

## The system prompt

The default is about ten lines: who the agent is, to use the tools, read before editing, run the
project's checks, say what it did. It is `NativeSystemPrompt.defaultText`.

Each model family has a variant of its own, resolved by `NativeSystemPrompt.resolved(model:owner:variants:)`
from the model's name (`family(forModel:)`: Claude, GPT, Gemini, DeepSeek, Qwen, GLM, Kimi, Mistral,
Llama, Grok, or any other). The default variant of every family is the default text; for DeepSeek,
Qwen, Mistral and Llama, families known to write tool calls out as text, it has one more line:
"Make every tool call through the tool call field of your reply. A call written out as text is not
run." The owner edits any family's variant in Settings, beside the system prompt, and it is stored as
JSON (family to text) under `native.systemPromptVariants`. The owner's own text under
`native.systemPrompt` overrides every variant.

What is sent is exactly the resolved text, a blank line, and one generated line naming the working
directory and the date.

Nothing else is ever added: no hidden reminders, no truncation, no rewording of the owner's
messages. The one text the app puts in front of a message is the hand-off delta when the chat came
from another agent (and an orchestrator's role, as for every agent), and each request's user text
is stored verbatim in the `native_prompt` row, so what the model was sent can always be read back.

The round limit is the settings key `native.maxRounds`, 200 unless the owner sets another, between
1 and 10,000.

## Settings

| Key | What it holds |
| --- | --- |
| `native.systemPrompt` | The owner's system prompt, sent to every model. Absent means the family variants apply. |
| `native.systemPromptVariants` | JSON object of family (`claude`, `gpt`, `gemini`, `deepseek`, `qwen`, `glm`, `kimi`, `mistral`, `llama`, `grok`, `other`) to the variant text. A family that is absent uses its default variant. |
| `native.maxRounds` | The round limit of a turn. |

The output limit and the context window are not settings of the agent: they come from the gateway's
model definition (`contextWindow`, `maxOutputTokens`), filled by the owner or by provider discovery.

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
- It never reaches the web unless the owner turned the web switch on, and `web_fetch` never reaches
  this Mac, a private network or a metadata address.
- Its git tools never push, amend or rewrite history.

`shell_exec` is a shell, and a shell is not confined: a command can read and write whatever the
owner's account can, exactly as the terminal pane can. The worktree is where it starts, not a wall.
What stands between the model and a command is the permission mode, which is why every mode but
Bypass asks before one runs. The file tools' containment check is likewise a check and not an
operating system sandbox: it stops a path the model wrote from leaving the worktree, and does not
defend against another process on this Mac swapping a directory for a link while a call is in
flight. `docs/ARCHITECTURE.md` says the same of every worktree here.
- It never runs a tool the permission mode says to ask about without the owner's answer.
