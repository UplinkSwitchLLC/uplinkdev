# The uplinkdev command

`uplinkdev` drives the running UplinkDev from a shell, a script or another agent's terminal, as its
owner: list projects and workspaces, start one, send its agent a message, wait until it is at rest,
read the chat, read the diff, archive it, use the overnight queue and the review loop. Every command
is a call to one of the bridge tools in `docs/BRIDGE.md`, so the command line can do exactly what the
owner's own MCP registration can do and nothing more.

The code is `Sources/Core/CommandLine/` and the tests are `Tests/CoreTests/UplinkCommandTests.swift`.
The app's half is `Sources/UplinkDev/State/AppModel+CommandLineTool.swift`, a section in Settings,
Command Line, and **Install Command Line Tool…** in the UplinkDev menu.

## Installing it

It is not a second program. It is the `bridge` executable inside the app, started under the name
`uplinkdev` (or with `cli` as its first argument), so it always speaks the same protocol as the app
it came with. Installing makes a symbolic link:

- **Install Command Line Tool…** in the UplinkDev menu, or **Install** in Settings, Command Line,
  links `~/.local/bin/uplinkdev` to this copy's bridge. The dev copy installs `uplinkdev-dev`.
- From a shell: `/Applications/UplinkDev.app/Contents/MacOS/bridge cli install`, with
  `--directory <dir>` for somewhere other than `~/.local/bin`.

`install` takes no `--app`: it links the copy it runs from. An existing link to another copy's bridge
(a `bridge` inside an `.app`) is replaced. A file of anybody else's at that name, or a
link to anything that is not a bridge, is left alone and the install says so. When the directory is
not on `PATH`, the answer says that too.

## Which copy it talks to

In order:

1. `UD_BRIDGE_SOCKET` and `UD_BRIDGE_TOKEN` in the environment, with `UD_BRIDGE_ROLE`, as a shim
   is started. This is for testing and for tools that already hold a session token.
2. `--app dev`, `--app primary` or `--app <bundle id>`, which picks that copy's database directory.
3. `UD_DB_PATH` in the environment.
4. The app the executable is inside, read from its `Info.plist`: its bundle id, and the
   `UD_DB_PATH` in its `LSEnvironment`, which is how the dev copy's command reaches the dev copy.
5. The primary copy, `com.uplinkswitch.uplinkdev`.

From the database path it takes the owner's token in `bridge-owner-token` beside it, read and never
written (a missing file is reported, not created), and the socket the app listens on, derived the
way `BridgeServer` derives it, in the user's temporary directory as macOS defines it for the account
(`confstr(_CS_DARWIN_USER_TEMP_DIR)`), which is the `TMPDIR` LaunchServices gives the app; a `TMPDIR`
changed in a shell does not move it. `UD_BRIDGE_SOCKET` is only read together with `UD_BRIDGE_TOKEN`, so
the owner's token is never sent to a socket named by the environment.

## Commands

| Command | Tool | Unnamed arguments |
| --- | --- | --- |
| `status` | `whoami` | |
| `profiles` | `profile_list` | |
| `projects` | `project_list` | |
| `ls` | `workspace_list` | |
| `show` | `workspace_status` | workspace |
| `start` | `workspace_start` | prompt |
| `say` | `workspace_say` | workspace, message |
| `chats` | `chat_list` | workspace |
| `read` | `chat_read` | workspace, chat |
| `search` | `transcript_search` | query |
| `diff` | `workspace_diff` | workspace |
| `comment` | `workspace_comment` | workspace, text |
| `rename` | `workspace_rename` | workspace, name |
| `run` | `workspace_run` | workspace, command |
| `archive` | `workspace_archive` | id |
| `cleanup` | `workspace_cleanup` | |
| `merge` | `workspace_merge` | workspace |
| `ports` | `workspace_ports` | workspace (or `--all`) |
| `diagnostics memory` | `diagnostics_memory` | none (`--top`) |
| `catalogue list`, `catalogue add` | `catalogue_list`, `catalogue_add` | none (`--category`, `--kind`, `--search`); id (`--input name=value`, repeated) |
| `queue list`, `queue add`, `queue cancel` | `queue_list`, `queue_add`, `queue_cancel` | none; prompt; task |
| `review start`, `review status`, `review stop` | `review_start`, `review_status`, `review_stop` | workspace; review; review |
| `ref list`, `ref add`, `ref rm`, `ref find` | `reference_list`, `reference_add`, `reference_remove`, `reference_find` | workspace; workspace, reference; workspace, reference; reference |
| `auto list`, `auto runs`, `auto add`, `auto rm`, `auto run` | `automation_list`, `automation_runs`, `automation_create`, `automation_delete`, `automation_run_now` | none; automation; none (named arguments); automation; automation |
| `auto enable`, `auto disable` | `automation_update` with `enabled` true or false | automation |
| `decide list`, `decide show`, `decide` | `decision_list`, `decision_list`, `decision_answer` | none; decision; decision, option (`--text` for words) |
| `wait` | `workspace_status`, repeatedly | workspace |
| `tools` | `tools/list` | |
| `call <tool>` | any tool | |

