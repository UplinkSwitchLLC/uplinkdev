# Skills, slash commands and Claude plugins

Every harness reads skills and commands from its own directories. UplinkDev reads all of them, marks
each entry with the harnesses that can run it, and offers a chat only what its own harness can run. The
Settings page "Skills & Plugins" (Settings, Agents, last entry) lists them all, and imports a Claude Code
plugin from GitHub.

The code is `SlashCommandIndex`, `SlashCommandRoots` and `SlashCommandOffer` in
`Sources/Core/Transcript/`, and everything under `Sources/Core/Skills/`. The page is
`SkillsSettingsView`, `SkillDetailSheet` and `PluginImportSheet` over `State/SkillLibraryModel.swift`.

## Where each harness reads from

`SlashCommandRoots.user` and `SlashCommandRoots.project` are the table, and
`SlashCommandHarnessTests.everyPlace` writes one entry into every row of it. `~` is the owner's home;
a project path is the chat's worktree. A skill is a folder holding `SKILL.md`, read one level deep; a
command is a Markdown file, read recursively with `/` becoming `:`; a prompt template is a Markdown file
directly in its folder.

| Directory | Holds | Harnesses | Source |
| --- | --- | --- | --- |
| `<claude account>/commands`, `.claude/commands` | commands | Claude Code | existing |
| `<claude account>/skills` | skills | Claude Code (and Kilo, OpenCode when the account is `~/.claude`) | existing |
| `~/.claude/skills`, `.claude/skills` | skills | Claude Code, Kilo, OpenCode | Kilo measured |
| enabled plugins (`enabledPlugins` joined with `installed_plugins.json`) | commands, skills | Claude Code | existing |
| `~/.codex/skills`, `~/.codex/skills/.system`, `.codex/skills` | skills | Codex | existing |
| `~/.agents/skills`, `.agents/skills` | skills | Codex, Pi, Kilo, OpenCode, UplinkDev Agent | Pi docs, Kilo measured |
| `~/.pi/agent/skills`, `.pi/skills` | skills | Pi | Pi docs |
| `~/.pi/agent/prompts`, `.pi/prompts` | prompt templates | Pi | Pi docs |
| `~/.config/kilo`, `~/.kilo`, `~/.kilocode`, `.kilo`, `.kilocode`: `skill/`, `skills/` | skills | Kilo | Kilo measured |
| the same Kilo folders: `command/`, `commands/` | commands | Kilo | Kilo's own config guide |
| `~/.config/opencode`, `.opencode`: `skill/`, `skills/`, `command/`, `commands/` | skills, commands | OpenCode | inferred, see below |

When Codex's own `skills/list` answered, Codex is given that list and the `.codex` folders are not read
from disk; `.agents/skills` is still read for the other harnesses.

How each was confirmed, on 28 November 2026:

- **Pi 1.6.1**: `docs/configuration.md` and `docs/skills.md` in the installed package name
  `<agent-dir>/skills`, `<agent-dir>/prompts`, `.pi/skills`, `.pi/prompts`, `~/.agents/skills` and
  `.agents/skills`. Pi's own skills are recursive; UplinkDev reads one level, as everywhere else.
- **Kilo 7.8.32**: `kilo debug skill` run in a scratch git repository holding a probe skill in each
  candidate folder listed `.kilo/skills`, `.kilo/skill`, `.kilocode/skills`, `.agents/skills` and
  `.claude/skills`, and not `.opencode/skills`; at home it listed `~/.agents/skills`,
  `~/.config/kilo/skills` and `~/.claude/skills`. Its built-in `kilo-config` skill gives commands as
  `{command,commands}/**/*.md` in every config folder.
- **OpenCode 2.4.1** could not be run here (a local hook blocks it) and its binary is compiled, so
  its rows are inferred: Kilo is its fork, the binary holds the glob `{command,commands}/**/*.md` and
  lists `.agents`, `.claude` and `.opencode` as its config folder names. Its advertised commands (below)
  are authoritative once a session exists.
- Cursor, Grok, Antigravity and custom ACP agents are given no directories: what they can run is what
  they advertise.

## What the composer offers

`SlashCommandOffer.commands(for:discovered:advertised:)` is the whole decision:

1. Every discovered entry whose harnesses contain the chat's agent kind. For Pi a skill is offered as
   `skill:<name>`, which is how Pi's rpc `prompt` expands a skill.
2. For an ACP agent (Kilo, OpenCode, Grok, Antigravity, custom) the commands its session advertised in
   `available_commands_update`, read through `TranscriptModel.advertisedCommands()` when the menu opens.
   On a name clash the advertised command wins.
3. UplinkDev's own: `/btw`, `/clear`, `/close` for every harness; `/compact` for Claude Code, Pi and the
   UplinkDev Agent, which implement it; Claude Code's own (`/review`, `/init` and so on) for Claude Code.

A command for a harness that cannot run it is never offered.

## How a skill reaches the UplinkDev Agent

The built-in agent has no slash commands of its own. It is offered the skills in `~/.agents/skills` and
`.agents/skills`, and choosing one does not insert a command: `SlashCommandOffer.picking` rewrites the
draft so its first line is

    Use the skill at <path to SKILL.md>: <its description>

