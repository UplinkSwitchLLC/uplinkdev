# Diagnostics: ports and memory by workspace

With dev servers running in several worktrees at once, and an agent or two in each, two questions
come up: what is listening on 3000 and which workspace started it, and which workspace is using the
memory. UplinkDev answers both from the same tracing of processes to workspaces. The behaviour was
inspired by other tools; the code here is its own.

## Design note

- **What.** A list of TCP listeners, each traced to a workspace, and a memory snapshot grouped by
  workspace, with the host's totals.
- **Core.** `Sources/Core/Diagnostics/`: `ListeningSocket` (reading and parsing `lsof`),
  `ProcessTree` (this user's processes from the kernel), `ProcessAttribution` (the tracing),
  `WorkspacePorts` (the rows), `MemorySnapshot` (the aggregation), `HostMemory`, `ProcessCensus`
  (the live collection, off the main actor) and `DiagnosticsTrouble`. The wording is
  `Sources/Core/Presentation/DiagnosticsWording.swift`. `ProcessVectors.argumentsOfThisUser` reads
  each process's arguments without its environment.
- **App.** The inspector's **Ports** tab (`WorkspacePortsView`, `WorkspacePortsModel`) and the
  **Resource Usage** window (`ResourceUsageWindow`, `ResourceUsageModel`), opened from View, Resource
  Usage, `⌥⌘U`.
- **Settings keys.** None. Nothing is persisted; every reading is taken fresh.
- **Bridge tools.** `workspace_ports` (workspace and owner) and `diagnostics_memory` (owner only),
  both in `BridgeToolbox.standard`.
- **Command line.** `uplinkdev ports [workspace] [--all]` and `uplinkdev diagnostics memory [--top n]`,
  with `--json` as for every command.

## Tracing a process to a workspace

Every active workspace offers its worktree path and, where it differs, the path with symbolic links
resolved, because the kernel reports `/private/var/...` where the database may hold `/var/...`. A
path of fewer than two parts is never offered, so a workspace can never claim every process. Where
two worktrees nest, the longer path wins.

A process is traced by the first of these that holds, and the answer records which one it was:

1. `working_directory`: its own working directory is inside a worktree (`ProcessWorkingDirectory.of`).
2. `terminal`: it runs under one of the workspace's terminals, read from the app's private tmux
   server (`TmuxSessions`), whose session names carry the workspace id.
3. `ancestor_working_directory`: the nearest ancestor whose working directory is inside a worktree
   (`ProcessAncestry.chain`). An agent the app starts runs in its worktree, so the tools it starts
   are traced through it.
4. `arguments`: its arguments name the worktree as a whole path (`/w/beta`, `--root=/w/beta`, but
   not `/w/betamax`). Only the arguments are read, never the environment, so an inherited `PWD`
   proves nothing.
5. `allocated_port`, for listeners only: none of the above, and the port is exactly one workspace's
   allocated `PORT`. A container runtime's proxy is the usual case.

A listener traced by none of them is kept, with no workspace, for the owner's view.

## Listening ports

`ListeningSockets.scan` runs `/usr/sbin/lsof -nP -iTCP -sTCP:LISTEN -F pcn +c 0` through `Shell`,
which needs no root and lists this user's processes, bounded at four seconds. The parser is a pure
function: it keeps one row per process, address and port, reads `*`, IPv4 and bracketed IPv6
addresses, and drops connected sockets, bad ports and lines it does not know. A scan that fails or
times out answers with a sentence, never an empty list; `lsof` exiting 1 with nothing on standard
error means nothing is listening.

Each row has the port, the address, the process id and name, the workspace's id and name, the
confidence above, whether the port is that workspace's allocated `PORT`, and a
`http://localhost:<port>` address when the listener can be reached on localhost (bound to `*`, a
loopback address or the unspecified address).

The **Ports** tab in the inspector appears once the workspace has an allocated `PORT`. It reads when
it is shown and every three seconds while it stays on screen, in a `.task` that ends when the tab
goes away, never in a view's `body`. A row reachable on localhost has an Open in Browser Pane button,
which opens the address in the workspace's browser pane; its context menu also copies the address.

## Memory

`ProcessTree.ofThisUser` reads every process of this user with `sysctl(KERN_PROC_UID)`: its parent,
name, working directory, arguments, physical footprint (`proc_pid_rusage`, `RUSAGE_INFO_V4`,
`ri_phys_footprint`) and CPU time (user and system, converted from Mach ticks). A `ProcessRecord`
never prints its arguments in a description or a dump.

`MemorySnapshot.make` is the pure aggregation over that table:

- **The app itself**: UplinkDev's own process.
- **Each workspace** with at least one process traced to it, heaviest first, with its total, its
  process count and its heaviest processes (eight by default), each with its CPU time, how it was
  traced and the ports it listens on.
- **Processes the app started that no workspace claims**: descendants of the app traced to nothing,
  heaviest first.
- **The host**: total memory (`hw.memsize`), free memory (free and speculative pages) and the
  kernel's memory pressure level.
- **When** it was collected.

Processes of this user that the app did not start and that no workspace claims are left out.

The **Resource Usage** window lists the workspaces by memory, each expanding to its processes and
their ports, with a button that shows the workspace in the main window. It samples when it opens and
every five seconds while it is open, in a `.task` that ends with the window; the sampling runs off the
main actor (`ProcessCensus` is `@concurrent`).

## Bridge tools and who may call them

| Tool | Workspace | Owner |
| --- | --- | --- |
| `workspace_ports` | its own workspace only; naming another workspace, or `all`, is refused | one workspace by id or name, or `all` for every listener on this Mac |
| `diagnostics_memory` | refused | the snapshot, with `top` from 1 to 50 |

Tracing uses every active workspace, so a process in another profile's worktree, even one nested
inside this profile's, is never mistaken for one of the caller's. What is shown is then cut to the
caller's profile (`BridgeProfileScope`): the owner's client sees the active profile's workspaces, a
listener traced to another profile's workspace is shown with no workspace, and another profile's
workspaces are left out of the memory answer. Both answers arrive between the untrusted content markers, because process names are
written by whatever program is running and workspace names by whoever named them. Neither tool
returns arguments, environment or working directories. Neither changes anything.

## Tests

`ListeningSocketsTests` (the `lsof` fixtures), `ProcessAttributionTests` (the order of the five
rules, longest path, whole-path arguments, terminal roots, rows), `MemorySnapshotTests` (the
aggregation over a fake table), `DiagnosticsToolTests` (the roles, refusals and the command line
verbs) and `ListeningPortsLiveTests` (tagged `subprocess`: the test process opens a loopback
listener and finds it traced to a workspace at its own working directory).

## Pictures

`--diagnostics-probe <dir>` on a DEBUG build draws the Ports tab and the Resource Usage window from
fixture data, light and dark, never from real processes. The current ones are in
`docs/previews/diagnostics/`.
