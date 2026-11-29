# Workspace setup from a file

One JSON file describes a whole workspace: which profiles exist and in what order, which projects
each one shows and which it keeps hidden, which profiles go, the MCP servers in the hub, what
Claude Code chats load, the launch presets, the defaults for new chats and the built-in agent's
prompt. The app binary applies it without opening a window and exits:

```sh
UplinkDev.app/Contents/MacOS/UplinkDev --apply-workspace-setup ~/workspace.json
UplinkDev.app/Contents/MacOS/UplinkDev --workspace-summary
```

The first prints what it changed, then reads the workspace back through the same code the window
uses and prints that. The second only reads. Both use the database of the build that was run, so a
preview or the dev copy never writes to the installed app's data. Quit the app first: a copy that
is open keeps what it has in memory and can write it back over the file's changes.

Applying is idempotent. Running the same file twice changes nothing the second time, and the
report says so: a server, preset or launch setting is written, and named, only when it differs from
what is stored. It exits 0 when everything was done, 2 when something was refused (and says what),
and 1 when the file itself has a problem, in which case nothing at all is written. The steps are
not one transaction: an error from the database part way through stops the run with what was done
so far kept, and running the file again finishes it.

`WorkspaceSetup`, `WorkspaceSetupApplier` and `WorkspaceSetupSummary` in `Sources/Core/Workspace`
are the whole of it; the command is `WorkspaceSetupCommand` in the app target.

## The file

```json
{
  "profiles": [
    {"profile": "Work", "symbol": "bolt", "colour": "4C8DF6",
     "projects": ["~/Code/api", "~/Code/site"],
     "hidden": ["~/Code/tools"]}
  ],
  "removeProfiles": ["Old"],
  "activeProfile": "Work",
  "mcpServers": [
    {"name": "context7", "url": "https://mcp.context7.com/mcp"},
    {"name": "notes", "command": "/usr/local/bin/notes-mcp", "args": [], "env": {"NOTES": "~/Notes"}},
    {"name": "tracker", "command": "tracker-mcp", "env": {"TRACKER_TOKEN": "keychain:tracker"}}
  ],
  "claudeCode": {
    "plugins": {"figma@some-marketplace": false},
    "disabledSkills": ["xlsx"],
    "deniedMcpServers": ["broken-server"]
  },
  "presets": [
    {"name": "Build", "backend": "claudeCode", "model": "opus", "effort": "high",
     "permissionMode": "bypassPermissions", "mcpServers": ["context7", "notes"], "skills": ["review"]}
  ],
  "defaultPreset": "Build",
  "defaults": {"backend": "claudeCode", "model": "opus", "effort": "high", "permissionMode": "bypassPermissions"},
  "nativeSystemPrompt": "Read the project's AGENTS.md before you start."
}
```

Every key but `profiles` is optional, and a key left out leaves that part of the workspace as it is.

### Profiles and projects

A profile is found by name, ignoring case, and created when there is none, exactly as
`--seed-projects` does (`ProjectSeeder`). A listed `symbol` or `colour` is applied to a profile that
already exists. The listed profiles take the first places in the profile switcher, in the file's
order; every other profile, the first profile among them, follows in its old order. The first
profile cannot be deleted, so a file that wants it out of the way lists the others and names one of
them in `activeProfile`.

Each path in `projects` is registered the way Add Project registers it and shown; each path in
`hidden` is registered and hidden, so it is one click away under Show hidden projects. The
projects take the profile's first places in the order written, and projects of that profile the
file does not name follow them in their old order. A path may appear once in the whole file. **The file wins:** a project already in
another profile is moved to the one the file names, through the same move as Move to Profile, so
its account choice is cleared as [PROFILES.md](PROFILES.md) describes.

`removeProfiles` takes each named profile's projects out of UplinkDev and then deletes the
profile. Nothing on disk is touched: the repositories stay where they are. When any project of
the profile has an active workspace, or a checkpoint rewind pending, nothing in that profile is
removed: the report names the projects that stop it, and the profile stays whole. Archive those
workspaces first. Profiles are put in order after the removals, so the positions have no gap.
`activeProfile` may not name a profile the same file removes, and naming one that does not exist
is reported as refused.

### MCP servers

Each server is written into the hub (`mcp.servers`, [MCP-HUB.md](MCP-HUB.md)) by name: an existing
server of that name keeps its id, so presets and workspace switches that name it keep working, and
its transport is replaced. `command` makes a stdio server, `url` an HTTP one, and `"type": "sse"`
the legacy transport. `enabled` defaults to true, which hands the server to every workspace.
Servers the file does not name are left alone.

**The file holds no secret.** A value whose name looks like a secret (`KEY`, `TOKEN`, `SECRET`,
`Authorization`) must be written as `keychain:<reference>` pointing at an entry in the
`UplinkDev Gateway` keychain service, or the whole file is refused. The same holds for an argument
such as `--api-key value` or `--token=value`, and a url carrying a user, a password or a query
parameter named like a secret is refused outright. A server mixing the fields of the two kinds
(`headers` on a command, `args` or `env` on a url) is refused too. A server whose command reads
its own credential, as a wrapper script that calls `security`, needs no value at all.

### What Claude Code chats load

`claudeCode` is stored under `agents.claudeCode.launchSettings` and given to every Claude Code chat
UplinkDev starts, through the `--settings` value it already passes, so nothing in the account's own
`settings.json` changes and the same account keeps its full set everywhere else:

| Key | Becomes | Effect |
| --- | --- | --- |
| `plugins` | `enabledPlugins` | `false` switches a plugin off for these chats; `true` switches one on. A plugin synced from claude.ai is named `<name>@synced`. |
| `disabledSkills` | `skillOverrides`, each `"off"` | The skill is not listed and cannot be run. Plugin skills are named `<plugin>:<skill>`. |
| `deniedMcpServers` | `deniedMcpServers`, by `serverName` | The server is not started. A claude.ai connector is named as the chat lists it, such as `claude.ai Gmail`. |

Measured on Claude Code 2.1.332 by reading a chat's `init` line with and without each entry. A chat
picks up a change on its next launch of the CLI. Terminal chats are not given these settings.

### Presets and defaults

Presets are written into `defaults.modelPresets` by name, keeping an existing preset's id.
`mcpServers` names servers of the same file, and the preset stores their ids; a preset whose
server the hub refused is not written, and the report says which; `skills`,
`baseBranch` and `count` are as [PRESETS.md](PRESETS.md) describes. `defaultPreset` makes one the
default for new chats. `defaults` writes the composer's defaults (`defaults.backend`, `.model`,
`.effort`, `.permissionMode`). `nativeSystemPrompt` replaces the built-in agent's prompt
(`native.systemPrompt`, [NATIVE-AGENT.md](NATIVE-AGENT.md)).

## Checked before anything is written

`WorkspaceSetup.problems`: a profile, project path, server or preset listed twice, a profile both
kept and removed or both removed and made active, a server with both or neither of `command` and
`url` or with fields of the other kind, a literal secret, a preset naming a server the file does not
list, and a default preset that is not among the presets (names compared ignoring case). The hub's own checks
(`MCPHub.problems(with:)`) then refuse a single server with a bad or reserved name, which the
report lists while the rest is applied.
