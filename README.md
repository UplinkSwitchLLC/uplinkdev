<p align="center">
  <img src="assets/banner.svg" alt="UplinkDev" />
</p>

<p align="center">
  <a href="https://github.com/UplinkSwitchLLC/uplinkdev/releases/latest"><b>Download for macOS</b></a> ·
  <a href="https://github.com/UplinkSwitchLLC/uplinkdev/discussions">Discussions</a> ·
  <a href="https://github.com/UplinkSwitchLLC/uplinkdev/issues/new/choose">Report a bug</a> ·
  <a href="ROADMAP.md">Roadmap</a> ·
  <a href="CONTRIBUTING.md">Contributing</a>
</p>

A native macOS app for running coding agents in git worktrees, with its own model gateway inside.

UplinkDev is Uplink Switch LLC's fork of [akira-foundation/unified-dev-swift](https://github.com/akira-foundation/unified-dev-swift)
by Akira Foundation, under the same AGPL-3.0 licence. Upstream built the app this
stands on; [NOTICE.md](NOTICE.md) says what the fork changes and how upstream's work is taken in.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/readme/window-dark.png">
  <img src="docs/readme/window-light.png" alt="The UplinkDev window: projects and their workspaces in the sidebar, an agent's transcript in the centre, the changed files in the inspector">
</picture>

Every piece of work gets a workspace, and a workspace is a real worktree on disk with its own
branch. One agent runs in it, with its own terminal and its own diff, and nothing it does reaches
the branch anybody else is on. Several run at once.

One window holds all of it: a sidebar of projects and their workspaces, the agent's transcript in
the centre, a terminal below it, and an inspector on the right with the diff, the files, the pull
or merge request, the gateway's traffic and the visual checks.

It is all Swift, SwiftUI and AppKit. There is no web view in the app's own chrome and no second
process to install or keep running.

## Install

