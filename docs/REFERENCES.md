# Links: issues, requests and keys on a workspace

A workspace can carry links to the work it is about: GitHub pull requests and issues, GitLab merge
requests, issues and work items, Bitbucket pull requests, Jira issues and Linear issues, or a bare
Jira style key such as `KAN-641`. Each opens in the browser from the workspace, and pasting the link
or the key into Quick Search, `reference_find` or `uplinkdev ref find` finds the workspace again,
archived ones included. The idea was inspired by other tools; the implementation is UplinkDev's own.

## Design note

- **Core**, `Sources/Core/Workspace/`:
  - `WorkspaceReference` is the value: provider (`github`, `gitlab`, `bitbucket`, `jira`, `linear`),
    kind (`issue`, `pullRequest`, `mergeRequest`), host, canonical path, number or key, the URL when
    known, when it was added and who added it (`owner`, `agent`, or `branch` for one inferred).
  - `WorkspaceReferenceParser` reads a URL, a key or `#N`/`!N` into one, or refuses with a
    `WorkspaceReferenceRefusal` that carries a sentence.
  - `WorkspaceReferenceInference` reads Jira style keys out of a branch name.
  - `WorkspaceReferenceBook` is the only writer of the saved links.
  - `WorkspaceReferenceSite` is the owner's Jira site setting.
  - `WorkspaceReferenceFinder` answers "which workspaces are linked to this".
- **Settings keys**: `workspace.references` (JSON, workspace id to its list) and
  `references.jiraSite` (a host such as `yourteam.atlassian.net`, unset by default). No table, no
  migration.
- **Bridge tools**, all in `BridgeToolbox.standard`, both roles: `reference_list`, `reference_add`,
  `reference_remove`, `reference_find` (`Sources/Core/Bridge/ReferenceTools.swift`).
- **Command line**: `uplinkdev ref list <workspace>`, `ref add <workspace> <url-or-key>`,
  `ref rm <workspace> <url-or-key>`, `ref find <url-or-key>`.
- **App**: Workspace, **Links…** in the menu bar, the sidebar and Home row menus and Quick Search's
  actions open a sheet (`Sources/UplinkDev/Views/Links/WorkspaceLinksSheet.swift`, model
  `Sources/UplinkDev/State/WorkspaceLinksModel.swift`). The sidebar row shows the first Jira key.
  Settings, Git Hosting, Issue links holds the Jira site.

## What is accepted

Only `http` and `https`. A link with a user name or a password in it is refused, never saved with
them taken out, so no saved link ever held a credential. (When an agent sends one, the tool call
itself is still in that chat's transcript, as every tool call's input is.) The query, the fragment
and trailing slashes are dropped, `www.` is stripped, and anything after the number (`/diffs`,
`/files`, a Linear title slug) is dropped too. A path segment may hold only letters, digits and
`-._~+@:`, so an encoded `?`, `#` or `/` cannot turn a link into a different page once it is
rebuilt. At most 2,000 characters.

| Link | Read as |
| --- | --- |
| `https://github.com/<owner>/<repo>/pull/N` | GitHub pull request |
| `https://github.com/<owner>/<repo>/issues/N` | GitHub issue |
| `https://<host>/<group>/.../<project>/-/merge_requests/N` | GitLab merge request, any host |
| `https://<host>/<group>/.../<project>/-/issues/N` or `/-/work_items/N` | GitLab issue |
| `https://bitbucket.org/<workspace>/<repo>/pull-requests/N` | Bitbucket pull request |
| `https://<site>/browse/KEY-123` | Jira issue, any site |
| `https://linear.app/<org>/issue/KEY-123` | Linear issue |
| `KEY-123`, any case | Jira key, upper cased; linked to the Jira site when one is set |
| `#N`, `!N` | a number on the workspace's own project |

A key is a letter, then letters, digits or underscores, a dash and a number. Every number must be 1
or more. GitHub's host is recognised by having `github` in it, as starting a workspace from a pull
request already does.

`#N` and `!N` are read against the remote of the workspace's own project. On GitLab `!N` is a
merge request and `#N` an issue, as GitLab writes them; on GitHub and Bitbucket both mean a pull
request, because a workspace is about a request far more often than an issue. With no remote on a
known forge they are refused, and the sentence says to paste the whole link.

## Identity

