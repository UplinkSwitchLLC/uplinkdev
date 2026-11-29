# Speed: from prompt to done

What "slow" means here is the agent's work, measured from the moment a message is sent to the moment
the task is done, not the window's frame rate (`docs/PERFORMANCE.md` is that). This document says how
it is measured, where the time goes, what the app changed, and what the app cannot make faster.

## The harness

Two halves, run against the same four tasks in `Tools/speed/tasks.json` on the same small Python
repository in `Tools/speed/fixture`, copied into a fresh git repository for every run:

| Task | What it asks | Checked by |
| --- | --- | --- |
| `ask` | read a file and answer one number | the answer |
| `edit` | a two-file change plus a new test, then run the tests | the tests pass and the function exists |
| `refactor` | rename a function everywhere, then run the tests | the tests pass and the old name is gone |
| `fanout` | three independent edits, in parallel where the agent can | the tests pass and all three are done |

**The bare CLI** (`Tools/speed/bench.py`) runs `claude`, `codex`, `pi` or `kilo` the way a person
would from a shell, timestamps every line it writes, and records time to the agent's first event, time
to first token, rounds, tool calls and the time spent waiting on them, the model's own time where the
agent reports it, tokens and prompt cache reads. `--variant clean` runs with an empty configuration
directory (no hooks, plugins, skills or user MCP servers); `--variant home` runs with the owner's own.

```shell
Tools/speed/bench.py --harness claude --variant home --model claude-haiku-4-5-20251001 \
  --key-file ~/.config/kilo/secrets/aiusage-client-key --out results.jsonl
Tools/speed/bench.py --table results.jsonl
```

**The app's own launch path** (`Tests/CoreTests/SpeedLiveTests.swift`, gated by `UD_LIVE_SPEED=1`)
starts the same tasks through `AgentRunner`, the runner a chat uses, with the launch settings and hub
MCP servers of a workspace setup file (`UD_SPEED_SETUP`), and records the CLI's output through
`Tools/speed/tee.py`. `UD_SPEED_PREWARM=<seconds>` starts the agent that long before the message is
sent, as a chat now does when the owner starts typing. `UD_SPEED_SNAPSHOT_REPO` times the turn
checkpoint snapshot on a copy of a real worktree. `UD_SPEED_GATEWAY=1` routes through the embedded
gateway, and `UD_SPEED_HARNESS=native` runs the built-in agent.

```shell
UD_LIVE_SPEED=1 UD_SPEED_KEY_FILE=~/.config/kilo/secrets/aiusage-client-key UD_SPEED_OUT=app.jsonl \
  UD_SPEED_SETUP=<workspace setup file> UD_SPEED_PREWARM=8 ./Tools/test-core.sh SpeedLive
Tools/speed/bench.py --from-app app.jsonl records.jsonl && Tools/speed/bench.py --table records.jsonl
```

Every record carries the load average when it was taken. A number taken with the load above about 8
says more about the machine than about the agent.

## Where the time goes

Measured 2026-11-29 between 03:20 and 04:50 UTC on this Mac, with the local proxy at
`127.0.0.1:14420` as the provider, `claude-haiku-4-5-20251001` for Claude Code and `gpt-6-astra` for
the others, one run per cell. Seconds; "first token" is from the moment the message is sent.

**Claude Code, bare CLI** (load 17 to 28)

| Task | Clean: total | Clean: first token | Owner's setup: total | Owner's setup: first token | Clean: rounds | Setup: rounds |
| --- | --- | --- | --- | --- | --- | --- |
| ask | 5.4 | 1.6 | 10.5 | 4.6 | 2 | 2 |
| edit | 18.8 | 1.6 | 35.2 | 4.3 | 5 | 13 |
| refactor | 21.7 | 1.8 | 27.1 | 3.6 | 5 | 6 |
| fanout | 12.9 | 1.5 | 17.6 | 2.8 | 4 | 4 |

**Claude Code through the app's runner**, with the workspace setup file's launch settings and its
five hub MCP servers (load 5 to 8)

| Task | Cold start: total | Cold: first token | Prewarmed: total | Prewarmed: first token | Cold: rounds | Prewarmed: rounds |
| --- | --- | --- | --- | --- | --- | --- |
| ask | 8.0 | 2.9 | 4.6 | 1.1 | 2 | 2 |
| edit | 26.4 | 2.1 | 26.9 | 1.0 | 12 | 16 |
| refactor | 13.2 | 2.4 | 30.0 | 1.1 | 5 | 16 |
| fanout | 14.3 | 2.2 | 13.1 | 1.0 | 4 | 4 |

The same comparison with the machine at load 90 to 105, which is how it was for most of the night:
a cold start took 4.6 to 5.9 seconds to the first event and 5.7 to 7.1 to the first token; started
ten seconds ahead, 0.6 to 0.9 and 1.6 to 1.9.

**Other harnesses, bare CLI, owner's setup**

| Task | Codex clean (load ~95) | Codex setup (load ~95) | Pi setup (load 38 to 60) | Kilo setup (load 41 to 56) |
| --- | --- | --- | --- | --- |
| ask | 20.0 | 19.1 | 29.5, 2 rounds | 23.6, answer not read |
| edit | 30.5 | 62.2 | 95.6, 7 rounds | 127.3, 9 rounds |
| refactor | 16.5 | 77.0 | 84.9, 6 rounds | 75.1, 5 rounds |
| fanout | 21.4 | not run | 91.3, 6 rounds | 106.0, 8 rounds |

