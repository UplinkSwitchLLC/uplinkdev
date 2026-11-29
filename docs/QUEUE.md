# The overnight queue and the Fleet window

The owner queues work before bed. UplinkDev starts each task in a workspace of its own, waits for the
agent, runs the task's verification command, sends a failing output back to the same chat, has another
model review it when asked, verifies again, and in the morning the Fleet window shows every finished
worktree with its test result, diff, cost and a button for a draft pull or merge request.

The code is `Sources/Core/Queue/` (the task, its lifecycle, the planner, the runner and every sentence of
the briefing), the bridge tools in `Sources/Core/Bridge/QueueTools.swift`, and the app's half in
`Sources/UplinkDev/State/FleetModel.swift`, `State/AppModel+Queue.swift` and `Views/Fleet/`.

## A task

`QueuedTask` holds: the project, the prompt, the launch (a saved preset by name, or an agent, model,
effort and permission mode), a base branch, `dependsOn` (other task ids), an optional verification
command with a time limit (default 600 seconds, at most 1,800), `maxRetries` (0 to 5), an optional review
(reviewer agent, model, effort or preset, and at most how many rounds), `openPullRequest` (off unless
set), who added it and, when an agent added it, that agent's own permission mode as a ceiling.

The preset is read through `ModelPresetList` by name when the task starts, and only its agent, model,
effort and permission mode are used (`WorkspaceStartPreset.apply`, the same as `workspace_start`).
Explicit fields win over the preset's.

## States

`QueuedTaskState` moves only through `QueuedTaskEvent` (`QueuedTaskLifecycle.swift`, table tested):

| State | Means |
| --- | --- |
| `queued` | Waiting for a slot |
| `waiting(on: dependencies)` | One or more tasks it depends on have not finished |
| `waiting(on: accountReset(at))` | Parked: every Claude account it could move to is at its limit |
| `running(workspace)` | The agent's turn is under way |
| `verifying(attempt)` | The verification command is running |
| `reviewing(round)` | A review loop (`ReviewPass`) is running on the workspace |
| `succeeded` | Verified green (and reviewed, when asked) |
| `failed(reason)` | The start was refused, the turn failed, or verification failed with no retries left |
| `blocked(reason)` | A task it depends on failed, was blocked or was cancelled |
| `cancelled` | The owner, or the agent that added it, cancelled it |

A failed, blocked or cancelled task can be run again from the queue; it starts from scratch.

## What runs next

`QueuePlanner.plan` is a pure function over the queue, the results and the moment. It:

1. settles dependencies: a dependant waits, starts once every dependency succeeded, and is blocked
   with the reason once one did not, transitively in one pass;
2. counts the occupied slots: every running, verifying or reviewing task, except one that has waited on
   the owner for longer than the owner wait;
3. refuses to start anything when the queue is halted: the gateway refused a turn for its daily budget,
   the failure breaker tripped, the night's spend reached its ceiling, or it is outside the time window;
4. otherwise resumes parked tasks whose reset has passed, and starts queued tasks in queue order, up to
   the free slots. A Claude Code task on a subscription is not started while every account in the pool
   is at its limit; tasks on other harnesses and on gateway models go ahead.

Adding a task refuses an unknown dependency and a cycle (`TaskQueue.add`).

## The runner

`QueueRunner` is an actor in Core, started by the app once the window has loaded and woken by every
change to sessions and workspaces and once a minute. Every effect goes through `QueueEffects`, so the
tests drive it with a fake:

- **Start**: through `AgentWorkspaceLaunch` and the app's `startWorkspaceForBridge`, the same path
  `workspace_start` takes, as the owner with origin `.user`: the owner queued it, so the agent start
  allowance does not apply; the queue's own concurrency does.
- **Wait**: `ChatRest` reads the chat as `ReviewPass` does: busy, waiting on the owner (a prompt, a
  question or an open decision), at rest, failed, stopped, gone.
- **Verify**: `WorkspaceRun.perform`, the function `workspace_run` uses, in the worktree with the
  workspace's environment, and the run recorded as the same crew row in the chat, by "The overnight queue".
- **Retry**: a failing run with retries left is sent back to the same chat as an owner message with the
  output cut the way `CheckFailureHandoff` cuts a log, and the queue waits for that turn and verifies
  again. It never starts over in a new workspace.
- **Review**: `ReviewPass.begin` as the owner, after a green run; when the loop ends the queue verifies
  once more, since the worker changed code in answer to it.
- **Finish**: the diff stat and cost are recorded, a draft is opened through `ForgePullRequests.create`
  when the task asks (GitHub branches are pushed first; glab pushes its own), and a notification is posted.

## What it will and will not do unattended

- It **never answers a permission ask, a question or a decision.** A task whose agent is waiting on one,
  an open `decision_ask` included (`docs/DECISIONS.md`), is marked as needing the owner, notified once, and after the owner wait (default 10 minutes) its slot goes to
  the next task. It carries on when the owner answers.
- It **never widens a permission mode.** The mode comes from the preset or the task; a task an agent
  added runs no wider than that agent's own mode (`QueuedTask.cappedMode`).
- It **never publishes** unless the task says so. `openPullRequest` is off by default, and a workspace
  caller cannot set it.

## Claude account failover

When a queued Claude Code turn stops on a usage limit, the pool's existing decision is taken with the
pool's rotation treated as `automatic` instead of `ask` for that chat (`QueueLimit.rotation`), so the
existing move happens: `AgentTurnRestart` to the next member with the interrupted turn re-sent. The queue
setting "Move a queued task to another Claude account when one hits its limit" (default on) is the
owner's consent, given by queueing the work. The runner waits for that move (`QueueLimit.decide`,
`awaitMove`) for up to five minutes. When every member is in cooldown, or the move does not happen,
the task is parked until the earliest reset and then sent `InterruptedTurnResume.instruction`. A task on
a `gateway:` model is never moved. A gateway 402 for the daily budget fails the task with the
gateway's sentence and halts the queue until the owner resumes it.

