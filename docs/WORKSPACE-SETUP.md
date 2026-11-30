# Workspace setup from a file

One JSON file describes a whole workspace: which profiles exist and in what order, which projects
each one shows and which it keeps hidden, which profiles go, the MCP servers in the hub, what
Claude Code chats load, the launch presets, the defaults for new chats, the built-in agent's
prompt, the Claude Code accounts linked from another app's folders, the Claude account pool, and
the gateway's port, providers, keys and aliases. The app binary applies it without opening a window and exits:

```sh
UplinkDev.app/Contents/MacOS/UplinkDev --apply-workspace-setup ~/workspace.json
UplinkDev.app/Contents/MacOS/UplinkDev --workspace-summary
```

The first prints what it changed, then reads the workspace back through the same code the window
uses and prints that. The second only reads. Both use the database of the build that was run, so a
preview or the dev copy never writes to the installed app's data. Quit the app first: a copy that
is open keeps what it has in memory and can write it back over the file's changes.

Applying is idempotent. Running the same file twice changes nothing the second time, and the
report says so, ending in "Nothing changed: the workspace already matches the file.": a server,
preset, launch setting, account, pool, provider, alias or key is written, and named, only when it
differs from what is stored. It exits 0 when everything was done, 2 when something was refused (and says what),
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
  "nativeSystemPrompt": "Read the project's AGENTS.md before you start.",
  "claudeAccounts": [
    {"label": "hello", "directory": "~/Library/Application Support/orca/claude-profiles/<uuid>/home"},
    {"directory": "~/Library/Application Support/orca/claude-profiles/<uuid>/home", "profile": "Work"}
  ],
  "claudePool": {"autoPick": true, "rotation": "automatic", "members": ["default", "hello"]},
  "gateway": {
    "port": 41500,
    "providers": [
      {"id": "orca", "name": "Orca gateway", "protocol": "anthropic_messages",
       "baseURL": "http://127.0.0.1:41414", "key": "keychain:orca", "keyFile": "~/.config/orca/token"},
      {"id": "orca-chat", "protocol": "openai_chat", "baseURL": "http://127.0.0.1:41414/v1", "key": "keychain:orca"}
    ],
    "aliases": [
      {"alias": "sonnet", "primary": {"provider": "orca", "model": "claude-sonnet-5-5"},
       "fallbacks": [{"provider": "orca-chat", "model": "claude-sonnet-5-5"}]}
    ],
    "removeProviders": ["old"]
  }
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
gateway keychain service of the build that runs (`UplinkDev Gateway` for the installed app, see
"Each build has a service of its own" in [GATEWAY.md](GATEWAY.md)), or the whole file is refused. The same holds for an argument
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

### Claude Code accounts linked from another app

`claudeAccounts` links Claude Code folders another app has already signed in, so their
subscriptions run here without a window or a second sign-in. Each entry:

| Key | Type | Default | Meaning |
| --- | --- | --- | --- |
| `directory` | string | required | The folder the other app hands `claude` as `CLAUDE_CONFIG_DIR`, written exactly as it passes it. A leading `~` is expanded and nothing else is changed, because Claude Code finds the sign-in by a hash of that exact string. A relative path, a trailing slash, or an empty, `.` or `..` segment is refused rather than tidied. |
| `label` | string | the email in its `.claude.json` | The account's name in Settings and in `claudePool`. Trimmed, at most 60 characters. |
| `profile` | string | `Unified` | The profile the account belongs to; one the same file declares, or one that exists. The row goes to the profile that holds that profile's accounts. |
| `provider` | string | `claudeCode` | Anything else is refused. |
| `allowSameSubscription` | bool | `false` | Links a folder signed in to the same subscription as `~/.claude`. |

Linking writes one row and nothing else; [ACCOUNT-POOL.md](ACCOUNT-POOL.md), "Linked accounts", says
why it is the only safe way to share a sign-in and what removing one does (it forgets the account
and never touches the folder or its Keychain item). The stored `directory` is the string the
file gives, after `~` alone. The folder it resolves to (symbolic links followed, `/tmp` and
`/private/tmp` alike) is used only to compare: a folder already linked, under any id and written any
way that resolves to the same folder, is the same account and is skipped, and the default and
accounts folder checks are made on it. The id is made
the way Settings makes one (`AgentAccountCreation`). The report names each linked folder with its
email and whether the Keychain holds a sign-in for that exact path string, which is how Claude Code
finds it, so a path written differently from the other app's says "no sign-in in the keychain for
this exact path".

An entry is refused, and the rest applied, when:

