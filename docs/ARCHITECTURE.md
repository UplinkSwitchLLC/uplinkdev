# Architecture and contributor guide

UplinkDev separates its tested behaviour from its window. Read `CLAUDE.md` for the enforced rules,
`RELEASING.md` for distribution, `SPEED.md` for measuring time from prompt to done, and
`MODEL-ADAPTATION.md` for how the gateway adapts to each provider and model. Build an isolated dev
copy; never test against the installed production app or its database.

## Boundaries

- `Core` owns persistence, processes, agent protocols, workspace operations and pure
  presentation decisions. It cannot import a UI framework.
- `UplinkDev` owns SwiftUI and AppKit integration. Main-actor observable models coordinate the window;
  views render state and forward intent rather than running shell commands.
- `bridge` relays MCP requests to the running app. The registry establishes caller authority;
  dispatch checks tool roles. Existing connections revalidate tokens for each request.

Files are grouped by subject, not into generic helpers or services. Extract a component when it
owns a coherent responsibility or removes repeated behaviour. Do not split a file merely to meet
a line count, or expose private mutable state just to make an extension possible.

## What the fork adds, and where each part lives

Everything below is in `Core` and tested there; the app target holds only its Settings pages, panes
and the main-actor models that watch it. Each has a document of its own.

| Subsystem | Core directory | What it owns | Document |
| --- | --- | --- | --- |
| Embedded gateway | `Gateway/` | the loopback HTTP and SSE server, providers and their Keychain keys, aliases, fallbacks and sticky routing, the four wire codecs, workspace tokens, budgets, the wire inspector's records | `GATEWAY.md` |
| Harness engine | `Agent/` (`Pi/`, `Native/`, `ACP/`, `Codex/`) | one runner per harness behind `SessionRunner`: Claude Code, Codex, Grok, Antigravity, Cursor, OpenCode, Pi, Kilo, the built-in agent and any ACP agent the owner registers; the Claude account pool | `AGENTS-INTEGRATION.md`, `PI.md`, `KILO.md`, `OPENCODE.md`, `ACP-AGENTS.md`, `NATIVE-AGENT.md`, `ACCOUNT-POOL.md` |
| Built-in agent tools | `Agent/Native/` (`NativeToolSchemas`, `NativeCheckTools`, `NativeGitTools`, `NativeWebTools`) | the UplinkDev Agent's task list, test and check runners with their parsers, read-only git tools and the commit, and `web_fetch` and `web_search` behind the owner's web switch | `NATIVE-AGENT.md` |
| MCP hub | `MCP/` | the owner's MCP servers, defined once, switched per workspace, and what each harness is handed at launch | `MCP-HUB.md` |
| Skills and plugins | `Skills/`, `Transcript/SlashCommand*` | the skills library, importing a Claude plugin from a link, and which slash commands each harness is offered | `SKILLS.md` |
| Catalogue | `Catalogue/`, `Bridge/CatalogueTools` | a curated list shipped in the app of MCP servers, Claude plugins and skills packs, each checked against its own documentation and added in one step: a server into the hub with its secrets in the keychain, a plugin through the importer | `CATALOGUE.md` |
| Launch presets | `Agent/LaunchPlan*`, `Agent/ModelPreset*` | a saved harness, model, account, MCP servers, skills, base branch and count, and the plan that turns one into N workspaces | `PRESETS.md` |
| Hand-off | `Transcript/ConversationHandoff*` | moving a chat to another harness in the same worktree with its history and uncommitted diff, verbatim | `CHAT-SEGMENTS.md` |
| Orchestration | `Orchestration/`, `Bridge/` | a lead starting workers, running their tests, and the cross-model review loop | `ORCHESTRATION.md`, `BRIDGE.md` |
| Overnight queue | `Queue/` | queued tasks with dependencies, a verification command, retries and account failover, and the Fleet window's briefing | `QUEUE.md` |
| Scheduled automations | `Automation/` | schedules (presets and cron) in the owner's time zone that add tasks to the overnight queue, with missed runs, a wake hold and run history | `AUTOMATIONS.md` |
| Command line | `CommandLine/`, `System/ProcessAncestry` | the `uplinkdev` command: the bridge executable under another name, verbs over the bridge tools, typed arguments from each tool's schema, waiting on a workspace, installing the link | `COMMAND-LINE.md` |
| Decisions | `Orchestration/Decision*`, `Bridge/Decision*Tools` | an agent asking the owner a question with options, the answer delivered once into the asking chat, waiting and needs-owner states, the card, the bell, the Fleet part | `DECISIONS.md` |
| Links | `Workspace/WorkspaceReference*`, `Bridge/ReferenceTools` | issues, requests and Jira or Linear keys linked to a workspace, keys read from its branch, finding a workspace by a pasted link or key, the Jira site setting | `REFERENCES.md` |
| Idle archive | `Workspace/IdleArchive*` | archiving active workspaces nobody has used for a chosen number of days, only when nothing would be lost, with a preview | `IDLE-ARCHIVE.md` |
| GitLab | `Forge/GitLab*` | merge requests, pipelines and job logs through `glab`, beside GitHub and Bitbucket | `GITLAB.md` |
| Computer use | `ComputerUse/` | an agent seeing and acting in another app's window, behind a switch per workspace that is off by default, an allow list and a kill switch | `COMPUTER-USE.md` |
| Diagnostics | `Diagnostics/` | listening ports and the memory of every process of this user, each traced to the workspace that started it, for the inspector's Ports tab, the Resource Usage window, two bridge tools and two commands | `DIAGNOSTICS.md` |
| Visual checks | `VisualCheck/` | before and after pictures of a page or a window, their comparison, and the report for a description | `VISUAL-CHECKS.md` |