## Sleep

`SleepPrevention.reasons(runningAgents:queueIsWorking:)` adds the queue as one more reason the existing
rule counts: while any task runs, or one waits to run inside the time window and the queue is not
halted, the app holds `ProcessInfo.beginActivity` exactly as it does for a running agent, under the
same setting. With the lid closed the Mac still sleeps unless Keep Awake with the lid closed is on in
the menu bar (`KeepAwake`, unchanged); the Queue tab says which.

## Restart

On launch every running, verifying or reviewing task is reconciled (`QueueRecovery.decide`, table
tested): a running task whose chat is idle with nothing queued and no result since the queue's marker
is sent `InterruptedTurnResume.didNotFinishInstruction`; one whose turn ended while the app was
closing is picked up from its result; a verifying task runs its command again; a reviewing task follows
the same review loop, which `ReviewPass` recovers on its own; a task whose workspace or chat is gone
fails. A start in flight when the app quit is not recovered: the task is started again.

## workspace_run and harnesses that never ask

`AgentKind.asksBeforeBridgeTools` says whether the app sees a permission request for a bridge tool:

| Harness | Asks | How it was determined |
| --- | --- | --- |
| Claude Code | yes | The app's permission card is how every bridge tool off `BridgeToolApproval.selfApproved` is approved today |
| Antigravity | yes | Measured: an MCP tool on `mcpServers` "asked permission first" (`docs/ANTIGRAVITY.md`) |
| Built-in agent | yes | `docs/NATIVE-AGENT.md`: bridge tools ask in every mode but Bypass |
| Codex | no | Measured: Codex raises no approval request for an MCP tool call (`docs/ORCHESTRATION.md`) |
| Kilo | no | Its default rule for most tools is allow, and UplinkDev adds ask rules only for bash, edit and webfetch (`docs/KILO.md`) |
| Pi | no | No approval gate at all (`docs/PI.md`) |
| Grok, OpenCode, custom ACP | no | Not measured for MCP tools; assumed not to ask, so the safe answer is the refusal |
| Cursor | no | Not runnable here |

`WorkspaceRunConsent.decide` then allows `workspace_run` from a workspace caller without the owner only
when that chat could already run shell commands unasked (Bypass permissions, or an orchestrator whose
project has Run commands without asking on); keeps the existing approval for a harness that asks; and
refuses with a sentence saying how to allow it otherwise. Table tested for every kind and mode.

## Scheduled automations

An automation adds a task to this queue on a schedule, marked with the automation's id; such a task
starts even outside the time window. `docs/AUTOMATIONS.md` has the rest.

## Bridge tools

`queue_add`, `queue_list`, `queue_cancel` (`docs/BRIDGE.md`). The owner's client may always add; a
workspace only when it is a project's orchestrator, in its own profile's projects, with every task
capped by `ChildPermissionCeiling` and `open_pull_request` refused. A workspace lists and cancels only
the tasks it added.

## The Fleet window

View menu, Fleet (`⌥⌘L`), also in Quick Search. **Briefing**: since the time stored as "last seen"
(Mark all seen moves it), every task that finished and every workspace whose agent finished, newest
first, with the project and workspace, harness and model, the outcome, the test badge (passed, failed
with the exit status and a popover with the output tail, or not run), the diff stat (a click opens the
review pane), the cost (the session's own cost and the gateway's spend for the workspace, each named,
"unpriced" where the model has no price), the review result, and Open, Create Pull Request or Create
Merge Request (a confirmation with title, target branch and body, opened as a draft; disabled with the
reason when the project has no GitHub or GitLab remote, is on Bitbucket, or a request exists, in which
case the row shows it with its checks) and Archive. When the workspace has visual checks, their
report (`docs/VISUAL-CHECKS.md`) is the last section of the body, both here and on the draft the queue
opens by itself, with the pictures as paths in the worktree. Totals at the top. **Queue**: add, reorder, cancel,
run again, remove, live state per task, and the settings. **Decisions**: every open decision an agent
has asked the owner, answered from its card (`docs/DECISIONS.md`); View, Open Decisions opens the window
on it.

`FleetBriefing.pullRequestBody(task:result:extra:)` takes an optional extra section for a later report
(visual checks live in another branch).

## Settings keys

| Key | Holds |
| --- | --- |
| `queue.tasks` | JSON array of `QueuedTask`, in queue order; `automation` names the automation that added a task |
| `queue.settings` | `QueueSettings`: `maxConcurrent` (1 to 8, default 2), `window` (start and end hour, optional), `failureBreaker` (default 3), `spendCeiling` (dollars, optional), `movesOnLimit` (default true), `ownerWait` (seconds, default 600), `countingSince` (when the owner last resumed; the breaker and the spend count from it), `lastSeen` |
| `queue.result.<id>` | `QueuedTaskResult`: workspace, chat, attempts with exit status and output tail, review, costs, diff stat, pull request, notes |

No table and no migration.

## Not verified without a night

- No queued task has run against a real agent: the runner is tested end to end with fake effects.
- The gateway's budget stop is recognised by its sentence in the result's summary.
- The night's spend sums each task's session cost delta and the gateway ledger's spend for its
  workspace; a gateway model whose CLI also reports a cost may be counted twice.
- Sleep is held by the existing assertion; nothing here was tested overnight on battery or with the lid
  shut.