- its provider is not `claudeCode`: "only Claude Code folders can be linked, because UplinkDev does not guarantee <agent> keeps a linked folder's sign-in apart";
- "its directory is a relative path; write it from / or ~, exactly as the other app passes it as CLAUDE_CONFIG_DIR";
- "its directory has a trailing slash, an empty, . or .. segment; Claude Code finds the sign-in by the exact path string, so write it exactly as the other app passes it as CLAUDE_CONFIG_DIR";
- "there is no folder there", or "it is not a folder";
- "it holds no .claude.json, so it is not a Claude Code folder";
- "it is this Mac's own ~/.claude, which is the default account already";
- "it is inside UplinkDev's own accounts folder, where accounts are added from Settings";
- "it has no label and its .claude.json names no signed-in email to use as one";
- its email is the email of `~/.claude.json` and `allowSameSubscription` is not true: "it is signed in as <email>, the same subscription as this Mac's own account, and a pool that rotates between two sign-ins of one subscription rotates to the same limit. Add "allowSameSubscription": true to link it anyway";
- "there is no profile named <name>";
- "another Claude Code account is already labelled <label>".

### The Claude account pool

`claudePool` writes `agents.claudePool` ([ACCOUNT-POOL.md](ACCOUNT-POOL.md)) through
`ClaudeAccountPool`:

| Key | Type | Meaning |
| --- | --- | --- |
| `autoPick` | bool | Pick an account for a new chat. Left out, unchanged. |
| `rotation` | `off`, `ask`, `automatic` | What happens at a limit. Left out, unchanged. |
| `members` | list of labels, or `"all"` | The members, exactly: `default` is this Mac's `~/.claude`, any other name is a Claude Code account's label (or id) in the pool's profile. `"all"` is `default` and every Claude Code account that profile holds once the file is applied. Left out, unchanged. |
| `profile` | string | The profile whose pool this is, through the profile holding its accounts. Default `Unified`. |

