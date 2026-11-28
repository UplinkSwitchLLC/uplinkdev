# Launch presets and Quick Launch

A launch preset is a named way of starting work: which agent, which model, how hard it thinks, how
much it may do without asking, and now also which account, which MCP servers, which skills, which base
branch and how many worktrees at once. Quick Launch is the keyboard way to start one: `⇧⌘N`, a few
letters, a prompt, Return, and that many worktrees exist.

There is one kind of preset. The model presets the composer already had were widened rather than joined
by a second list, so the composer's preset menu, "Save as Preset…", the default for new sessions and
Quick Launch all read the same list, `ModelPresetList` under the settings key `defaults.modelPresets`.
Settings shows it as **Launch Presets** (the tab id is still `presets`, so nothing stored moved).

The code is `Sources/Core/Agent/ModelPreset*.swift`, `LaunchPlan.swift`, `LaunchFacts*.swift`,
`LaunchSkills.swift`, `LaunchRecency.swift`, `LaunchWording.swift`, and in `Sources/Core/Presentation/`
`QuickLaunchLine.swift`, `QuickLaunchFooter.swift`, `LaunchPresetSummary.swift`, `SearchPanelLaunch.swift`.
The app's half is `State/AppModel+QuickLaunch.swift`, the palette's `SearchPanelModel`, and
`ModelPresetEditor`.

## What a preset holds, and where each part takes effect

| Field | Stored as | Takes effect |
| --- | --- | --- |
| `name` | string | The list, the palette, the composer menu. |
| `backend` | `AgentKind` | The harness: Claude Code, Codex, Pi, Kilo, OpenCode, Grok, Antigravity, the built-in agent, or a custom ACP agent. |
| `model` | string | A harness model, `gateway:<name>` for the embedded gateway, or `<agentID>::<model>` for a custom agent. |
| `effort` | string | Settled on a level the model takes (`DefaultBackend.effort`). |
| `outputStyle` | string | Claude Code only. |
| `permissionMode` | `PermissionMode` | Shown as **Approval policy**, in the harness's own words. It is the launch's approval policy; there is no second field. |
| `account` | `{"kind":"pool"}` or `{"kind":"named","id":"…"}`, absent for none | Claude Code only. Recorded on the new chat (`sessions.account_id`) as it is created. |
| `mcpServers` | list of `MCPServerID`, absent for the default | Written as each new workspace's `mcp.workspace.<id>` before it starts. |
| `skills` | list of names, absent for none | A visible line at the head of the first prompt. |
| `baseBranch` | string, absent for the project's default | The branch each worktree is cut from. |
| `count` | 1 to 8, absent for 1 | How many worktrees one launch starts. |

Every new field is optional and left out of the JSON when unset, so a list written before them loads
unchanged and is written back with the same keys and values (`LaunchPresetTests`).

### Account

Nothing new holds an account. A project's choice is still the project's (`repo_agent_accounts`), and a
chat's account is still recorded on the chat. A preset only says what to record on the chats it starts:

- **The project's account** (unset): nothing is recorded; the chat resolves as any new chat does.
- **Let the account pool pick**: nothing is recorded, and the pool picks on the first send as it does
  for any new chat (`docs/ACCOUNT-POOL.md`). The launcher notes when the pool has fewer than two
  members or does not pick by itself.
- **A named account**: recorded on the new chat, which the pool then keeps (`ClaudeAccountPool.placement`,
  `.keeps`). This holds only while the account is a pool member and the project has no account of its
  own; otherwise nothing is recorded and the launcher says why, because a recorded account outside
  those conditions would be moved on the first send anyway.

A project with its own chosen account always keeps it. A `gateway:` model runs no subscription, so no
account is recorded for one.

### MCP servers

Unset follows the hub: each workspace uses what `MCPHub` and its global switches give it. A list
switches exactly those servers on and every other server off, written as an `MCPWorkspaceSelection`
under `mcp.workspace.<id>` for each new workspace before its first message is sent, so
`MCPHub.servers(for:in:)` hands the runner that set (`LaunchStartTests`). A server removed from the
hub since is left out, with a note.

### Skills

The first prompt asks the agent to use each skill, on a line the owner can read in the chat, by the
mechanism each harness has:

| Harness | The line |
| --- | --- |
| Claude Code, Codex, Kilo, OpenCode, Grok, Antigravity, custom | `/name /other`, a leading slash command |
| Pi | `/skill:name`, Pi's own form (`SlashCommandOffer.piSkillPrefix`) |
| The built-in agent | `Use the skill at <path>: <description>`, from `SlashCommandOffer.expansion(of:)`, one line per skill |

Nothing is hidden: the line is part of the prompt as sent. A skill the built-in agent cannot find on
disk is left out with a note.

### Base branch

Unset is the project's default branch. A named branch is looked up in the project's local branches and
its primary remote's; a project without it starts from its default and the launcher says so, so one
preset works across projects.

## Quick Launch

Quick Launch is a mode of Quick Search, not a window of its own.

