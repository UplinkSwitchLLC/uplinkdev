# Decisions: an agent asks the owner, and waits for the answer

An agent that reaches a choice that is the owner's (which approach, may it delete something, ship now
or wait) should neither guess nor stop without a word. With `decision_ask` it puts a short question
with two to six options in front of the owner, gets an id back at once, and the answer arrives later
in the chat that asked, as a message that starts a turn there. It works the same on every harness,
including the ones with no question tool of their own (Codex, Pi, Kilo, OpenCode), and for queue tasks
running overnight with nobody watching. The behaviour was inspired by other tools; the design and the
code are this project's own.

## Design note

| What | Where |
| --- | --- |
| The decision, its options, answer and state | `Sources/Core/Orchestration/Decision.swift` |
| Validation of a question and its bounds | `DecisionRequest`, refusals in `DecisionRefusal` |
| Persistence, caps, pruning, the claim that makes an answer happen once | `DecisionBook` |
| Reading an answer as an option number, a label or text | `DecisionChoice` |
| Answering and expiring, through to the asking chat | `DecisionDesk`, the words in `DecisionMessage` |
| Who may list and answer | `DecisionReach` |
| Withdrawing decisions whose workspace or chat has gone | `DecisionTidy` |
| The card's words | `Sources/Core/Presentation/DecisionCardReading.swift` |
| Bridge tools | `Sources/Core/Bridge/DecisionAskTools.swift`, `DecisionAnswerTools.swift`, `DecisionToolSupport.swift` |
| The app's model | `Sources/UplinkDev/State/DecisionModel.swift`, `AppModel+Decisions.swift` |
| The card | `Sources/UplinkDev/Views/Decisions/DecisionCard.swift`, above the composer in `ChatPaneView` |
| The Fleet window's Decisions part | `Sources/UplinkDev/Views/Fleet/FleetDecisionList.swift` |
| The photographs | `Sources/UplinkDev/Design/DecisionsProbe.swift`, `docs/previews/decisions/` |

- **Settings key:** `decisions`, one JSON list of every decision, written only by `DecisionBook`
  through `Store.updateSetting`. No table and no migration.
- **Bridge tools:** `decision_ask`, `decision_status`, `decision_withdraw` (workspace role),
  `decision_list` and `decision_answer` (both roles).
- **Command line:** `uplinkdev decide list`, `decide show <id>`, `decide <id> <option>` with `--text`.
- **Menu:** View, **Open Decisions**, with no key.
- **Notification:** the event `decisionAsked`, with its own switch in Settings, Notifications.

## A decision

| Field | Bound |
| --- | --- |
| Question | 1 to 500 characters, counted as characters and as code points |
| Detail | optional, at most 4,000 |
| Options | 2 to 6, each a label of at most 80 characters on one line, unique ignoring case, and an optional description of at most 500 |
| Free text | `allow_text`, off unless asked for; an answer in words of at most 4,000 characters |
| Expiry | optional, 1 minute to 7 days; none by default |

A question, a detail, a label or a description holding Unicode tag characters or direction controls
is refused, for the reason `work_suggest` refuses them: the card would show the owner one text while
the agent meant another. A label holding a line break or another control character is refused.

