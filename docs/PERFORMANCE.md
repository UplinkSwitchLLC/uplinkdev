# Performance under load

UplinkDev is meant to run all day with many agents streaming at once, each of them also calling the
embedded gateway. This page says how that load is measured, what the numbers were, what was wrong and
how it was fixed, and what was looked at and found fine. Every number below was taken on the owner's
Mac while another worktree was building, so the machine was under other load (a load average of about
6 during the app probe); read the numbers as orders of magnitude, and the tests assert generous bounds
for the same reason.

## How to rerun it

The gateway under load, fast enough for every run of the suite (about ten seconds):

```shell
./Tools/test-core.sh GatewayLoad RunnerDeltaWrite
```

The soak, which streams twenty thousand text deltas into each of eight workspaces six times over and
prints its figures:

```shell
UD_GATEWAY_SOAK=1 ./Tools/test-core.sh GatewayLoad
```

The app's own models under the same load, headless, from a debug build:

```shell
swift build
.build/debug/UplinkDev --load-probe <dir>
```

The probe sets the activation policy to prohibited before anything else, opens no window, takes no
focus and reads no Keychain item. It starts a stand-in provider on loopback and a gateway with keys held
in memory, attaches the gateway to `GatewayModel` so its real telemetry watcher runs, builds eight
`TranscriptModel`s and feeds each one text deltas from a task off the main actor, while eight gateway
clients stream requests through both same-protocol and translated routes until the deltas are done. It
writes `<dir>/load-probe.json` and exits. `--load-deltas`, `--load-delta-gap-us` and
`--load-upstream-deltas` change the amounts. It measures the models, not drawing: with no window there
are no frames, so a view's cost is not in it.

## What the gateway test drives

`GatewayLoadTests` starts the real listener on a free port and a stand-in provider on another, with the
real `URLSessionUpstream` between them. Eight workspaces, each with its own workspace token, stream at
once, two on each of four paths: Chat Completions passed through, Anthropic Messages passed through, an
Anthropic client on a Chat Completions provider, and a Responses client on an Anthropic provider. Every
answer carries a thinking block, thousands of text deltas, a tool call whose arguments arrive seven
characters at a time and a usage report, and the provider writes it in 1,400 byte slices that cut events
in half. Each client checks that it got every text delta, in order, its own thinking, tool arguments and
usage and nobody else's; a pass-through client checks the bytes are the provider's bytes exactly. After
the batches it checks that the telemetry ring is at its limit, that kept bodies are within the cap, that
no budget hold is left, that the spend ledger has one day with one entry per workspace, that no upstream
task is left in flight and that a main-actor heartbeat never stalled.

| Run | Events | To clients | Wall | CPU | Footprint | Main actor |
| --- | --- | --- | --- | --- | --- | --- |
| default, 3 batches of 8 x 1,500 deltas | 40,560 | 6.3 MB | 2.7 s | 3.8 s | peak +18 MB, +9.5 MB after the first batch | worst gap 2.7 ms |
| soak, 6 batches of 8 x 20,000 deltas | 1,057,920 | 163.9 MB | 35.6 s | 92.5 s | peak +154 MB, 34.5 MB lower after the last batch than after the first | worst gap 3.7 ms, p99 2.6 ms |

The footprint bounds are asserted by the soak only. In the whole suite other suites allocate in the
same process at the same time (one full run saw +895 MB beside this test), so the default run asserts
what is exact: every event, every count and every bound collection, the bytes the provider managed to
write to a stalled client, and a heartbeat gap under half a second (the soak holds it under 100 ms).

The footprint after each soak batch went +153, +111, +126, +131, +112 and +119 MB over the baseline:
the first batch sets the level and later ones do not raise it, so nothing is kept per stream. The test's
own clients hold each whole answer in memory until it is checked, which is most of that peak.

## The app probe

| Figure | Value |
| --- | --- |
| chats, deltas each | 8, 4,000 (32,000 in all, every transcript complete) |
| gateway requests alongside | 526, none failed, 66.4 MB streamed, 808 events each |
| wall time | 10.2 s |
| main thread CPU | 0.13 s |
| process CPU | 31.6 s (debug build, gateway, stand-in provider and clients in one process) |
| main thread heartbeat | 1,810 ticks, worst gap 2.6 ms, p99 2.5 ms |
| footprint | 7.9 MB before, 54.0 MB peak, with 200 request records and their bodies kept |
| wire inspector refreshes | 40 in 10.2 s |

## Problems found and fixed

**A stalled client made the gateway buffer the whole answer.** `URLSessionUpstream` handed every chunk
the provider sent to an unbounded `AsyncThrowingStream`, so when a client stopped reading, the relay
loop waited on the client while URLSession kept filling memory. Measured before the fix: with a client
that read nothing for two seconds, the provider wrote all 40 MB of a 40 MB answer and the footprint grew
by 38.4 MB. Now `Sources/Core/Gateway/GatewayUpstreamBody.swift` holds the chunks, suspends the
URLSession task once more than 1 MB is waiting, and resumes it when the reader has drained it below
256 KB. After: the provider wrote 5 to 7 MB (the gateway's megabyte plus the two sockets' buffers) and
the client then read the rest to the last byte. Pinned by `slowReaderAppliesBackpressure` and
`upstreamBodyHoldsTheProviderBack`; a reader cancelled while waiting cancels the task, pinned by
`cancelledReaderCancelsTheProvider`.