Three rules hold across all of them.

**The gateway changes nothing it was not asked to change.** A request whose client and provider speak
the same protocol is forwarded as it was written, with only the model name replaced. A translated
request keeps every tool schema, thinking block and cache marker, and what one protocol cannot say
in another is named in the request's notes instead of being dropped quietly. No runner and no gateway
path adds a system prompt of its own or shortens a conversation. `GATEWAY.md` lists the two fields
the protocols themselves require the gateway to add.

**The fork adds no table and no migration.** Upstream owns the schema and its numbering, and a
migration here would take the number its next one is going to use. Everything the fork persists is
JSON under a settings key (`gateway.configuration`, `gateway.routeHealth`, `gateway.spend`,
`mcp.servers`, `mcp.workspace.<id>`, `agents.claudePool`, `agents.custom`, `agents.claudeCode.launchSettings`,
`agents.idleProcessMinutes`, `skills.imported`, `queue.tasks`, `queue.settings`, `queue.result.<id>`,
`archive.retention.days`, `archive.retention.megabytes`, `archive.idle.days`, `workspace.references`,
`workspace.comments`, `references.jiraSite`, `automations.list`, `automations.runs`, `decisions`,
`orchestration.review.<id>`, `orchestration.reviews`, `orchestration.reviewRounds`, `native.maxRounds`, `native.systemPrompt`,
`native.systemPromptVariants`, `native.webTools`, `native.webSearch`, `visual.<id>`), read and written by one type in `Core` each. Secrets
are never among them: provider keys, the owner's gateway token and MCP secrets are in the Keychain.

**A switch an agent must not flip is saved from exactly one view.** Computer use per workspace, a
profile's reach over the bridge and commands without asking are each a `Core` type with a private
key, saved from one settings view, held there by a block in `Tools/house-rules.sh`, and covered by
the reach suite, which calls every bridge tool and proves the switch is still off.

## State and concurrency

Lifecycle rules belong in value types with explicit events and outcomes. Existing examples are
`SessionLifecycle`, `SetupState`, `SubagentState` and `DeliveryDrainState`.
Use a state machine when transitions have rules, cancellation or asynchronous hand-offs. A single
independent preference does not need a state machine simply because it is a boolean.

An actor serialises synchronous work, not an entire operation containing `await`. Recheck state
after suspension. The delivery drain has one owner and coalesces competing requests; SQLite
conditionally claims each pending delivery. Codex startup uses a cancellation generation so Stop
cannot be undone by a late connection or turn-start reply. Process factories make these races
testable without running a paid agent.

The gateway does no work on the main actor. Its listener, connections, router, telemetry and spend
ledger are actors or value types in `Core`, and the window learns of traffic through a stream that
keeps only the newest change. A slow client holds its provider back rather than filling memory, and a
client that goes away cancels the provider. `PERFORMANCE.md` has the measurements under eight
streaming workspaces and how to rerun them.

## Database structure

`Store` is the single actor owning the SQLite connection. Foreign keys connect projects,
workspaces, sessions, messages and deliveries. Ordered migrations and schema-repair checks are
covered by tests. Unsupported schema versions are refused before repair, and migration stamps
are throwing writes inside the migration transaction.

Keep SQLite here rather than introducing SwiftData alongside it: the app already relies on
explicit transactions, targeted updates, ordered transcript reads and migration compatibility.
A second persistence stack would duplicate ownership without solving a demonstrated problem.

`upsert` creates rows from newly constructed values. Existing rows use targeted updates inside
the actor, so a slow UI edit cannot overwrite newer runner or filesystem state. Operations that
must succeed together use one transaction: enqueue plus draft removal; fresh Ask conversation
plus preferences, draft and archival. Failure must preserve the recoverable state.

The SQLite wrapper binds and reads explicit byte lengths, preserving embedded NUL text and empty
blobs. Numeric conversion checks representability instead of trapping on corrupt values.

## Files and permissions

The setup-copy preview and copier share one resolver. Relative traversal is rejected, source
symlinks must stay inside the source root, and destination symlinks cannot redirect copied files.
Local HTML page access uses the same canonical containment primitive.

These checks constrain UplinkDev's own operations. They are not an operating-system sandbox against
a hostile local process changing files concurrently. An authorised setup script or agent can still
execute code with the access its selected mode grants. Review scope and permissions at boundaries;
do not describe a worktree as isolation equivalent to a virtual machine.

## Verification and review scope

Run focused core tests, build the app, and run both `make lint` and `make swiftlint`. The full suite
and warnings-as-errors app build run on the pull request. Fault-injection tests cover failed writes,
and fake-process tests cover protocol timing. Licence packaging is tested separately.

The September 2026 audit addressed concrete persistence, cancellation, duplicate-delivery,
file-containment and token-revocation findings. It also removed the duplicate copy walker and
centralised composer-setting persistence. This is not a claim that the entire application is free
of defects or that every interface has been interactively reviewed. Keep adding a regression test
for each reproducible defect, and profile before replacing a working native component.