The states are `open`, `answered` (the option, any text, when, and by whom: `owner`, or `lead` with
the lead's workspace id), `withdrawn` and `expired`. An open decision whose expiry has passed is
reported as `expired` at once and closed by the next sweep.

**Caps.** At most three open decisions per chat and ten per workspace; the next is refused with the
way out (wait, or withdraw one). Closed decisions are kept for 30 days and at most 500 of them, then
pruned on the next write. Open ones are never pruned.

## The answer arrives once

An answer is a claim followed by a delivery. `DecisionBook.claim` moves the decision from open to
answered inside one `Store.updateSetting` transform and records the id of the message it is about to
send, so of two answers racing, from two clients, from the owner and a lead, or two quick clicks, one
claims and the other is refused with "is answered". Only the claimant delivers.

The delivery is the one `workspace_say` makes: a `WorkspaceMessage` put in the asking chat by
`AppModel.deliverWorkspaceMessage`, which queues it with `Store.enqueueWorkspaceMessage` and drains
the chat, so the agent's turn starts. Its `replySessionID` is the asking chat, so it lands there and
not in whichever chat is active. An answer from the owner (the card, the Fleet window, the bell, the
command line or Ask) comes from the owner's own client and carries the owner's authority; an answer
from a lead comes from the lead's workspace and carries the owner's authority the way any message
inside one profile does. The words name the decision, give the option by number and any note, and
tell the agent to carry on. They do not repeat the question or the labels: those are the agent's own
words, and repeating them inside a message that carries the owner's authority would turn whatever an
agent wrote into the question into something that reads as the owner's instruction.

When the delivery is refused (the workspace is gone, or the chat cannot be opened) the claim is
undone and the decision is open again, so nothing is lost and the owner can answer once more. A quit
between the claim and the delivery is settled at the next launch, before the bridge listens:
`DecisionBook.recover` looks for the message by its id and marks the decision delivered when it
exists, or opens it again when it does not.

While a claim is out and not yet delivered, the asking chat counts as busy, not at rest, so the queue
cannot read the moment between the claim and the queued message as the end of the task.

## Withdrawn and expired

`decision_withdraw` takes back an open decision of the caller's own workspace; nothing is delivered.
A decision whose workspace is archived or gone, or whose chat is archived, is withdrawn by
`DecisionTidy`, which runs on every `decision_list` and on the app's sweep.

The app sweeps every 30 seconds (`DecisionModel.sweepInterval`). An open decision past its expiry is
claimed as expired and the asking chat is told once, from the owner's client, that nobody chose: do
what can be done safely and undone without the answer, otherwise stop and say what it waits for. An
expiry that cannot be delivered leaves the decision expired rather than reopening it.

## Who may answer

| Caller | Lists and answers |
| --- | --- |
| The owner's own client, the command line, an Ask chat | Every open decision in the caller's profile (`BridgeProfileScope`) |
| An orchestrator workspace | The decisions of workspaces whose row names it as their parent, as `WorkspaceChildAuthority` reads it for `workspace_run` |
| Any other workspace | None, even for workspaces it started: only the owner or an orchestrator answers |
| A workspace, its own decisions | Never: it reads them with `decision_status` and may withdraw them |

A decision out of reach is answered exactly as one that does not exist, with the same sentence, so a
refusal says nothing about another profile or another workspace. Every answer of `decision_list` and
`decision_answer` is fenced as untrusted content, because the question, detail and labels were
written by an agent. Nesting stays one level, so a lead answering is an orchestrator answering for
the workers it started; nothing crosses a profile.

All five tools are self-approved: asking, reading, withdrawing and answering start no agent, spend
nothing and reach no other profile, and an ask that needed approval would defeat the point on the
harnesses that have no question tool.

## Waiting, the queue and the review loop

`workspace_status` reports a chat with an open decision as `waiting_on` `{kind: "decision", tool:
"decision_ask", summary: <the question>, decision_id}` when no permission prompt or question comes
first. `uplinkdev wait` therefore stops with exit status 3 and says the question
(`UplinkCommandWait.verdict`).

`ChatRest.read` answers `waitingOnOwner` for a chat with an open decision and `busy` while its answer
is being delivered. The queue's runner reads that, so a task whose chat has an open decision is
**Needs you** in the Fleet window with a `needsOwner` notice, rather than failed or finished; the
review loop reads the same thing and waits.

## The app

- **The card.** An open decision is a card above the composer of the chat that asked, in glass like
  the other controls that float over the transcript: the question, the detail, one button per option
  (its description as the help tag) and, when free text is allowed, a field and Send. One click
  answers. A refused answer shows its sentence on the card.
- **The bell.** The notification popover lists every open decision as the same card, above the
  notifications, with the asking workspace as a link to its chat.
- **The notification.** A decision UplinkDev has not seen before posts `decisionAsked` through
  `NotificationService`, which records it in the inbox and banners it when the switch **An agent asks
  me to decide something** is on in Settings, Notifications. Decisions already open at launch are not
  announced again.
- **The Fleet window.** A third part, **Decisions**, lists the open decisions across every workspace,
  newest first, with the count in its title. View, **Open Decisions** opens the Fleet window on it.
- **The sidebar.** A workspace with an open decision shows the waiting state a permission prompt
  shows (`AppModel.isWaitingOnOwner`), on its row, its hover card and on Home. It is not treated as
  an agent mid turn, so it does not hold back an archive or a revert.

## Command line

```sh
uplinkdev decide list                    # open decisions; --include-closed for the last 30 days
uplinkdev decide show 3f2a9c             # one decision, by id or a unique prefix of six or more
uplinkdev decide 3f2a9c 2                # answer with option 2
uplinkdev decide 3f2a9c "Wait for review"
uplinkdev decide 3f2a9c --text "Neither: split it in two"
```

## Photographs

`--decisions-probe <dir>`, from a debug build, draws the card over the composer and the Fleet part
from fixture data, light and dark, into `card-light.png`, `card-dark.png`, `fleet-light.png` and
`fleet-dark.png`. It opens no window and touches no database.

```sh
.build/debug/UplinkDev --decisions-probe /tmp/decisions
```

The copies in `docs/previews/decisions/` were made that way.