Cooldowns and the pick order are kept. A named member that does not exist ("the Claude pool names
no Claude Code account of that label in its profile") or whose label two accounts share is refused
and reported, and the rest are applied. `claudeAccounts` is applied first, so the pool can name an
account the same file links.

### The gateway

`gateway` writes `gateway.configuration` ([GATEWAY.md](GATEWAY.md)) through `GatewayConfiguration`:

| Key | Type | Meaning |
| --- | --- | --- |
| `port` | number | The port the gateway asks for. `41414` is Orca's, so a Mac running both wants another. `0` is refused. |
| `enabled` | bool | Switches the gateway on or off. |
| `providers` | list | Matched by `id`. An existing provider keeps every field the entry leaves out; a new one needs `protocol`. Others are left alone. |
| `aliases` | list | Matched by `alias`, each replaced whole, in the form `gateway.configuration` stores (`primary`, `fallbacks`, `pinsConversations`, `failsOver`, `maxRequestCost`). |
| `removeProviders` | list of ids | Removed. Their keys stay in the Keychain. |

A provider entry takes `id`, `name`, `protocol` (`openai_chat`, `openai_responses`,
`anthropic_messages`, `gemini`), `baseURL` (default the protocol's), `key`, `keyFile`, `authStyle`
(`automatic`, `bearer`, `x_api_key`, `none`), `headers` (name to value), `discoversModels`,
`models` and `enabled`.

**Keys.** `key` is `keychain:<reference>` and sets the provider's `apiKeyRef`; two providers may
share one reference. `keyFile` is an absolute path (or `~`) to a file holding the key, read once.
It is opened a single time with `O_NOFOLLOW`, and everything is checked on that open descriptor
(`fstat`) before reading from it, so the file cannot be swapped between the check and the read: it
must be a regular file and not a symbolic link, owned by the user running the command, with no
group or other permission bits, at most 64 KB, and not inside a git checkout (judged from the
opened file's own real path, `fcntl(F_GETPATH)`, so a folder link into a checkout does not hide it). Access control lists are not inspected: a file whose mode is 600 but
which an ACL opens to others is accepted. Only the last path component is protected against a
link; a linked folder above it is followed. Its trimmed contents are stored through
`GatewaySecrets` under the reference (`key`'s, the provider's existing one, or
`provider.<id>`), in the running build's own service, so the item is created by the app that reads
it and later launches of the same signed app read it without asking. The report says "Key of <id>
stored (<reference>)" or "Key of <id> unchanged (<reference>)", and never the value. Delete the
key file afterwards if nothing else reads it.

**One write per reference.** Providers that name the same reference share one key: the key file is
read once and the reference is written once, reported as "Key of a, b and c stored (<reference>)"
or "...unchanged (<reference>)". A key file is one file by its identity, the device and inode of the
opened descriptor, so `~/x`, its absolute path, a path through a linked folder and a hard link are
all the same file. Two different files for one reference refuse the whole `gateway` block, even when
they hold the same key: "The gateway providers a and b name different key files for the reference
<reference>."

**Order.** Every reference the file writes is read first, with a read that tells a missing item
from one the Keychain refused to read (`GatewaySecrets.lookup`); if any read fails, the whole
`gateway` block is refused before anything is written: "nothing in it was written, because the
keychain could not be read for <reference>". The key writes and the save of the configuration then
run as one step: if a write or the save fails, every key this run wrote is put back from that
snapshot (its previous value written again, or the item this run created removed; a write that
failed created nothing, so nothing is removed for it) and the run stops
with "The gateway was not written: <cause>. Every key it stored was put back.", or, when a key could
not be put back, "...The keychain could not be put back for <references>, so check those references
in Keychain Access."

**The file never deletes a key.** Removing a provider, pointing one at another reference or
replacing one leaves every Keychain item where it is, whoever made it: the same service holds MCP
credentials, custom agents' values and `owner.token`, and a reference written as
`keychain:provider.<id>` looks exactly like one the gateway made. Each reference no provider uses
any more is reported once, without reading the Keychain, so a reference whose item cannot be read is
reported too: "Nothing under <reference> was deleted from the keychain". Delete it in
Keychain Access if nothing else uses it.

**Models.** After writing, the command reads each listed provider's models the way Settings does on
Save (`GatewayModelDiscovery`, a `GET` of the provider's models list with its key) and stores the
names, reporting "Models of <id> read: <n>" or "Models of <id> not read: <reason>". Reading models
is best effort, on purpose, so a provider that is down does not stop it being set up: a read that
fails changes nothing else, the key and the configuration are kept, and the run is not refused. The reason never
carries the provider's text, since a provider can echo what it was sent: it is "the provider
answered <status>", "the provider could not be reached", "the base URL is not an address the gateway
can call" or "the provider answered, but not with a list of models". Settings shows the provider's
own message, and `GatewayModelDiscovery.fetch` redacts it for both: every known credential (the key
and every header value, however short) and anything shaped like a `Bearer` token, an `sk-` key or an
`api_key=` value become `[redacted]`, ignoring case, in the raw body before it is decoded or cut to
length (`GatewaySecretRedaction`). A thrown transport or stream error never shows its own text: it
becomes "could not be reached", "did not answer in time", "the connection ended early" or "the
request was cancelled", chosen from the error's type and code. What is learned
of each model beyond its name (context, prices, capabilities) is read when the app next starts.

Per provider, and the rest applied: "its keyFile is a relative path; write it from / or ~", "its
keyFile does not exist", "its keyFile is a symbolic link; name the file itself", "its keyFile is
not a regular file", "its keyFile belongs to another user", "its keyFile can be read by the group
or by others; make it readable by its owner alone (chmod 600)", "its keyFile is larger than 64 KB,
so it is not a key", "its keyFile is inside the git checkout <root>, where it could be committed",
"its keyFile cannot be read: <reason>", "its keyFile is empty", "a new gateway provider needs a protocol", and for a removal "the gateway provider is still
routed to by <aliases>, which the file does not replace". Then the configuration's own checks
(`GatewayConfiguration.problems`: an alias to a provider that is not there, a base URL that is not
http or https, an empty or doubled alias) run on the result, and any of them refuses the whole
`gateway` block, keys included: "nothing in it was written: <problems>".

### The summary

`--workspace-summary` ends with the Keychain service the build uses, the Claude accounts (label,
email, folder, whether this Mac's own, owned or linked and which profile, and whether a sign-in
is held for it, read from the Keychain's attributes without starting a CLI or reading the secret),
the pool (auto-pick, rotation, each profile's members) and the gateway (on or off, port, each
provider's id, protocol, base URL, whether a key is held and how many models, and the alias count).

## Checked before anything is written

`WorkspaceSetup.problems`: a profile, project path, server or preset listed twice, a profile both
kept and removed or both removed and made active, a server with both or neither of `command` and
`url` or with fields of the other kind, a literal secret, a preset naming a server the file does not
list, a default preset that is not among the presets (names compared ignoring case), a Claude
account folder listed twice (by the folder it settles to), with no directory or an empty label, a
label given twice or the label `default`, a pool member named twice, a gateway provider listed
twice, with no id or a slash in it, both written and removed, a gateway `key` that is not
`keychain:<reference>` (the value is never repeated), a gateway header named like a secret (headers
are sent as written, so the credential belongs in `key` or `keyFile`), a provider base URL carrying
a user, a password or a parameter named like a secret, a gateway alias listed twice, and gateway
port 0. The hub's own checks
(`MCPHub.problems(with:)`) then refuse a single server with a bad or reserved name, which the
report lists while the rest is applied.