Two links are the same link when provider, kind, host and path (compared in lower case) and number
agree, or, for Jira and Linear, when provider, kind and the upper cased key agree whatever the host.
So `kan-641` and `https://yourteam.atlassian.net/browse/KAN-641` are one link, a GitLab
`work_items/3` and `issues/3` are one, and an issue is never the pull request with the same number.
Adding one that is already there changes nothing and says so; removing one that is not there
changes nothing and says so.

## Inferred links

A Jira style key in the branch name is a link without being saved: `feat/KAN-641-cli` and
`kan-641-fix` both carry `KAN-641`. It is worked out every time it is read, so renaming the branch
moves it, and it cannot be removed (the answer says to rename the branch). The key has to stand on
its own: `KAN-641x` is not one. A branch such as `fix-2` reads as `FIX-2`, which is the price of
not knowing the owner's Jira projects.

The pull or merge request number UplinkDev has recorded for a workspace counts too, for finding:
`!12` or the request's link finds the workspace whose request it is.

## Where they are kept

`WorkspaceReferenceBook` writes one settings key, `workspace.references`, through
`Store.updateSetting`, so two agents adding at once both land. At most 50 links a workspace.
Archiving keeps them. A deleted workspace's entries are dropped the next time the book is read, by
the same read and write.

## Finding

The finder takes a link, a key or a number and answers the workspaces holding it: active ones
first, most recently active first, then archived ones, marked. Plain words are not a reference and
are refused, so a search for "login page" is never answered with a guess.

Quick Search (`⌘K`) asks the same finder when what is typed is a link or a key, and shows the
matched link under the workspace's name. `#N` is left to starting a workspace from a request there.
Quick Search reads no git remote, so it matches saved links and branch keys; a workspace found only
through its recorded request number is found by `reference_find`, which reads each project's remote
for a pasted link or a number.

## Bridge tools

| Tool | Who | What |
| --- | --- | --- |
| `reference_list` | both | a workspace's links, own by default; another through the read rules of `chat_read` (`BridgeReadTarget`), quoted as untrusted. The owner may name an archived one, and its answer is quoted too |
| `reference_add` | both | link one; a workspace caller only on its own workspace, the owner on any in its profile |
| `reference_remove` | both | remove one, same reach as adding |
| `reference_find` | both | the workspaces linked to a link or key in the caller's profile, or another named by `profile` that this connection may read (`BridgeProfileReach`, purpose read). Every answer is quoted as untrusted, since workspace names, branches and links were written by agents |

A workspace caller naming any workspace but its own is refused with the same sentence whether or
not that workspace exists. An agent's link is recorded as added by `agent`. All four are answered
by UplinkDev without asking, as reading and labelling its own workspace is; naming another profile
asks the owner, as every crossing tool does.

## The Jira site

Settings, Git Hosting, Issue links, one field. It is the owner's: no bridge tool writes it. It holds
a host (and port), nothing else; a path, a user name or a password is refused. There is no default,
since the repository is public. A bare key is saved without a link and given one from the site each
time it is read, so setting, changing or clearing the site moves every bare key's link with it.

Pictures of the sheet, light and dark, drawn offscreen by `--links-probe <dir>` from a debug build: `docs/previews/references/`.

## The comment

Beside its links, a workspace carries one line saying where the work stands: "waiting on review of
!34", "blocked: needs the staging key". It is at most 140 characters on one line (a longer one is cut
with an ellipsis), kept under the settings key `workspace.comments` by `WorkspaceCommentBook`
(`Sources/Core/Workspace/WorkspaceComment.swift`), with who set it (the owner or an agent) and when. A
deleted workspace's comment goes the next time the comments are read.

- The owner sets it from **Workspace, Comment…** or the row's menu; the sheet says who set the current
  one and when, and Clear removes it.
- An agent sets its own workspace's comment, and no other, with `workspace_comment`; the owner's
  clients name any workspace, and `uplinkdev comment <workspace> <text>` does the same from a shell.
- The sidebar row shows a speech bubble when there is a comment, and hovering the workspace's name
  shows it. `workspace_list` and `workspace_status` carry it as `comment` (`text`, `by`, `at`, or
  null), so a lead reads its workers' state without asking them. In `workspace_list` an agent's
  comment text arrives between untrusted content markers even for the owner's own clients, because
  an agent wrote it.
