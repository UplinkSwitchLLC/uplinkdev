# Lead, workers and a reviewer

One workspace's agent can run a small team over the bridge: start workers in workspaces of their own,
each on its own branch and on whichever harness and model suits the part, watch them without asking
them anything, run their tests itself, and have a different model review a worker's diff and send the
findings back until the review is clean. This document is the pattern and the five tools that make it.
`docs/BRIDGE.md` is the bridge they are part of: who may call what, how a caller is identified, what is
fenced as untrusted.

The code is in `Sources/Core/Bridge/` (the tools and the pure rules they call) and
`Sources/Core/Orchestration/` (the review: findings, the reply parser, the prompts, the loop and its
driver). The app's half is `ReviewPassModel` in `Sources/UplinkDev/State/` and the Reviews section of
the inspector's Tasks tab.

## The pattern

1. **The lead** is any workspace chat, usually a project's orchestrator. It splits the work and calls
   `workspace_start` once per part, naming the agent, model, effort and permission mode for each, or a
   saved preset. With `notify_when_done` (always, for an orchestrator) UplinkDev tells the lead when a
   worker's first turn comes to rest.
2. **Workers** are ordinary workspaces whose row names the lead as their parent. They cannot start
   workspaces of their own.
3. **Watching** is `workspace_status` (one structured answer) and `workspace_run` (run the tests in the
   worker's worktree and read the output). `workspace_say` sends a follow-up, `workspace_diff` reads the
   diff, `chat_read` reads the conversation.
4. **Review** is `review_start` on a worker. UplinkDev starts a reviewer of another model as a child
   workspace of the lead, loops findings between the two, and reports to the lead once. `review_status`
   follows it, `review_stop` ends it.
5. The lead merges with `workspace_merge` (owner only) or reports to the owner, and archives what it
   started with `workspace_archive`.

**Decisions.** A worker that reaches a choice that is the owner's asks it with `decision_ask` rather
than guessing, and its chat waits on the owner until the answer arrives as a message. The lead sees
its workers' open decisions with `decision_list` and may answer them with `decision_answer`, which a
workspace can do only when it is an orchestrator and only for the workspaces it started; `workspace_status` reports the chat as waiting on
a decision. `docs/DECISIONS.md` is the whole of it.

## workspace_start: the rest of a launch

| Argument | What it does |
| --- | --- |
| `agent` | Any of `AgentKind.runnable`: `claudeCode`, `codex`, `grok`, `antigravity`, `openCode`, `pi`, `kilo`, `native`, `custom` |
| `model` | Passed through as written. `gateway:<name>` routes through the embedded gateway; a custom agent's model is `<agentID>::<model>` |
| `effort` | `low`, `medium`, `high`, `xhigh` or `max` where the model offers them; resolved against the model's own list by `DefaultBackend.effort` |
| `permission_mode` | A `PermissionMode` raw value: `plan`, `auto`, `acceptEdits`, `autoReview`, `bypassPermissions`. Held to the ceiling below |
| `preset` | The name of a saved preset (`ModelPresetList`, case folded). Its agent, model, effort and mode fill whatever the call leaves out |

Anything left out is inherited from the calling chat, as before. An explicit argument wins over the
preset's field; when the agent named differs from the preset's, the preset's model and effort are not
used (they belong to another harness) and the answer's note says so (`WorkspaceStartPreset.apply`).

The model is checked against the harness's own list (`WorkspaceModelCheck`): Claude Code against the
composer's catalogue plus the gateway's models, the others through `AgentModelSource`. OpenCode and
custom agents list their models only when asked (`AgentModelMemory.listedOnRequest`), so a model not in
their list is passed through with a note in the answer rather than refused. Everywhere else an unlisted
model is refused with the list.

### The permission rule for children

`ChildPermissionCeiling` decides, and it is one rule with a table test:

| Caller | May start a child in |
| --- | --- |
| The owner's own client (no chat) | Any mode |
| A project's orchestrator whose project has **Run commands without asking** on | Any mode |
| Any other chat, Ask chats included | A mode no wider than its own |

Width is a rank: `plan` is 0; `auto`, `acceptEdits` and `autoReview` are 1; `bypassPermissions` is 2.
The requested mode is first mapped to what the child's harness does with it (`nearest(on:)`, so `plan`
asked of Codex is its read only `auto`) and then compared with the caller's own mode.