Download `uplinkdev_<version>_aarch64.zip` from the
[latest release](https://github.com/UplinkSwitchLLC/uplinkdev/releases/latest), unzip it and move
`UplinkDev.app` to Applications.

- Needs macOS 26 and an Apple silicon Mac.
- Signed with a Developer ID and notarised by Apple. The first time it opens, macOS names the
  developer as **Kendra Holdings LLC**, the company that holds Uplink Switch's Apple developer
  account.
- The app checks this repository's releases once a day and offers the new version; Settings turns
  that off.
- The agent CLIs are not bundled: install the ones you want (Claude Code, Codex and the others
  below) and the app finds them.

To check a download by hand, compare `shasum -a 256` of the zip with the checksum in the release
notes, and run `spctl -a -vv /Applications/UplinkDev.app`, which should answer
`source=Notarized Developer ID`.

## What is in it

- **An embedded gateway.** A loopback server inside the app that holds provider keys in the
  Keychain, names models, routes with fallbacks and keeps a conversation on the provider that
  answered it, translates between OpenAI Chat Completions, OpenAI Responses, Anthropic Messages and
  Gemini, counts what each workspace spent against a daily budget, and shows every request in the
  Wire tab. It forwards what it was given: no prompt is added and nothing is shortened.
- **Ten harnesses behind one transcript.** Claude Code, Codex, Grok, Antigravity, Cursor, OpenCode,
  Pi and Kilo are driven through their own protocols; the UplinkDev Agent is built in and needs no
  CLI; any other ACP agent can be registered. Claude Code, Codex, OpenCode, Pi and Kilo can each run on
  their own login or through the gateway, and the UplinkDev Agent always runs through it.
  Several Claude accounts form a pool that picks the least used and moves on when one is limited.
- **A built-in agent that finishes in fewer steps.** Besides files, search and a shell, the UplinkDev
  Agent keeps its own task list, runs the project's tests and build checks and reads back a short
  summary with file and line rows, and has git status, diff, log and commit (never a push). Reading
  the web is a switch the owner turns on, off by default, and never reaches this Mac or a private
  network.
- **One place for MCP servers, skills and plugins.** Servers are defined once, switched per
  workspace, and handed to every harness in the form it reads. Skills and Claude plugins are
  listed, imported from a link, and offered as slash commands to the harnesses that can use them.
- **Launch presets.** A saved harness, model, account, MCP servers, skills, base branch and count.
  `⇧⌘N` starts one to eight worktrees from one line.
- **Hand-off.** A chat moves to another harness in the same worktree with its whole history and the
  uncommitted diff, word for word.
- **Leads, workers and reviewers.** An agent can start workers, read their state, run their tests
  and have a different model review their diff until a round comes back clean, all through the MCP
  bridge and within the permissions its own chat has.
- **An overnight queue and the Fleet window.** Tasks with dependencies, a verification command,
  retries and account failover run unattended while the Mac is kept awake; the morning briefing
  shows what finished, the test result, the diff, the cost, and opens a draft pull or merge request.
- **Scheduled automations.** An agent on a schedule (hourly, daily, weekdays, chosen days or cron, in
  the owner's time zone) adds a task to the overnight queue; a run missed while the Mac slept is
  recorded rather than piled up. Settings, Automations.
- **A comment on each workspace.** One line saying where the work stands, set by you (Workspace,
  Comment…) or by the agent (`workspace_comment`), shown in the sidebar and to every agent.
- **A command line.** `uplinkdev ls`, `start`, `say`, `wait`, `read`, `search`, `diff`, `queue add` and a
  `call` for any bridge tool drive the running app from a shell or a script, as its owner, on this
  Mac only. UplinkDev menu, Install Command Line Tool.
- **Idle workspaces archive themselves.** Off by default: after a chosen number of days unused, a
  workspace whose worktree is clean and pushed is archived, branch kept, restorable.
- **Ports and memory by workspace.** The inspector's Ports tab lists what a workspace's dev servers
  are listening on, with an open action into a browser pane, and View, Resource Usage shows which
  workspace is using the memory. Agents and the command line read both (`uplinkdev ports`,
  `uplinkdev diagnostics memory`).
- **A catalogue of MCP servers and plugins.** Obsidian, Jira and Confluence, GitHub, GitLab,
  Context7, Playwright and seventeen more servers, and Anthropic's skills and plugin marketplaces, each
  checked against its own documentation and added in one step from Settings, with secrets in the
  keychain. Agents can list it and suggest an entry; only the owner adds one.
- **GitHub, GitLab and Bitbucket.** Requests, checks and job logs through `gh`, `glab` and `bkt`.
- **Decisions.** An agent on any harness asks the owner a question with a few options instead of
  guessing; the owner answers in one click from the chat, the bell, the Fleet window or the command
  line, and the answer arrives in the chat that asked.
- **Links on a workspace.** Issues, pull and merge requests, Jira and Linear keys, and the key in
  the branch name, opened from the workspace; paste a link or a key into Quick Search to find it again.
- **Computer use, gated.** An agent can see and act in another app's window only after the owner
  turns it on for that workspace and ticks the apps. A fixed list of apps is never reachable, an
  indicator shows while it is on, and `⌘⎋` stops it everywhere. Before and after pictures of a page
  or a window sit beside the diff and go into the request's description.

<table>
  <tr>
    <td width="62%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/readme/gateway-dark.png"><img src="docs/readme/gateway-light.png" alt="Settings, Providers and Gateway: the loopback listener, two providers with keys in the Keychain, model aliases with fallbacks"></picture></td>
    <td width="38%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/readme/wire-dark.png"><img src="docs/readme/wire-light.png" alt="The Wire tab: each request through the gateway with its route, first-token time, tokens, cache and cost"></picture></td>
  </tr>
  <tr>
    <td>The gateway's settings: providers, aliases and fallbacks, daily budgets.</td>
    <td>The Wire tab: every request a workspace made, what it cost and where it went.</td>
  </tr>
</table>

<sub>Every picture here is the app drawing its own window offscreen, from the fixtures in
<code>Tools/scenarios</code> and the gateway probe; nothing is mocked up.</sub>

## Building it

macOS 26 and an Apple silicon Mac, Xcode 26 for the toolchain, Swift 6.2, SwiftPM, language mode 6.
There is no Xcode project and that is deliberate, for reasons written out in [CLAUDE.md](CLAUDE.md).
Open `Package.swift` in Xcode and it builds, runs, debugs and previews.

```sh
git clone https://github.com/UplinkSwitchLLC/uplinkdev.git
cd uplinkdev
make build
make app
```

`make app` prints where it left `UplinkDev.app`, under `.build`. Everything real is a script in
`Tools/`, and `make` with no target lists them. A build of your own reports itself as a local build
and never offers an update.

To begin with every project already in place, grouped by profile:

```sh
.build/out/Products/Debug/UplinkDev.app/Contents/MacOS/UplinkDev --seed-projects projects.json
```

[docs/PROFILES.md](docs/PROFILES.md) has the file's format.

## Documentation

How it is built:

- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md): the boundaries between Core, the app and the bridge, what the fork adds and where, state and concurrency, the database
- [docs/PERFORMANCE.md](docs/PERFORMANCE.md): what eight streaming workspaces cost, and how to measure it again
- [docs/SPEED.md](docs/SPEED.md): how time from prompt to done is measured, where it goes, what the app changed, and what it cannot speed up
- [docs/MODEL-ADAPTATION.md](docs/MODEL-ADAPTATION.md): how models are read from each provider, profiled, probed, learned from, repaired and routed by what works
- [docs/PLAN.md](docs/PLAN.md): what upstream built and in what order
- [NOTICE.md](NOTICE.md): what the fork changes and how upstream's work is taken in
- [CLAUDE.md](CLAUDE.md) and [AGENTS.md](AGENTS.md): the working agreement for anybody, human or agent, changing this repository

The gateway and the agents:

- [docs/GATEWAY.md](docs/GATEWAY.md): the embedded gateway
- [docs/AGENTS-INTEGRATION.md](docs/AGENTS-INTEGRATION.md): how each agent CLI is detected, what it needs and how it is routed through the gateway
- [docs/PROTOCOL.md](docs/PROTOCOL.md), [docs/CODEX.md](docs/CODEX.md), [docs/GROK.md](docs/GROK.md), [docs/ANTIGRAVITY.md](docs/ANTIGRAVITY.md), [docs/PI.md](docs/PI.md), [docs/KILO.md](docs/KILO.md), [docs/OPENCODE.md](docs/OPENCODE.md), [docs/ACP-AGENTS.md](docs/ACP-AGENTS.md): each harness's protocol as measured
- [docs/NATIVE-AGENT.md](docs/NATIVE-AGENT.md): the built-in agent, its tools, their limits and the web switch
- [docs/ACCOUNT-POOL.md](docs/ACCOUNT-POOL.md): several Claude accounts as one pool
- [docs/MCP-HUB.md](docs/MCP-HUB.md), [docs/SKILLS.md](docs/SKILLS.md), [docs/PRESETS.md](docs/PRESETS.md): MCP servers, skills and plugins, launch presets and Quick Launch

Working with several agents:

- [docs/BRIDGE.md](docs/BRIDGE.md): the MCP bridge and which callers may call what
- [docs/IDLE-ARCHIVE.md](docs/IDLE-ARCHIVE.md): archiving workspaces nobody has used, only when nothing would be lost
- [docs/COMMAND-LINE.md](docs/COMMAND-LINE.md): the `uplinkdev` command, which drives the app from a shell
- [docs/ORCHESTRATION.md](docs/ORCHESTRATION.md): leads, workers and the review loop
- [docs/QUEUE.md](docs/QUEUE.md): the overnight queue and the Fleet window
- [docs/DECISIONS.md](docs/DECISIONS.md): an agent asking the owner to decide, and the answer coming back
- [docs/REFERENCES.md](docs/REFERENCES.md): links from a workspace to its issues, requests and Jira keys
- [docs/AUTOMATIONS.md](docs/AUTOMATIONS.md): scheduled automations that add tasks to the queue
- [docs/CHAT-SEGMENTS.md](docs/CHAT-SEGMENTS.md): one chat run by several agents in turn, and the hand-off
- [docs/SIDE-CONVERSATIONS.md](docs/SIDE-CONVERSATIONS.md): side conversations
- [docs/COMPUTER-USE.md](docs/COMPUTER-USE.md), [docs/VISUAL-CHECKS.md](docs/VISUAL-CHECKS.md): computer use and before and after pictures
- [docs/GITLAB.md](docs/GITLAB.md), [docs/BITBUCKET.md](docs/BITBUCKET.md): the forges beside GitHub
- [docs/DIAGNOSTICS.md](docs/DIAGNOSTICS.md): listening ports and memory, traced to the workspace that started them
- [docs/CATALOGUE.md](docs/CATALOGUE.md): the catalogue of MCP servers, plugins and skills packs, each added in one step

The window:

- [docs/PROFILES.md](docs/PROFILES.md): the groups of projects the window shows one at a time
- [docs/PREVIEW-APPS.md](docs/PREVIEW-APPS.md): the preview app every worktree can build, and how it
  and the `make dev` copy stay apart from the app you are running
- [docs/LIQUID-GLASS.md](docs/LIQUID-GLASS.md): where the window uses Liquid Glass, the window background choices, and how to photograph them
- [docs/EDITOR.md](docs/EDITOR.md), [docs/MENUS.md](docs/MENUS.md), [docs/CRASH-REPORTING.md](docs/CRASH-REPORTING.md): the code editor, the menus, crash reporting
- [RELEASING.md](RELEASING.md): signing, notarising and publishing a release

## Testing

```sh
make lint && make swiftlint && make build && make test && make test-browser
```

`Tests/CoreTests` depends on `Core` alone, which never imports a UI framework, so a decision
that needs a test lives there rather than in a view. `Tests/BrowserScriptTests` loads fixture HTML
into an offscreen `WKWebView` to check the scripts the browser tools inject.

`make test` runs the Core suite through `./Tools/test-core.sh`, which mirrors the core sources
into a package with no app target; pass a suite name to run one, as in
`./Tools/test-core.sh DiffParser`. A green suite does not prove the app compiles, and neither
suite compiles the other, which is why `make build` and `make test-browser` are in the line too.

## Changelog and roadmap

What each UplinkDev release changes is written in its
[release notes](https://github.com/UplinkSwitchLLC/uplinkdev/releases). [CHANGELOG.md](CHANGELOG.md)
is upstream's history up to the fork, kept as it was written. What is being worked on next is in
[ROADMAP.md](ROADMAP.md).

## Contributing

Please see [CONTRIBUTING.md](CONTRIBUTING.md) for details.

Questions and ideas go to [Discussions](https://github.com/UplinkSwitchLLC/uplinkdev/discussions),
and everyone taking part follows the [Code of Conduct](CODE_OF_CONDUCT.md).

## Security Vulnerabilities

Please review [our security policy](SECURITY.md) on how to report security vulnerabilities.

## Credits

UplinkDev exists because of the app Akira Foundation built:

- [Kidiatoliny](https://github.com/kidiatoliny) and Akira Foundation, who wrote it
- [Everyone who contributed upstream](https://github.com/akira-foundation/unified-dev-swift/graphs/contributors)
- [Everyone who contributed to UplinkDev](https://github.com/UplinkSwitchLLC/uplinkdev/graphs/contributors)

## Licence

GNU Affero General Public License v3. See [LICENSE](LICENSE), and
[LICENSE-THIRD-PARTY.md](LICENSE-THIRD-PARTY.md) for what is vendored.

Unless you explicitly state otherwise, any contribution intentionally submitted for inclusion in
this project by you shall be licensed under the same terms, without any additional terms or
conditions.