followed by whatever was typed after the command. The owner sees that line before sending and it is sent
as written; nothing hidden is added. The agent reads the file with its own tools.

## Turning plugins and skills off for UplinkDev's Claude Code chats

The account's own `settings.json` decides which plugins and skills a Claude Code chat loads. A
plugin, skill or MCP server can be switched off for the chats UplinkDev starts alone, without
editing that file, through the setting `agents.claudeCode.launchSettings`, which is added to the
`--settings` value of every launch. A workspace setup file writes it; see "What Claude Code chats
load" in [WORKSPACE-SETUP.md](WORKSPACE-SETUP.md).

## Importing a Claude Code plugin from GitHub

"Import Plugin from GitHub..." takes a link and does nothing until the owner chooses. **Browse
Catalogue…** beside it lists well-known plugin repositories and opens this sheet with one of them;
see [CATALOGUE.md](CATALOGUE.md).

**The link.** `PluginSource.parse`: `https://github.com/<owner>/<repo>`, optionally ending `.git` or
`/`, optionally `/tree/<ref>/<folder>`. Only `github.com` (and `www.github.com`) over https; a user,
port, query or fragment, an ssh address, another host, `..` or a ref starting `-` is refused. The ref is
one path component, so a branch whose name holds `/` cannot be named.

**The fetch.** `PluginFetch` runs `git clone --depth 1 --single-branch --no-tags [--branch <ref>]` into
`<the app's support folder>/plugin-imports/<uuid>/repository`, with `HOME` set to that scratch folder,
`GIT_CONFIG_NOSYSTEM=1`, `GIT_CONFIG_GLOBAL=/dev/null`, `credential.helper` and `core.askPass` emptied,
`GIT_TERMINAL_PROMPT=0` and `GIT_LFS_SKIP_SMUDGE=1`, so a private repository fails instead of asking,
and only https is allowed. Two minutes at most; a checkout over 50 MB is refused and removed. The
scratch folder is deleted after the install, on cancel, and on every failure.

**The preview.** `PluginPreview.read`: a `.claude-plugin/marketplace.json` makes it a marketplace whose
plugins are listed to choose from (one whose `source` is another repository is shown and cannot be
installed from here, since it cannot be previewed; one written `"strict": false` with a `skills` list
keeps only the skills it lists); otherwise `.claude-plugin/plugin.json` makes it one
plugin; otherwise it is not a plugin. The sheet shows its skills, commands and agents, **every hook
command in full, flagged as code that runs on this Mac**, read from `hooks/hooks.json` and any paths or
inline object in `plugin.json`, and its MCP servers with their commands from `.mcp.json` and
`plugin.json`. A path in `plugin.json` that leaves the plugin's folder is ignored.

**Install into Claude Code** (a switch, off by default) runs, for the account chosen in the sheet
(`CLAUDE_CONFIG_DIR` set by `AgentAccountEnvironment.apply`):

    claude plugin marketplace add <owner>/<repo> --scope user --json
    claude plugin install <plugin>@<marketplace> --scope user --json

as the installed `claude plugin --help` states them; `-y` is never passed, so a plugin whose marketplace
declares a command to run is refused rather than accepted silently. A single plugin with no marketplace,
or a link naming a branch or folder, cannot be installed this way, and the sheet gives the commands to
run by hand instead. Nothing ever edits `installed_plugins.json`. The plugin's hooks are installed with
it, in Claude Code only.

**Share with the other harnesses** (a switch, off by default) copies each `skills/<name>` folder to
`~/.agents/skills/<plugin>-<name>/` (never over an existing folder, and never a folder holding a
symbolic link), and adds each MCP server to the MCP hub **switched off**, through
`MCPServerImport.importing`, so a secret looking value is moved to the keychain. A server whose command
or values mention `CLAUDE_PLUGIN_ROOT` is left out: it runs from the plugin's own files, which only
Claude Code keeps. **Hooks are never shared** with any other harness, and nothing is enabled.

## The manifest and uninstalling

What an import did is kept under the settings key `skills.imported` as `SkillImportManifest`: per
plugin, the copied folders, the MCP server ids it added, and the Claude Code plugin id and account if it
installed one. A second import of the same plugin adds to the same record.

Uninstall removes exactly the recorded folders (only those directly inside `~/.agents/skills`) and the
recorded MCP servers with their keychain entries, and nothing else. "Remove it, and uninstall from
Claude Code" also runs `claude plugin uninstall <plugin>@<marketplace> --scope user --json` for the same
account; the page always shows that command. The marketplace itself is left for the owner
(`claude plugin marketplace remove <name>`).

## Tests and the probe

`SlashCommandHarnessTests` and `PluginImportTests` cover the table, containment, the offer per harness,
the expansion, URL parsing, the preview, the fetch, the CLI invocation, the share and its undo, all with
fake runners: no test clones, reaches the network or touches a plugin. `--skills-probe <dir>` renders
the page, the detail sheet, the import preview and the composer's slash menu for Claude Code and Pi,
light and dark.
