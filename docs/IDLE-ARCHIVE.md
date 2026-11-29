# Archiving idle workspaces

Workspaces pile up across many projects: a fix that was merged by hand, an experiment nobody came
back to. UplinkDev already archives a workspace when its pull or merge request merges
(`git.archive_on_merge`) and deletes archived ones past a limit (`ArchiveRetention`). The idle archive
is the step between: an active workspace nobody has used for a chosen number of days is archived,
when that loses nothing. It was inspired by the cleanup rules of other agent tools.

The decision is `Sources/Core/Workspace/IdleArchive.swift`, tested in
`Tests/CoreTests/IdleArchiveTests.swift`. The hourly sweep is
`Sources/UplinkDev/State/AppModel+IdleArchive.swift`; the setting is
`Views/Chrome/Settings/IdleArchiveSettingsSection.swift` in Settings, Workspaces.

## The setting

**Settings, Workspaces, Idle workspaces, Archive when idle for**: Never (the default), 3, 7, 14, 30,
60 or 90 days. It is saved under the settings key `archive.idle.days`. The footer names what would be
archived now, and **Archive Now** runs the sweep at once.

## What is archived, and what is kept

A workspace is archived only when every one of these holds, checked in this order, the first that
fails deciding (`IdleArchive.Keep` names each):

1. It is active, not pinned, not its project's orchestrator, and its setup is not running.
2. Its last activity is at least the chosen number of days old.
3. It is not the workspace open in the window.
4. No chat in it is running or waiting on the owner, and no message is queued for it (a canvas
   comment waiting for its agent does not count; the archive cancels it, as a manual archive does).
5. Its worktree could be read: a failed `git status` keeps it, because nothing proves it is clean.
6. Nothing is uncommitted or untracked, nothing is ahead of its upstream, and a branch with no
   upstream has no commits beyond its base.

Before each archive the sweep reads the facts again, checks the setting has not changed, and asks
`WorkspaceArchiveSafety` the same question a manual archive asks. The archive keeps the branch
(`deleteBranch: false`) whatever the project's own setting says, and the workspace can be restored
from the archive like any other. Immediately before the worktree is touched, with nothing awaited in
between, the sweep checks once more that the workspace is not open, no agent turn has started and its
last activity has not moved; any of those cancels it. The first sweep runs two minutes after launch, then hourly.

## From an agent or the shell

`workspace_cleanup` is an owner-only bridge tool, and `uplinkdev cleanup` calls it. Without arguments it
lists every active workspace with `archive` or `keep` and the reason; `--days N` previews another
setting without saving it; `--run` archives by the saved setting only, and is refused while the
setting is off. A workspace agent cannot call it.