- `⇧⌘N` (File, Quick Launch…) opens the palette already in launch mode.
- In Quick Search (`⌘K`), `!` as the first character enters launch mode, as `>` enters commands.
  Backspace on an empty field goes back to search.
- In plain Quick Search, a query whose first words name a preset lists it at the top, under Launch,
  with the rest of the query as its prompt, so `⌘K`, `rev fix login`, Return launches.

### The typed line

`QuickLaunchLine.parse` reads the line from the left:

1. Tokens are separated by spaces. A token starting `@` is the project; a token `×N`, `xN` or `XN`
   (one or two digits) is the count. These may come before, between or after the preset's words.
2. The first other token begins the preset's name. The longest run of words that is a prefix of a
   preset's name is taken, except that a run which is only a partial name gives way to a shorter run
   that is a whole name once more words follow: `review fix the login` is the preset Review with the
   prompt `fix the login` even when a preset Review fixes exists, while `review fix` alone, still
   being typed, offers Review fixes first. With no prefix match, a single word is matched fuzzily.
3. **The prompt begins at the first token that is none of those, and from then on `@` and `xN` are
   prompt text.** The one exception is the very last token of the line: a trailing ` xN` or ` ×N` is
   the count. So `rev fix x3 overflow in @parser` is the prompt `fix x3 overflow in @parser`, and
   `rev fix it x4` is the prompt `fix it` four times.
4. A tab character ends the preset's words explicitly; whatever follows is the prompt.

With no preset named, the list shows every preset and the whole line is the prompt for the one
highlighted.

### The list

The default preset first, then the presets most recently launched (`LaunchRecency`, at most 20 ids
under the settings key `launch.recentPresets`), then the rest in Settings' order, filtered as the
owner types.

### Keys

| Key | Does |
| --- | --- |
| Return | Launch the highlighted preset and select the first new workspace. |
| `⌥↩` | Launch without selecting: you stay where you are. |
| Tab | Complete the `@project` being typed, or the highlighted preset's name. |
| `⌘1`…`⌘8` | Set the count, over the preset's and the typed one. The field takes these only in launch mode; elsewhere they stay Go to Tab. |
| ↑ ↓ | Move the highlight. |
| Escape | Close. |

The project is the one in front: the selected workspace's, else the project of the most recently active
workspace, else the first (`QuickLaunchProject.front`), unless `@project` names another; it completes
against project names (exact, then prefix, then fuzzy).

### The footer

`QuickLaunchFooter` says exactly what Return will do, for example "3 worktrees in uplinkswitch from main,
Kilo, gateway:abliterated, high, 2 MCP servers", then any notes (a base branch that fell back, an
account the project overrides), then the problems that stop it. A launch with a problem does not start.

## How N are started

`LaunchPlan.make` is pure: from the preset, the project, the prompt, a count override and the
`LaunchFacts` gathered when the palette highlights a preset, it gives N orders (id, name, base branch,
controls, MCP selection, account, prompt) and the notes and problems. The facts are read in the
background while the owner types (installed harnesses, the gateway's state and names, the project's
branches, the hub, the skills on disk, the account roster and pool), so nothing is awaited between
Return and the first `git worktree add`.

The problems are: the harness is not installed; the harness lists its models and does not list this one
(Claude Code and custom agents are not checked, since they take any name); a `gateway:` model with the
gateway off, or one the gateway does not route; and no room left under the start allowance. The count is
held to 1 to 8 and to the allowance's room, with a note when it was cut.

`AppModel.launch(_:select:)` writes each order's MCP selection, then calls the existing
`AppModel.startWorkspace` with origin `.user` for every order at once, as separate tasks. Each one is the
ordinary start: its own name, branch, chat and first message. The worktree cuts themselves queue per
repository in `WorktreeCutQueue`, which is git's own constraint. The first workspace is selected (or the
first that started, if it failed); a failure is reported in one alert that names each one, and stops
none of the others. Measured by `LaunchStartTests`: four worktrees from one preset in a scratch
repository through `WorkspaceManager.start` in 0.29 seconds on this Mac.

## For the bridge

A `workspace_start` or a queued task that names a `preset` takes the preset's harness, model, effort
and permission mode through `WorkspaceStartPreset`, where an argument the caller also passed wins and
the caller's own permission ceiling still holds. The rest of the preset rides on the order as its id
and is applied where the app starts the workspace: `LaunchPlan.extras(of:running:repo:prompt:facts:)`
gives the prompt with its skills line, the base branch when the caller named none, the account, and
the MCP selection, which is written under `mcp.workspace.<id>` before the workspace starts. When the
caller asked for another harness than the preset's, the skills are spelt for the harness that runs and
the account is dropped. A preset's count is the owner's own; an agent's start is always one workspace
and counts against its allowance. A reviewer started by `review_start` takes only the model fields.

## What a preset cannot override

- A project's own chosen account, or the profile's refusal to run without one.
- The start allowance for agents and outside clients (`WorkspaceStartAllowance`).
- The project's setup script, its branch prefix and its stale-base rule.
- A model a harness does not offer, or the gateway being off: those stop the launch rather than
  starting something else.
- MCP servers with a problem in the hub; they are never handed to an agent.
