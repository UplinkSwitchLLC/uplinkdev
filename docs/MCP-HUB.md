# The MCP server hub

The owner lists MCP servers once, in Settings, Agents, MCP Servers, and every chat any harness runs is
handed them when its process starts, next to UplinkDev's own bridge (`docs/BRIDGE.md`). Nothing in an
agent's own configuration is edited: each harness is given the servers for this launch only, through
the same per-launch route the bridge already takes.

The code is in `Sources/Core/MCP/`; the settings page is `MCPSettingsView`, `MCPServerEditor` and
`MCPImportSheet` under `Sources/UplinkDev/Views/Chrome/Settings/`, over `State/MCPHubModel.swift`.

## What a server is

`MCPServerDefinition`, with a typed `MCPServerID`:

| Field | Meaning |
| --- | --- |
| `name` | The name the harness sees, so tools reach the model as `mcp__<name>__<tool>`. Letters, digits, `-` and `_` only; unique, where two names that differ only in case or in `-` against `_` count as one (Pi rejects those); never `uplinkdev-workspace-bridge`, `uplinkdev`, or anything starting `uplinkdev-` or `uplinkdev_`, which are the bridge's and the owner's own registration names. |
| `transport` | `stdio(command, arguments, environment)`, `http(url, headers)` (streamable HTTP) or `sse(url, headers)` (the legacy transport). |
| `isEnabled` | The global switch: on, every workspace uses it unless it says otherwise. |

`MCPHubWording.problems(with:)` and `MCPHub.problems(with:)` give the validation as sentences; Save waits
until there are none, and a stored server that has a problem anyway is never handed to an agent.

Settings, MCP Servers, **Browse Catalogue…** adds a well-known server in one step, filling in only
its inputs; see [CATALOGUE.md](CATALOGUE.md).

## Settings keys

| Key | Holds |
| --- | --- |
| `mcp.servers` | `MCPHub`, the list, as JSON. Absent when the list is empty. |
| `mcp.workspace.<workspace id>` | `MCPWorkspaceSelection`: `switchedOff`, the ids used everywhere but not here, and `switchedOn`, the ids off everywhere but used here. Absent when the workspace follows the global switches. |

`MCPHub.servers(for:in:)` resolves a workspace's servers, and `MCPHub.launches(for:in:secrets:)` turns
them into `MCPServerLaunch` values with every secret read. A chat with no workspace (an ask chat) gets
the globally enabled servers. The per-workspace switches are in the workspace's menu in the sidebar
(and on Home), under MCP Servers.

`TranscriptModel.buildRunner` reads the list when it builds a runner and passes it to every runner's
initialiser as `mcpServers`. `AgentRunnerFingerprint` carries the list, so a change to a chat's servers
rebuilds its runner at the next message.

## Secrets

A value written `keychain:<reference>` is a keychain reference. It is stored in the settings as that
literal string and read from the `UplinkDev Gateway` service (`GatewaySecrets.keychain()`) only when a
runner is built. MCP references are `mcp.<server id>.env.<NAME>` and `mcp.<server id>.header.<Name>`. A
reference the keychain lacks leaves that one value out rather than sending it empty. Deleting a server
deletes its references.

No harness is given a secret in a file. Each is given it in the child's environment under a generated
variable, `UPLINKDEV_MCP_SECRET_<n>`, numbered in the order the servers are listed, and whatever the
harness reads refers to the variable:

- Claude Code expands `${VAR}` in an `--mcp-config` file (`expandVars` is on for that scope in 2.1.332),
  so the file holds `${UPLINKDEV_MCP_SECRET_1}`.
- Pi expands `${VAR}` in `env` and `headers`, so the generated extension holds the same.
- Codex reads a header from a variable with `env_http_headers`, and passes a stdio variable through by
  name with `env_vars`, so a secret stdio variable is set under its own name in Codex's environment.
  Codex's default shell policy keeps any variable containing `KEY`, `SECRET` or `TOKEN` out of the
  commands it runs.
- ACP agents and the built-in agent are given values over stdin and in-process, which no file sees.

## Importing what the owner already has

"Import from..." lists every server `MCPServerImport.candidates(home:projects:)` finds, with a checkbox
each; nothing is imported until the owner chooses. It reads, and only reads:

| Source | What is read |
| --- | --- |
| `~/.claude.json` | top-level `mcpServers`, and `projects.<path>.mcpServers` for every project |
| `<project>/.mcp.json` | `mcpServers`, for every project in the sidebar |
| `~/.codex/config.toml` | the `[mcp_servers.<name>]` tables: `command`, `args`, `env`, `url`, `http_headers`, `enabled`. The file goes through the app's own `TOML` reader; when that refuses the file, only the `mcp_servers` sections are cut out and read on their own. |
| `~/.pi/agent/mcp.json` | `mcpServers`, Claude's shape |
| `~/.config/kilo/kilo.jsonc`, `~/.config/opencode/opencode.json` | `mcp`: `local` with a `command` array and `environment`, `remote` with `url` and `headers`. `//` and `/* */` comments and trailing commas are stripped first. |

A value that looks like a secret, meaning a header named `Authorization` or any environment variable or
header whose name contains `KEY`, `TOKEN` or `SECRET`, is moved into the keychain on import and replaced
by its reference. A name already in the list is offered unticked and, if ticked, imported as `<name>-2`.
No value read is ever printed or logged. Values that are references to the owner's own environment
(`${GITHUB_TOKEN}`, `{env:X}`) are imported as written.

## What each harness is given

| Harness | stdio | HTTP | SSE | How |
| --- | --- | --- | --- | --- |
| Claude Code, Cursor | yes | yes | yes | One `--mcp-config` file holding the bridge and the hub, `{"mcpServers": {name: {command, args, env} or {type, url, headers}}}`, mode 0600, written over the bridge's own `<session>.mcp.json` in the bridge's 0700 directory (or the agent scratch directory when there is no bridge) and removed with it. The bridge entry is byte for byte what `BridgeRegistration.claudeConfig` writes. |
| Codex | yes | yes | no | `-c mcp_servers.<name>.command/args/env/env_vars` and `-c mcp_servers.<name>.url/http_headers/env_http_headers`, after the bridge's own overrides. Codex 0.172 connects to stdio and streamable HTTP only. A stdio server whose secret variable starts with a prefix `AgentAccountEnvironment` strips (`OPENAI`, `ANTHROPIC` and so on), or clashes with another server's variable of the same name, is left out, because `env_vars` cannot rename. |
| ACP agents (Grok, Antigravity, Kilo, OpenCode, custom) | yes | if advertised | if advertised | The `mcpServers` array of `session/new` and `session/resume`, bridge first: `{name, command, args, env: [{name, value}]}`, and `{type, name, url, headers: [{name, value}]}` only when `initialize` advertised `agentCapabilities.mcpCapabilities.http` or `.sse` (`ACPAgentCapabilities.takesHTTPServers`, `takesSSEServers`). Kilo 7.8.32 advertises both. |
| Pi | yes | yes | no | One generated extension per session, `PiSessionExtension`, loaded with `-e`: `pi.registerProvider` when the chat is routed through the gateway, then `pi.registerMcpServer` for the workspace bridge (with `exposure: "direct"`, its variables by `${...}`) and for every hub server. Pi 1.6.1 rejects the legacy SSE transport. Written mode 0600 in the agent scratch directory. |
| UplinkDev Agent | yes | yes | no | Connects to each stdio server with `NativeMCPClient` exactly as it does to the bridge shim, and to each HTTP server with `MCPHTTPClient`, a minimal streamable HTTP client (POST JSON-RPC, `Accept: application/json, text/event-stream`, a JSON or an event-stream reply, `Mcp-Session-Id` kept). Tools are offered as `mcp__<name>__<tool>`, any character a model refuses replaced by `_`, and a name over 64 characters left out. In plan mode they are refused like any tool that may change something. |

What a harness leaves out is listed in `MCPInjection`'s results as `skipped`; Settings shows the
predictable part of it under each server (`MCPHarness.predictedSkips(for:)`), and the runners log the
rest. Codex merges a `-c` override into a server of the same name in the owner's own
`~/.codex/config.toml` leaf by leaf (`docs/BRIDGE.md` section 6), so a hub server imported from Codex
under its own name is the same server twice; that is harmless while the two agree.

## Test

The editor's Test button calls `MCPServerProbe.test`, which starts the server the way the built-in agent
would (or posts to it), sends `initialize` and `tools/list`, and answers with the number of tools or the
reason it could not. An SSE server is not tested; the agent that uses it reports its own failure.
