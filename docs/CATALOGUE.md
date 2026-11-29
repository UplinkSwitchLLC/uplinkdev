# The catalogue of MCP servers, plugins and skills packs

The MCP hub (`MCP-HUB.md`) and the skills library (`SKILLS.md`) take a server or a plugin the owner
already knows how to describe. The catalogue is the part before that: a curated list, shipped inside
the app, of well-known MCP servers and Claude Code plugin repositories, each added in one step.

## Design note

- **What.** A list of entries written as Swift values in Core. A server entry knows how it starts
  (a command on this Mac, or a remote streamable HTTP address), the inputs it needs and how each is
  passed, its category and its homepage. A plugin entry is a public GitHub link the existing importer
  accepts. Nothing is fetched to show the list.
- **Core.** `Sources/Core/Catalogue/`: `CatalogueEntry.swift` (the types, `CatalogueEntryID` is in
  `Model/Identifier.swift`), `CatalogueServers.swift` and `CataloguePlugins.swift` (the data),
  `Catalogue.swift` (lookup, search, category filter, already-added), `CatalogueServerDraft.swift`
  (an entry plus the owner's inputs becomes an `MCPServerDefinition`), `CatalogueServerAdd.swift`
  (the bridge's write: keychain first, then the hub with `Store.updateSetting`),
  `CataloguePluginAdd.swift` (preview and install of a plugin entry through `PluginFetch`,
  `PluginImport` and `ClaudePluginInstall`), `ObsidianVaults.swift` (Obsidian's own vault list, for
  the vault path suggestion) and `CatalogueWording.swift`. The bridge tools are
  `Sources/Core/Bridge/CatalogueTools.swift`.
- **App.** `State/CatalogueModel.swift`; `CatalogueServersSheet`, `CatalogueAddServerForm` and
  `CataloguePluginsSheet` under `Views/Chrome/Settings/`. Settings, MCP Servers and Settings,
  Skills & Plugins each have **Browse Catalogue…**; the UplinkDev menu has **Add MCP Server from
  Catalogue…**, which opens Settings at MCP Servers with the catalogue open.
- **Settings keys.** None of its own. A server added from the catalogue is an ordinary entry under
  `mcp.servers` (and `mcp.workspace.<id>` when it is switched on in one workspace); a plugin
  installed from it is an ordinary record under `skills.imported`.
- **Bridge.** `catalogue_list` (both roles, read only) and `catalogue_add` (owner only).
- **Command line.** `uplinkdev catalogue list` and `uplinkdev catalogue add <id> --input name=value`.

## Adding a server

Choosing **Add…** on a server opens a short form with only that entry's inputs. It shows, before
anything is saved, either the command the server is started with or, for a remote server, its address
under a line saying the server is on the internet and that what an agent sends it leaves this Mac.

Each input is one of: text, a secret, a folder or a file. A folder or file has **Choose…** beside it,
and a value starting `~/` is expanded. The Obsidian vault folder is filled in from Obsidian's own list
(`~/Library/Application Support/obsidian/obsidian.json`), the open vault first.

An input is passed in exactly one way:

| Passing | Where it goes |
| --- | --- |
| argument | in place of its marker in the command's arguments |
| environment | the server's environment variable of that name |
| header | the request header of that name, with a fixed prefix such as `Bearer ` |

**A secret is never an argument**, because the hub keeps arguments in the settings and only
environment values and headers can be keychain references. A secret goes to the keychain exactly as
the hub stores any MCP secret (`MCPServerDefinition.storingSecret`, the `UplinkDev Gateway` service,
reference `mcp.<server id>.env.<NAME>` or `mcp.<server id>.header.<Name>`), and the definition holds
only `keychain:<reference>`. The app saves through `MCPHubModel.commit`, the same path as the editor's
Save, which since this feature applies its change to the stored list inside `Store.updateSetting`
rather than writing back the page's own copy, so a server the bridge added meanwhile is kept; the
bridge writes the keychain first and then the hub with `Store.updateSetting`, removing the
keychain entries again if the hub could not be written.

The new server is named after the entry's id (`obsidian`, `github`, `-2` when that name is taken), is
used in every workspace unless **Use in every workspace** is off, and in that case can be switched on
for the workspace selected in the main window. Afterwards it is an ordinary hub server: Edit, Test
and Delete work on it as on any other.

An entry shows **Added** when the hub already holds a server it matches: the same command with every
fixed argument of the entry, or the same remote address (case and a trailing `/` aside).

## Installing a plugin or skills pack

**Install…** on a plugin entry opens the existing **Import Plugin from GitHub** sheet with the
entry's link and fetches it at once, because that click is the owner's. From there everything is the
importer's: the preview with every hook command in full, the choice of Install into Claude Code and
Share with the other harnesses, and its caps (anonymous https clone, two minutes, 50 MB). An entry
shows **Installed** when `skills.imported` holds a record from its repository.

A marketplace entry written with `"strict": false` and its own `skills` list (Anthropic's skills
repository is one) now previews and shares only the skills that entry lists, rather than every skill
in the repository.

## Bridge and command line

`catalogue_list` answers with every server (id, name, purpose, category, transport, launch, inputs
with how each is passed and whether it is secret, the harnesses it suits, homepage, whether it is
added) and every plugin (id, name, purpose, link, what it adds, whether it is installed). `category`,
`kind` and `search` narrow it; a category is a server's, so with one given the plugins are left out. It fetches nothing and needs no permission prompt.

`catalogue_add` is the owner's alone. **An agent never adds an MCP server or installs a plugin**: the
tool is not in a workspace caller's list, and a workspace caller that calls it anyway is answered
with a sentence telling it to suggest the entry to the owner with `work_suggest`
(`BridgeToolHandling.otherRoleRefusal`, read by `BridgeDispatch`). `CatalogueTests.roles` holds this.

For a server it takes `input` (a list of `name=value`), `everywhere` and `workspace`. For a plugin,
a call without `confirm` clones the repository, answers with what it holds (fenced as untrusted, with
every hook command) and installs nothing; with `confirm` true it installs, `install_into_claude` for
the default Claude Code account and `share` for the other harnesses, `plugin` naming one plugin of a
marketplace that holds several.

```sh
uplinkdev catalogue list --category documentation
uplinkdev catalogue add obsidian --input vault=~/Documents/Notes
uplinkdev catalogue add github --input token=<token> --workspace tidy-fjord --everywhere false
uplinkdev catalogue add anthropic-skills
uplinkdev catalogue add anthropic-skills --confirm --share --plugin document-skills
```

A value holding a comma is given as a JSON list, `--input '["name=a,b"]'`, because a list option
splits on commas. A secret typed on a command line stays in the shell's history; the Settings form
does not have that problem.

## How an entry is chosen and verified

An entry is in the catalogue only when its own project's documentation says how to run it. For each
one, `verifiedAgainst` is the page it was checked against (a README on GitHub, or the vendor's own
documentation), and every command, package name, argument, environment variable, header and address
was copied from that page, never written from memory. An entry is left out when its documentation
could not be read, when it needs something the hub cannot express, or when it has been replaced.

Checked on 28 November 2026:

| Id | Launch | Verified against |
| --- | --- | --- |
| `obsidian` | `npx @bitbonsai/mcpvault@latest <vault>` | bitbonsai/mcpvault README |
| `notion` | `https://mcp.notion.com/mcp` | developers.notion.com, get started with MCP |
| `memory` | `npx -y @modelcontextprotocol/server-memory`, `MEMORY_FILE_PATH` | modelcontextprotocol/servers, src/memory README |
| `sequential-thinking` | `npx -y @modelcontextprotocol/server-sequential-thinking` | modelcontextprotocol/servers, src/sequentialthinking README |
| `atlassian` | `https://mcp.atlassian.com/v2/mcp` | atlassian/atlassian-mcp-server README |
| `linear` | `https://mcp.linear.app/mcp`, optional `Authorization: Bearer` | linear.app/docs/mcp |
| `github` | `https://api.githubcopilot.com/mcp/`, `Authorization: Bearer <PAT>` | github/github-mcp-server README |
| `gitlab` | `https://gitlab.com/api/v4/mcp` | docs.gitlab.com, GitLab MCP server |
| `git` | `uvx mcp-server-git --repository <path>` | modelcontextprotocol/servers, src/git README |
| `context7` | `https://mcp.context7.com/mcp`, optional `Authorization: Bearer` | upstash/context7 README |
| `deepwiki` | `https://mcp.deepwiki.com/mcp` | docs.devin.ai, DeepWiki MCP |
| `cloudflare-docs` | `https://docs.mcp.cloudflare.com/mcp` | cloudflare/mcp-server-cloudflare README |
| `playwright` | `npx @playwright/mcp@latest` | microsoft/playwright-mcp README |
| `chrome-devtools` | `npx -y chrome-devtools-mcp@latest` | ChromeDevTools/chrome-devtools-mcp README |
| `fetch` | `uvx mcp-server-fetch` | modelcontextprotocol/servers, src/fetch README |
| `sentry` | `https://mcp.sentry.dev/mcp` | docs.sentry.io, Sentry MCP |
| `vercel` | `https://mcp.vercel.com` | vercel.com/docs/mcp/vercel-mcp |
| `supabase` | `https://mcp.supabase.com/mcp` | supabase-community/supabase-mcp README |
| `filesystem` | `npx -y @modelcontextprotocol/server-filesystem <folder>` | modelcontextprotocol/servers, src/filesystem README |
| `postgres` | `npx -y @modelcontextprotocol/server-postgres <connection>`, `PGPASSWORD` | modelcontextprotocol/servers-archived, src/postgres README |
| `sqlite` | `uvx mcp-server-sqlite --db-path <file>` | modelcontextprotocol/servers-archived, src/sqlite README |
| `huggingface` | `https://huggingface.co/mcp`, optional `Authorization: Bearer` | huggingface/hf-mcp-server README |
| `time` | `uvx mcp-server-time` | modelcontextprotocol/servers, src/time README |

| Id | Link | Verified against |
| --- | --- | --- |
| `anthropic-skills` | github.com/anthropics/skills | its `.claude-plugin/marketplace.json` |
| `claude-plugins-official` | github.com/anthropics/claude-plugins-official | its `.claude-plugin/marketplace.json` |
| `knowledge-work-plugins` | github.com/anthropics/knowledge-work-plugins | its `.claude-plugin/marketplace.json` |
| `financial-services-plugins` | github.com/anthropics/financial-services-plugins | its `.claude-plugin/marketplace.json` |
| `life-sciences` | github.com/anthropics/life-sciences | its `.claude-plugin/marketplace.json` |
| `superpowers` | github.com/obra/superpowers | its `.claude-plugin/marketplace.json` and `hooks/hooks.json` |
| `wshobson-agents` | github.com/wshobson/agents | its `.claude-plugin/marketplace.json` |
| `context7-plugin` | github.com/upstash/context7 | its `.claude-plugin/marketplace.json` (default branch `master`) |
| `cloudflare-skills` | github.com/cloudflare/skills | its `.claude-plugin/marketplace.json` |

Left out on purpose, and why:

- **Slack.** Slack's own server (`https://mcp.slack.com/mcp`) signs in only with the client id of a
  registered Slack app, which the hub cannot hold, and the reference server is archived and marked
  unsupported. Its plugin's marketplace points at another repository, which the importer does not
  install from.
- **The reference GitLab and Slack servers**, archived and marked unsupported; GitLab's own server
  replaces the first.
- **Stripe**, whose documentation gives the address without saying which transport it speaks.
- **A remote server's legacy SSE address** (Atlassian `/v1/sse`, Cloudflare `/sse`, Linear `/sse`):
  each vendor has withdrawn or is withdrawing it.
- **`anthropics/claude-code` and `obra/superpowers-marketplace`**, whose plugins all live in other
  repositories.

PostgreSQL and SQLite are in, marked "archived by its authors", because they are still the servers
their own documentation names for those two databases.

## Adding an entry

1. Read the project's own README or documentation page, and copy the command, arguments, variables,
   headers and address from it.
2. Add a `CatalogueServer` (or `CataloguePlugin`) to `CatalogueServers.swift` (or
   `CataloguePlugins.swift`) in its category: an id that is a valid hub name, a one-line purpose, the
   launch, each input with its kind, how it is passed, a placeholder that is not a real-looking
   secret and a one-sentence help, an https homepage, and the page it was verified against.
3. Add its row to the tables above.
4. `./Tools/test-core.sh Catalogue`. `CatalogueTests.dataIsValid` refuses a repeated id, an unnamed
   input, a secret passed as an argument, an argument marker with no input or an input with no marker,
   a placeholder that looks like a token, a homepage or remote address that is not https, a stdio
   entry with no command, a draft the hub would refuse, and a plugin link the importer would refuse.

## Photographs

`--mcp-probe <dir>` (DEBUG) renders the catalogue sheet, the add form for the Obsidian vault and for
GitHub, and the plugin catalogue, light and dark, beside the hub's own pages. The ones kept are in
`docs/previews/catalogue/`.