Every other argument is named, `--name value` or `--name=value`, with dashes or underscores. The
command fetches the tool's input schema first and gives each value the type it asks for: a number, a
boolean (a flag alone means true), a list (commas, or the option repeated, or a JSON array) or an
object (JSON, or a plain string when the object has exactly one text field, so `--verify "npm test"`
fills `verify.command`). A name the tool does not take is refused with the names it does. `call` also takes a
whole JSON object as its arguments.

Words after the named ones fill the command's unnamed arguments in order, and the last of them takes
the rest of the line, so `uplinkdev say tidy-fjord run the tests again` sends "run the tests again".
`--` makes everything after it literal.

```sh
uplinkdev ls --project uplinkdev
uplinkdev start --project uplinkdev --agent codex fix the flaky LoginShellProbe test
uplinkdev say tidy-fjord run the tests again --notify-when-done
uplinkdev wait tidy-fjord --timeout 1800 && uplinkdev read --json tidy-fjord <chat id>
uplinkdev queue add --project relayswitch --verify "npm test" bump the dependencies
uplinkdev ref add tidy-fjord https://gitlab.com/group/project/-/merge_requests/12
uplinkdev ref find KAN-641
uplinkdev decide list && uplinkdev decide 3f2a9c 2
uplinkdev catalogue add obsidian --input vault=~/Documents/Notes
uplinkdev call workspace_list '{"include_archived": true}'
```

## Waiting

`wait <workspace>` reads `workspace_status` every two seconds (`--interval`) until the workspace is
at rest twice in a row: setup finished, no chat running, no message queued for any chat. It stops at
once, with exit status 3, when a chat waits on the owner for a permission prompt, a question or an open
decision (`docs/DECISIONS.md`), and says what it asks. It gives up after 30 minutes (`--timeout`) with status 4, having read the workspace at least twice. A chat that ended in
failure gives status 1. Two readings rather than one, because a message that has just been delivered
leaves its chat idle for a moment before the turn starts. The decision is `UplinkCommandWait.verdict`.

## Output and exit status

By default it prints the tool's answer as the tool wrote it, including the untrusted content markers
around anything read from another workspace, because the reader may be an agent. `--json` prints only
the JSON inside them. An image in an answer is left out and counted on standard error.

| Status | Means |
| --- | --- |
| 0 | done |
| 1 | the tool answered with an error, or a waited chat failed |
| 2 | usage: an unknown command, option, tool or argument |
| 3 | waiting on the owner |
| 4 | timed out |
| 69 | UplinkDev is not running |
| 70 | refused: no token, or the token or the caller was refused |

## What it cannot do, on purpose

- **It is the owner's, and it is refused under an agent.** The handshake refuses the owner's token
  when the caller, or any process it descends from, is working inside a live workspace
  (`BridgeOwnerPlacement`, `ProcessAncestry`). An agent in a workspace keeps to the bridge its own
  chat was given, with its own role and limits.
- **It has no terminal access.** The owner's tools do not type into terminals, and neither does
  this. It talks to chats, which have a transcript and a permission model, rather than to a screen.
- **It goes nowhere but this Mac.** It speaks to a unix socket in the user's temporary directory;
  there is no listener on a network port and nothing to pair.