Kilo is run with `--auto` (without it, it answers and edits nothing) and `--dir`, and `PWD` is set to
the task's repository for every harness: Kilo resolves its project from `PWD`, and without that it
edited the harness's own fixture instead of the copy. Kilo takes 13 to 20 seconds from start to its
first event, and in a sampled run 12.3 seconds passed between the end of one round and the start of
the next (the `between_rounds_s` field). Pi starts in under a second and spends little on tools (0.5
to 0.7 seconds a task); its time is the model's.

Read the totals with care: a single run's total moves with how many rounds the model chose (the
same refactor took 5 rounds once and 16 the next), so the rounds column is printed beside it. The
first-token column does not depend on the model's choices and is the clean measure of start-up.

### Where each second goes

- **The model.** The model's own time is most of every total (Claude Code reports it: 4.3 of 4.6
  seconds on the prewarmed `ask`, 11.3 of 13.1 on `fanout`). The app cannot shorten it; see below.
- **Start-up of the agent, on the first message of a chat** and after every Stop, idle retirement
  or change of model, effort or permission mode. With an empty configuration Claude Code starts in
  0.5 to 0.7 seconds; with the owner's plugins, skills, hooks and MCP servers 1.9 to 3.5 at load 26,
  and 3.4 to 5.6 at load 90. The hub servers the app adds make it 1.2 to 1.9 at load 7. It sat in
  front of the first token because the app started the process only when the message was sent.
  **Removed**: the process now starts when the owner begins typing (0.12 to 0.17 seconds left).
- **Hooks, on every tool call.** The owner's `PreToolUse` and `PostToolUse` hooks run a Node
  script (`~/.config/opencode/plugins/unison/gate.mjs`) on every edit and command. Time spent
  waiting on tools went from 0.4 to 1.3 seconds a task with none to 2.3 to 3.3 with them at load
  26, and on the fan-out task at load 90 from 0.8 (hooks off) to 6.6 (all on), 2.3 without that one
  script and 6.1 without the Orca hooks. So that one gate is nearly all of it, and the Orca hooks
  (which do nothing outside Orca) are not. It is the owner's checkout-lock guard and belongs to his
  configuration, not the app, so the app leaves it as it is.
- **The owner's global instructions.** `~/.claude/CLAUDE.md` (16 KB, also Codex's `AGENTS.md`)
  makes every chat read the vault and the ledger before it starts, and the 148 skills and the MCP
  tool lists ride in every request: a round's prompt is about 45,000 tokens against 19,000 clean,
  and the agent takes more rounds (the `edit` task took 13 against 5). Codex with the same
  instructions took two to four times as long as clean on the editing tasks. This is the agent's
  setup, not the app; it is reported here because it is the largest single cost after the model.
- **The turn's checkpoint snapshot.** Every workspace turn takes a git snapshot before the prompt
  is sent and another after the result, and both sit on the path. On a copy of `uplinkswitch`
  (3,085 files) the old sequence of fifteen git processes took 0.37 to 0.41 seconds at load 7.6;
  the new one takes 0.19 to 0.21 at load 6.6 (first, cold run 0.22). **Halved**, below.
- **The app's own queue.** The send path has no fixed sleep or debounce: the delivery is written,
  claimed, snapshotted and written to the agent's input in series (`TranscriptModel.submit` to
  `AgentRunner.send`). Spawning took 0.04 to 0.19 seconds. Prompt caching held through the app:
  89 to 97 per cent of input was read from the cache on the multi-round tasks.


## What the app changed

- **Prewarm** (`RunnerPrewarm`, `AgentRunner.prewarm()`, `TranscriptModel.draft`): the first words
  typed into an empty composer build the chat's runner and start Claude Code without a prompt, so
  its start-up overlaps the typing. The send that follows writes to that process. Nothing is sent to
  the model until the owner sends; a prewarmed process that is never used is retired by the idle
  policy like any other. First token on a cold chat: 2.1 to 2.9 seconds to 1.0 to 1.1 at load 7,
  5.7 to 7.1 to 1.6 to 1.9 at load 100.
- **Snapshot** (`Git.captureSnapshot`): one `rev-parse` instead of two, the three refs written in
  one `update-ref --stdin` transaction instead of three processes, the two commits built at the same
  time, deletion in one process instead of three. About 0.4 to 0.2 seconds a snapshot, twice a turn.
- **Where the time went** (`TurnTimeReadout`): hovering a turn's "Completed in" shows how much was
  the model, over how many requests, how much was tools, hooks and start-up, and how much of the
  input the prompt cache served, so the next slow turn can be read without a harness.


## What the app cannot make faster

- **The model's own thinking and writing time**, which is most of every total. The app's part is
  to not add to it: the gateway relays streams chunk by chunk, keeps prompt-cache breakpoints, keeps
  a conversation on the provider that holds its cache, and (`docs/MODEL-ADAPTATION.md`) puts a
  rate-limited or out-of-credit route after the healthy ones instead of failing on it.
- **A slow provider.** Time to first byte is recorded per route and a failing route cools down;
  a provider that is merely slow but answering is still used, because moving a conversation costs
  its cache.
- **The owner's hooks and global instructions** (above). They are his, shared with every other
  harness and with Orca, and the app does not edit them.