Why this rule: `workspace_start` is self-approved, which is only defensible while UplinkDev has decided
everything a person would weigh. Inheriting the caller's mode was the old behaviour and the safe one,
and a child narrower than its caller costs nothing. A child wider than its caller is an escalation a
chat could otherwise reach with no prompt at all, because the start never asks. The two exceptions are
the two callers the owner has already given that authority: their own client, where they are typing,
and an orchestrator they explicitly allowed to run commands unasked. The middle modes count as one
step because they mean different things on different harnesses (Codex's `auto` is read only, Claude's
`auto` runs what its classifier allows), so ordering them against each other would be a guess.

## workspace_status

`{workspace?}`. Self-approved, both roles, served for the workspaces `workspace_diff` reads.
`WorkspaceStatusReport.assemble` builds one object:

- `state`, `setup_state`, `orchestrator`, `started_by`, `project`, `updated_at`
- `chats[]`: id, title, agent, model, effort, permission mode, `state` (`idle`, `running`, `waiting`,
  `failed`, `cancelled`), `waiting_on` (`permission` or `question`, the tool and the ask's summary),
  `questions`, `queued_messages`, `turns` (result rows), `cost_usd`, `last_turn` (subtype, `is_error`,
  stop and terminal reason, `stop_cause` `usage_limit` or `other`, `num_turns`, duration, `ended_at`)
- `cost_usd` and `queued_messages` for the whole workspace
- `tree`: files, additions, deletions against the base (as the review pane counts them), `ahead`,
  `behind`, `dirty`; or `tree_note` when the worktree is not on disk or git fails
- `pull_request`: the forge's pull or merge request with its checks, as `workspace_list` with
  `include_github` reports it, cached for a minute; `null` when there is none

Another workspace's answer is fenced as untrusted content. Cost: git reads and one forge call.

## workspace_run

`{workspace?, command, timeout_seconds?}`. Both roles. Never self-approved: it executes code, so it asks
the owner like a shell command unless they granted it. Codex raises no approval request for an MCP
tool call, so from a Codex lead, or any harness that does not ask before a bridge tool, it is refused
unless that chat already runs commands unasked (Bypass permissions, or an orchestrator allowed to). See
`WorkspaceRunConsent` and `docs/QUEUE.md`.

| Caller | Target | Answer |
| --- | --- | --- |
| Owner's client | Any active workspace | Runs |
| A workspace | Its own | Runs, unless it is the project's orchestrator |
| A workspace | One whose row names it as parent | Runs |
| A workspace | A sibling or anything else | Refused |
| Anyone | An archived workspace | Refused |

`WorkspaceChildAuthority.decide` is that table. It runs `{ command } 2>&1` through `Shell` with zsh,
the worktree as its directory and the workspace's environment (`WorkspaceManager.environment`), for
`timeout_seconds` (default 600, at most 1,800); on timeout the process group is killed and the answer
says `timed_out`. Output past 8 MB fails the run. One run at a time per workspace (`WorkspaceRunGate`).
The answer carries `exit_status`, `duration_seconds`, `output` cut as `CheckFailureHandoff.excerpt` cuts
a failed check's log (first 40 and last 160 lines, 24,000 characters), `output_lines` and
`lines_not_shown`, fenced as untrusted because programs in the worktree wrote it.

The run is recorded in the target's most recent top level chat as a crew row
(`CrewMessage.Event.workspaceRun`) naming who ran it, the command, how it ended and the last twenty
lines. It is a row, not a delivery: the agent there is not interrupted and is not told.

## The review loop

### review_start

`{workspace?, reviewer?: {agent?, model?, effort?, preset?}, max_rounds?, focus?, allow_same_model?, nits_count?}`

Both roles. Not self-approved: it starts an agent and spends money. A workspace may review only its
own workspace or one it started (`WorkspaceChildAuthority.decide(.review, ...)`), and a workspace that
was itself started by an agent may not start a review, because the reviewer is a workspace it would be
starting. The reviewer must differ from the worker in agent or model (`ReviewSameModel`); a reviewer
with neither named takes the calling chat's agent and model, and is refused when those are the worker's
unless `allow_same_model` is passed.

It answers at once with the loop as `review_status` describes it. The reviewer workspace is started
through the same path `workspace_start` takes (`AgentWorkspaceLaunch`, so `WorkspaceStartAllowance`
counts it), as a child of the caller, on a new branch cut from the worker's branch (git allows one
worktree per branch, so the reviewer gets a throwaway branch at the worker's last commit), in `plan`
mode (Codex's nearest is its read only mode), with the review prompt as its task.

### What the reviewer is asked

`ReviewerPrompt.first` is the whole prompt, visible in the reviewer's chat like any message. It says
to change nothing, names the worker's live worktree for reading uncommitted files, gives the task the
worker was given (its chat's first message), the `focus`, the worker's diff from
`HandoffWorktree.readVerbatim` (status, `git diff HEAD`, untracked files as additions and the branch's
diff against its base; cut at 400,000 characters with a pointer to `workspace_diff`), and the JSON
shape. Later rounds are `ReviewerPrompt.again` in the same chat, so its conversation carries the
history.

The reply ends with one fenced block:

```json
{
  "verdict": "clean" or "findings",
  "findings": [
    {
      "file": "path/relative/to/the/worktree.swift",
      "line": 42,
      "end_line": 44,
      "side": "new",
      "severity": "blocker" or "major" or "minor" or "nit",
      "title": "One line saying what is wrong",
      "body": "Why it is wrong and what it breaks",
      "suggestion": "Optional: the code or the change you would make",
      "context": false
    }
  ]
}
```

`ReviewReplyParser` reads it strictly. Prose before the block is ignored; of several blocks the last
one fenced as `json` counts, or failing that the last whose body is an object. `end_line`, `side`
(default `new`), `body`, `suggestion` and `context` may be missing; `file`, `line`, `severity` and
`title` may not, and a finding missing one makes the reply unreadable, with the reason. A path with an
`a/`, `b/` or `./` prefix, or absolute inside the worker's worktree, is taken as the diff's own path. A
finding whose file is not in the diff, or whose line is outside that file's hunks on the side it names
and which does not set `context`, is set aside and listed in `rejected_findings`; when every finding
is set aside the reply is unreadable. `clean` with findings, or `findings` with none, is unreadable.

### What the worker gets

`ReviewKickback` turns each finding into a `ReviewComment` on its file, side and line (anchored in the
worktree's file, or in the diff's hunk for the removed side), its body led by the reviewer's name and
the severity, and composes them through `ReviewTurn.compose` with the review prompt template the owner
uses. The message is queued in the worker's chat as an owner turn, so the worker reads it exactly as it
reads the owner's own review comments and the transcript draws it as review chips.

### The loop

`ReviewLoop` is a value type with a table test.

| State | Event | Next | Effect |
| --- | --- | --- | --- |
| `waitingForWorker(0)` | `reviewRequested` or `workerFinished` | `waitingForReviewer`, round 1 | start the reviewer |
| `waitingForReviewer` | `reviewerReplied(clean)` | `clean(round)` | report, archive |
| `waitingForReviewer` | `reviewerReplied(findings)` with only nits | `clean(round)` | report with the nits, archive |
| `waitingForReviewer` | `reviewerReplied(findings)` below the cap | `waitingForWorker(round)` | findings to the worker |
| `waitingForReviewer` | `reviewerReplied(findings)` at the cap | `stopped(roundLimit)` | report with the open findings, archive |
| `waitingForReviewer` | `reviewerReplied(unreadable)`, first time | unchanged | ask the reviewer again |
| `waitingForReviewer` | `reviewerReplied(unreadable)`, again | `stopped(unreadable)` | report, archive |
| `waitingForWorker(n)` | `workerFinished` | `waitingForReviewer`, round n + 1 | the new diff to the same reviewer |
| any live state | `cancelled`, `limitReached`, `reviewerFailed`, `workerFailed` | `stopped(reason)` | report, archive |
| `clean` or `stopped` | anything | unchanged | nothing |

`nits_count` makes nits count as findings. The cap is `max_rounds`, else the setting
`orchestration.reviewRounds`, else 3, held between 1 and 10.

`ReviewPass` is the driver: an actor in Core, started by the app once the window has loaded
(`ReviewPassModel.start`), woken by every change to the `sessions` and `workspaces` domains. A chat is at
rest when its workspace is not running setup, nothing is queued for it, it is not running or waiting on
the owner, and a result row has arrived after the point the loop sent its message. A failed result, a
cancelled chat, a chat or workspace gone, or the loop's message taken out of the queue before it was
delivered all end the loop with that reason.

Each loop is one JSON record under the settings key `orchestration.review.<id>` (`ReviewLoopID`), with
the ids listed under `orchestration.reviews` (the newest 200 are kept). The effect a transition chose is
written into the record before it is carried out and cleared after, so a restart in any state carries
out an unfinished effect again and otherwise picks up from the chats' rows. No table, no migration.

When the loop ends, the chat that started it gets one report (`CrewMessage.Event.reviewDone`): clean
after N rounds, or stopped and why, with the open findings fenced as the reviewer's words. The reviewer
workspace is archived through `AppModel.archive` with its safety checks and without deleting the branch;
a refusal is kept in `archive_trouble` and retried, up to three times, once the reviewer is at rest.

### review_status and review_stop

`review_status {review}` is self-approved and served to the chat that started the loop, the worker's
workspace and the owner. It answers with `state` (`waiting_for_worker`, `waiting_for_reviewer`, `clean`,
`stopped`), `state_line`, `round`, `max_rounds`, `stop_reason`, the worker and reviewer (workspace, chat,
agent, model, and cost: the worker's since the loop began, the reviewer's whole), `findings` of the last
round as structured JSON, `rejected_findings`, `reviewer_archived` and `archive_trouble`.

`review_stop {review}` is self-approved, because stopping only saves money, and served to the chat that
started the loop and the owner. Nothing more is sent to either agent, the lead is told, and the reviewer
is archived once at rest. A turn already running is not interrupted.

The owner sees every loop that involves the selected workspace, as lead, worker or reviewer, in the
Reviews section at the top of the inspector's Tasks tab: state, round, reviewer and worker, the last
findings and Stop. `ReviewLoopSummary` holds every line of it.

## Limits

- `WorkspaceStartAllowance` counts reviewer workspaces like any other start: eight live children for a
  workspace, sixteen for an orchestrator, six starts in fifteen minutes from the owner's client.
- Nesting is one level: a worker or reviewer cannot start workspaces or reviews.
- `workspace_run`: one at a time per workspace, 600 seconds by default, 1,800 at most, 8 MB of output.
- Reviews: 10 rounds at most; one unreadable reply is asked again once per round.
- An Ask chat may start a review, but the end report goes only to a chat inside a workspace; the owner's
  client and Ask chats read `review_status` instead.

## The queue does this for you

`queue_add` puts a task in UplinkDev's own overnight queue, which does everything below without a lead
sitting on it: start, wait, verify, retry with the failing output, review, verify again, and open a
draft when the task asks. `queue_list` follows it and `queue_cancel` stops it. A project's orchestrator
may add tasks, each capped by its own permission mode; a draft pull request is the owner's to ask for.
`docs/QUEUE.md` is the whole of it.

## For a queue that runs tasks unattended

Start the worker with `workspace_start` (`notify_when_done` true, the harness, model, effort and
`permission_mode` the task needs, or a `preset`). When the notice says it finished, call `workspace_run`
on it with the verification command and read `exit_status`. When a review is wanted, call
`review_start` on the worker with a `reviewer` of another model, then wait for the `reviewDone` report
(or poll `review_status` until `state` is `clean` or `stopped`), and run the verification command once
more after a clean review, since the worker changed code in answer to it.
