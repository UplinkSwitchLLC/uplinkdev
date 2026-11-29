# Scheduled automations

An automation runs an agent on a schedule across the owner's projects without anybody starting it:
a nightly dependency bump, a morning triage, a weekly audit. It is a schedule that adds a task to the
overnight queue (`docs/QUEUE.md`), so every run gets the queue's limits, verification command and
morning briefing (retries and review are not set by an automation yet, see below). There is no second runner. The idea was inspired by other tools.

## Design note

| Part | Where |
| --- | --- |
| The automation, its schedule, the parser and the words for it | `Sources/Core/Automation/Automation.swift`, `AutomationSchedule.swift`, `AutomationCron.swift`, `AutomationTimes.swift`, `AutomationScheduleTrouble.swift` |
| The decision per pass (due, missed, held, skipped) | `AutomationScheduler.swift`, pure |
| The clock: a pass every 60 seconds, the wake hold, Run Now | `AutomationKeeper.swift`, an actor with an injectable clock |
| Run history | `AutomationRun.swift`, `AutomationRunLog.swift` |
| Saving | `AutomationStore.swift` (`automations.list`) and `AutomationRunLog` (`automations.runs`), both through `Store.updateSetting` |
| The editor's draft and the Fleet window's list | `AutomationDraft.swift`, `AutomationUpcoming.swift` |
| Bridge tools | `Sources/Core/Bridge/AutomationReadTools.swift`, `AutomationEditTools.swift` |
| The app's model | `Sources/UplinkDev/State/AutomationModel.swift`, started beside the Fleet model |
| The settings page | `Sources/UplinkDev/Views/Chrome/Settings/AutomationsSettingsView.swift`, `AutomationEditor.swift` |

No table and no migration. Settings keys:

| Key | Holds |
| --- | --- |
| `automations.list` | JSON array of `Automation` |
| `automations.runs` | JSON array of `AutomationRun`, oldest first, at most 100 per automation |

## An automation

`Automation` holds an `AutomationID`, a name, the project (`RepoID`), the prompt, the launch (a preset by
name, or agent, model, effort and permission mode: the queue's own `QueuedLaunch`), a base branch, an
optional verification command, whether to open a draft pull or merge request when green, the schedule,
a time zone identifier, whether it is switched on, the missed run grace in minutes (720 by default, at
most a week), when it was made, its next run and its last run.

## Schedules

| Written | Means |
| --- | --- |
| `hourly :15` | every hour at that minute |
| `daily 07:30` | every day |
| `weekdays 07:30` | Monday to Friday |
| `weekly mon,fri 07:30` | the days named |
| `30 7 * * 1-5` | a five field cron expression: minute, hour, day of month, month, day of week |

Cron fields take `*`, numbers, lists (`1,15`), ranges (`1-5`) and steps (`*/15`, `10-20/5`, `5/10`). Day
of week runs 0 to 7, with both 0 and 7 meaning Sunday. When both day fields are restricted, a day
matching either one counts, the classic cron rule. Otherwise, as in classic cron, a day field starting
with `*` (`*` or `*/2`) switches the rule to both fields having to match. Names
of days and months are not read in cron fields. A schedule that cannot be read is refused with a
sentence naming the field and why.

Each schedule has words: "Weekdays at 07:30, America/New_York", "At 07:00, on Monday to Friday".

`next(after:in:)` works on the wall clock of the automation's own time zone through `Calendar`. On the
day the clocks go forward, a wall time that does not exist (02:30 in New York) runs at the first valid
minute after it (03:00). On the day they go back, a repeated wall time (01:30) runs once, at its first
occurrence. Both are tested in America/New_York.

## Each pass

The keeper runs `AutomationScheduler.decide` every 60 seconds. For each automation:

- **Not due**: its next run is still ahead.
- **Due**: the latest occurrence at or before now is within the grace. One run is recorded for that
  occurrence and the next run moves past now. However many occurrences passed while the Mac slept,
  one pass makes one run.
- **Missed**: the latest occurrence is older than the grace. A skipped run is recorded and the
  schedule moves on; nothing is queued.
- **Held**: for two minutes after the Mac wakes (`NSWorkspace.didWakeNotification`), nothing runs, so
  the network and the agents' sign-ins can come back first.
- A switched off automation, or one whose project is gone or hidden, records a skipped run with the
  reason instead of starting, and its schedule moves on.

The next run is written before the task is added, and only when the stored automation is the one that
was read, so an edit made during a pass is not overwritten and two passes cannot both start the same
occurrence.

## The hand off to the queue

A run adds a `QueuedTask` with the automation's project, prompt, launch, base branch, verification
command and draft request flag, added by the owner, with `automation` set to the automation's id. That
optional field is the only change to the queue's task, so a queue saved before it decodes unchanged.
The planner starts such a task even outside the queue's nightly window, because a schedule is the
owner saying when; every other halt (failure breaker, spend ceiling, gateway budget) still holds it.
A refusal from the queue is recorded as a failed run with its sentence.

Retries are 0 and there is no review pass: an automation has no fields for them yet.

## Run now

From the settings page, `automation_run_now` or `uplinkdev auto run`. It ignores the schedule, leaves
the next run where it is, and still goes through the queue. It works on a switched off automation too,
since the owner asked for that one run; a project that is gone records a skipped run and refuses.

## Bridge tools

| Tool | Roles |
| --- | --- |
| `automation_list` | workspace and owner, read only, scoped to the caller's profile the way `workspace_list` is |
| `automation_runs` | workspace and owner, read only, same scope |
| `automation_create`, `automation_update`, `automation_delete`, `automation_run_now` | owner only |

An agent in a workspace can never schedule unattended agents: the four tools that change or run an
automation are not served to a workspace and refuse one that calls the handler anyway
(`AutomationToolsTests`).

## Command line

| Verb | Tool |
| --- | --- |
| `uplinkdev auto list` | `automation_list` |
| `uplinkdev auto runs <automation>` | `automation_runs` |
| `uplinkdev auto add --name ... --project ... --prompt ... --schedule "weekdays 07:30"` | `automation_create` |
| `uplinkdev auto rm <automation>` | `automation_delete` |
| `uplinkdev auto run <automation>` | `automation_run_now` |
| `uplinkdev auto enable <automation>`, `auto disable <automation>` | `automation_update` with `enabled` |

An automation is named by its id or by its name.

## The app

Settings, Automations (View menu, Automations…, `⌥⌘A`): each automation with its project, schedule in
words, next run, last outcome, a switch, and Run Now, Edit, History and Delete. The editor takes the
project, prompt, launch (a preset, or agent and model), base branch, schedule (a preset or a cron field
with its words and the next three runs, live), time zone, verification command, draft request, grace
and the switch. The Fleet window's Queue tab lists the automations that run before 08:00 the next
morning.

Photographs: `docs/previews/automations/`, made by `--automation-probe <dir>` from a debug build.

## Not verified without a night

- No automation has run against a real agent: the keeper is tested with the real queue runner and fake
  effects, and the wake hold with an injected clock.
- The wake notification was not observed on this Mac in a test.
