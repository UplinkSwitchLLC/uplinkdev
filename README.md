<p align="center">
  <img src="assets/banner.svg" alt="UplinkDev" />
</p>

UplinkDev is Uplink Switch LLC's fork of [akira-foundation/unified-dev-swift](https://github.com/akira-foundation/unified-dev-swift)
by Akira Foundation, under the same AGPL-3.0 licence. See [NOTICE.md](NOTICE.md) for what the fork
changes and how upstream's work is taken in.

A native macOS app for running coding agents in git worktrees, with its own model gateway inside.

Every piece of work gets a workspace, and a workspace is a real worktree on disk with its own
branch. One agent runs in it, with its own terminal and its own diff, and nothing it does reaches
the branch anybody else is on. Several run at once.

One window holds all of it: a sidebar of projects and their workspaces, the agent's transcript in
the centre, a terminal below it, and an inspector on the right with the diff, the files, the pull
or merge request, the gateway's traffic and the visual checks.

It is all Swift, SwiftUI and AppKit. There is no web view in the app's own chrome and no second
process to install or keep running.

## What is in it

- **An embedded gateway.** A loopback server inside the app that holds provider keys in the
  Keychain, names models, routes with fallbacks and keeps a conversation on the provider that
  answered it, translates between OpenAI Chat Completions, OpenAI Responses, Anthropic Messages and
  Gemini, counts what each workspace spent against a daily budget, and shows every request in the
  Wire tab. It forwards what it was given: no prompt is added and nothing is shortened.
- **Ten harnesses behind one transcript.** Claude Code, Codex, Grok, Antigravity, Cursor, OpenCode,
  Pi and Kilo are driven through their own protocols; the UplinkDev Agent is built in and needs no
  CLI; any other ACP agent can be registered. Each can run on its own login or through the gateway.
  Several Claude accounts form a pool that picks the least used and moves on when one is limited.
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
- **GitHub, GitLab and Bitbucket.** Requests, checks and job logs through `gh`, `glab` and `bkt`.
- **Computer use, gated.** An agent can see and act in another app's window only after the owner
  turns it on for that workspace and ticks the apps. A fixed list of apps is never reachable, an
  indicator shows while it is on, and `⌘⎋` stops it everywhere. Before and after pictures of a page
  or a window sit beside the diff and go into the request's description.

## Building it

macOS 26 and an Apple silicon Mac, Xcode 26 for the toolchain, Swift 6.2, SwiftPM, language mode 6.
There is no Xcode project and that is deliberate, for reasons written out in [CLAUDE.md](CLAUDE.md).
Open `Package.swift` in Xcode and it builds, runs, debugs and previews.

```sh
git clone https://gitlab.com/uplinkswitch/uplinkdev.git
cd uplinkdev
make build
make app
```

`make app` prints where it left `UplinkDev.app`, under `.build`. Everything real is a script in `Tools/`, and `make`
with no target lists them. The fork publishes no releases, so the daily update check is off unless
it is switched on in Settings. The agent CLIs are not bundled: install the ones you want and the
app finds them.

To begin with every project already in place, grouped by profile:

```sh
.build/out/Products/Debug/UplinkDev.app/Contents/MacOS/UplinkDev --seed-projects projects.json
```

[docs/PROFILES.md](docs/PROFILES.md) has the file's format.

## Documentation

How it is built:

- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md): the boundaries between Core, the app and the bridge, what the fork adds and where, state and concurrency, the database
- [docs/PERFORMANCE.md](docs/PERFORMANCE.md): what eight streaming workspaces cost, and how to measure it again
- [docs/PLAN.md](docs/PLAN.md): what upstream built and in what order
- [NOTICE.md](NOTICE.md): what the fork changes and how upstream's work is taken in
- [CLAUDE.md](CLAUDE.md) and [AGENTS.md](AGENTS.md): the working agreement for anybody, human or agent, changing this repository

The gateway and the agents:

- [docs/GATEWAY.md](docs/GATEWAY.md): the embedded gateway
- [docs/AGENTS-INTEGRATION.md](docs/AGENTS-INTEGRATION.md): how each agent CLI is detected, what it needs and how it is routed through the gateway
- [docs/PROTOCOL.md](docs/PROTOCOL.md), [docs/CODEX.md](docs/CODEX.md), [docs/GROK.md](docs/GROK.md), [docs/ANTIGRAVITY.md](docs/ANTIGRAVITY.md), [docs/PI.md](docs/PI.md), [docs/KILO.md](docs/KILO.md), [docs/OPENCODE.md](docs/OPENCODE.md), [docs/ACP-AGENTS.md](docs/ACP-AGENTS.md): each harness's protocol as measured
- [docs/NATIVE-AGENT.md](docs/NATIVE-AGENT.md): the built-in agent
- [docs/ACCOUNT-POOL.md](docs/ACCOUNT-POOL.md): several Claude accounts as one pool
- [docs/MCP-HUB.md](docs/MCP-HUB.md), [docs/SKILLS.md](docs/SKILLS.md), [docs/PRESETS.md](docs/PRESETS.md): MCP servers, skills and plugins, launch presets and Quick Launch

Working with several agents:

- [docs/BRIDGE.md](docs/BRIDGE.md): the MCP bridge and which callers may call what
- [docs/ORCHESTRATION.md](docs/ORCHESTRATION.md): leads, workers and the review loop
- [docs/QUEUE.md](docs/QUEUE.md): the overnight queue and the Fleet window
- [docs/CHAT-SEGMENTS.md](docs/CHAT-SEGMENTS.md): one chat run by several agents in turn, and the hand-off
- [docs/SIDE-CONVERSATIONS.md](docs/SIDE-CONVERSATIONS.md): side conversations
- [docs/COMPUTER-USE.md](docs/COMPUTER-USE.md), [docs/VISUAL-CHECKS.md](docs/VISUAL-CHECKS.md): computer use and before and after pictures
- [docs/GITLAB.md](docs/GITLAB.md), [docs/BITBUCKET.md](docs/BITBUCKET.md): the forges beside GitHub

The window:

- [docs/PROFILES.md](docs/PROFILES.md): the groups of projects the window shows one at a time
- [docs/PREVIEW-APPS.md](docs/PREVIEW-APPS.md): the preview app every worktree can build, and how it
  and the `make dev` copy stay apart from the app you are running
- [docs/WINDOW-GROUND.md](docs/WINDOW-GROUND.md): the Liquid Glass behind the main window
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

## Changelog

Please see [CHANGELOG.md](CHANGELOG.md) for what has changed recently. The changelog is generated
from conventional commits via [git-cliff](https://git-cliff.org) on every release tag.

## Contributing

Please see [CONTRIBUTING.md](CONTRIBUTING.md) for details.

## Security Vulnerabilities

Please review [our security policy](SECURITY.md) on how to report security vulnerabilities.

## Credits

- [Kidiatoliny](https://github.com/kidiatoliny)
- [All Contributors](https://github.com/akira-foundation/unified-dev-swift/graphs/contributors)

## Licence

GNU Affero General Public License v3. See [LICENSE](LICENSE), and
[LICENSE-THIRD-PARTY.md](LICENSE-THIRD-PARTY.md) for what is vendored.

Unless you explicitly state otherwise, any contribution intentionally submitted for inclusion in
this project by you shall be licensed under the same terms, without any additional terms or
conditions.