**A client that hung up mid stream was recorded as a success.** The provider's request was already
cancelled and everything released, but when the hang-up came while the relay was waiting on the
provider, the stream simply ended and the record said 200 with no failure, so the Wire tab and the
traffic summary counted a broken answer as a good one. All eight hung-up streams in the test were
recorded that way. `relayStream` in `Sources/Core/Gateway/GatewayService+Completion.swift` now treats a
cancelled task as the client going away. Pinned by `disconnectCancelsUpstream`, which also asserts that
the provider saw the cancellation on every path and that no upstream task, connection or budget hold
is left.

**Every gateway change queued a quarter second of main-actor work.** `GatewayModel` watches
`GatewayTelemetry.updates()`, sleeps 250 ms and then refreshes, but the `EventFanout` behind it buffered
every change. A request yields four or five changes (begin, the route, the target, the end, any
failover), so eight agents calling the gateway produced changes faster than four a second and the
watcher fell further behind for as long as they ran, each step copying the ring and bumping the
inspector's revision long after the traffic stopped. Measured before the fix: a watcher that fell behind
1,000 changes was woken 1,000 times. `EventFanout.stream(bufferingPolicy:)` now takes a policy
(unbounded by default, because agent events must all arrive) and the telemetry asks for the newest only,
so the same watcher is woken once and still sees the last change. In the probe, 526 requests caused 40
refreshes in ten seconds. Pinned by `telemetryUpdatesCoalesce` and `fanoutKeepsEveryEventByDefault`.

**Every priced gateway request wrote a setting, and every setting write woke the window.** `GatewaySpend`
persisted the whole ledger under `gateway.spend` after each request. A write to the settings table wakes
every watcher of `.settings`: each open `WorkspaceModel` reread its merge method, `ComputerUseModel`
read every workspace's switch and rebuilt the menu bar item, `VisualCheckModel` reread every workspace's
checks, and `ComposerModelCatalog` reread its models. The ledger is now written at most once every two
seconds, holding everything charged in between, and flushed when the gateway stops
(`Sources/Core/Gateway/GatewayCodecs.swift`, `GatewayModel.stop()`). Pinned by `spendWritesCoalesce`
(400 charges, one write, holding all of them) and `spendPersists`.

**Watchers notified the window when nothing had changed.** An assignment to an `@Observable` property
notifies whoever reads it whether or not the value is new. `GatewayModel` set `activeWorkspaces` and
`spentToday` on every refresh, `WorkspaceModel.followMergeMethod` set `mergeMethod` on every settings
write, and `ComputerUseModel` set `on` and `running` and rebuilt the status item on every wake. Each now
assigns only a changed value (`Sources/UplinkDev/State/GatewayModel.swift`,
`Sources/UplinkDev/State/WorkspaceModel.swift`,
`Sources/UplinkDev/System/ComputerUse/ComputerUseModel.swift`).

**The Wire tab pretty printed a selected body three times per refresh.** `WireRequestDetail` computed
its text in a property read three times in `body`, and a body at the 256 KB display limit takes 45 ms to
pretty print in a debug build (measured by the soak's `prettyPrintCost`). With a large request selected
that was over 130 ms on the main actor at every refresh while traffic ran. The text is now computed once
per `body`, and the detail is `Equatable`, so SwiftUI skips it entirely while the selected record has not
changed (`Sources/UplinkDev/Views/Inspector/WireInspectorView.swift`).

## Looked at and found fine

- **Core's gateway does no main-actor work.** `Sources/Core/Gateway` contains no `@MainActor` and no
  `MainActor.run`; its state is in actors and `Mutex`es and its sockets run on its own queue. The
  heartbeat beside the load never saw a gap over 3.7 ms.
- **Streaming runners store no row per delta.** Feeding 3,000 deltas: Claude Code stores 0 rows, Pi 4,
  Kilo, OpenCode and a custom ACP agent 4 each, the native agent 5, and every one gives one presentation
  feed revision per delta and no more (`RunnerDeltaWriteTests`). Every runner persists a message when
  it ends (`AgentEvent.isTranscriptRow` gates the write in each runner's `emit`), and a delta only goes
  to `AgentPresentationFeed`, whose entries are capped at 512 items and 8 MB and whose wake stream keeps
  the newest revision only.
- **The transcript coalesces deltas.** `TranscriptModel` appends a delta to a buffer the view does not
  observe and flushes it into `streamingText` at most every 50 ms (`streamFlushInterval`), so a
  streaming chat changes what a view reads at most twenty times a second; rows are appended by sequence,
  never reloaded.
- **Every collection keyed by request, conversation or workspace has a bound.** The telemetry ring
  trims to its limit on each `begin` and caps bodies at 2 MB; sticky pins evict the oldest past 4,096;
  budget holds are released by `settle` on every way a request ends; the spend ledger keeps 35 days of
  one entry per workspace; the listener drops a connection when it closes and the upstream drops a task
  when it completes; telemetry subscribers unregister on termination. Workspace tokens are one per
  workspace for the life of the app, not per request.
- **Polling.** No fork addition runs an always-on timer on the main actor. The account pool's one second
  `TimelineView` runs only while its settings section is on screen; the MCP hub and the skills library
  load on demand and probe nothing on their own.

## Left as it is

- `VisualCheckModel` keeps a comparison, with its picture, for a check until it is deleted by hand, so a
  check pruned by its limits or an archived workspace's checks stay in memory until the app quits. It
  grows with checks taken, not with traffic.
- `ClaudeAccountPoolModel.picked` keeps one small entry per session it chose an account for, for the
  life of the app.
- The probe measures the models only. What SwiftUI spends drawing eight live transcripts needs a window,
  and the window probes (`--stream-probe`, `--streaming-rendering-probe`) are the place for it.
