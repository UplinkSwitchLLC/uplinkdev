# GitLab

How UplinkDev reads a merge request that lives on GitLab, which command line tool it drives to do
it, and what was measured to choose each field. Measured on 2026-11-28 with `glab` 1.132.0
(00f5b8fe1) on this Mac, signed in to `gitlab.com`, against projects of a private group that have
merge requests and pipelines, with reads only: no merge request was created, no comment posted, no
pipeline started or cancelled and no sign-in changed. Anything not written here is unknown rather
than assumed. On GitLab a pull request is a **merge request**, its number is its `iid`, and its
checks are the **jobs** of its head pipeline.

## Which host a repository is on

`ForgeRepository.kind(ofHost:)` answers GitLab for `gitlab.com` and any name under it, for every
host listed under `hosts:` in glab's own `config.yml`, and, failing both, for any host whose name
contains `gitlab`. The config is found where glab looks for it: `GLAB_CONFIG_DIR`, then
`XDG_CONFIG_HOME/glab-cli`, then `~/Library/Application Support/glab-cli`, then
`~/.config/glab-cli`. It is read once, for its host names only; the file holds a token for a host
signed in with `--insecure-storage`, and nothing else in it is read. Bitbucket Cloud's hosts are
still Bitbucket, and every other host is still GitHub.

`ForgeRepository.parse(remoteURL:)` reads https, `ssh://` with or without a port, and
`git@gitlab.com:group/repo.git`. A GitLab project path can be deeper than two segments
(`group/sub/deeper/app`), so on GitLab the owner is every segment but the last, joined with `/`,
and the name is the last; GitHub and Bitbucket still refuse anything but two. The API addresses a
project by its whole path percent encoded, `projects/group%2Fsub%2Fapp`.

## The command line tool

`glab` is GitLab's own CLI, `brew install glab`, detected like the agent CLIs by
`Shell.which("glab")`. Every call the app makes goes through `GitLab.run`, which is `Shell.run`
rooted at the workspace (or the agent scratch directory), with a timeout, and with
`GLAB_CHECK_UPDATE=false`, `GLAB_SHOW_WHATS_NEW=false`, `GLAB_NO_PROMPT=true`, `GLAB_COLOR=never`
and `NO_COLOR=1` so a background read never prompts, prints a banner or checks for an update.
Tests replace it through `GitLab.commandOverride`, exactly as `Bitbucket.commandOverride` does.

Reads go through `glab api --hostname <host> <path>` rather than `glab mr view`, because the REST
answer is the same JSON and the path names the project, so no working tree or git remote has to
agree with it. `glab mr list -F json` and `glab mr view <n> -F json` return the same field names.

## Signing in

`glab auth status --all --output json` lists every configured host without a secret:

```json
{"hosts": [{"host": "gitlab.com", "state": "success", "user": "owner", "token_source": "keyring",
            "git_protocol": "https", "api_protocol": "https",
            "api_endpoint": "https://gitlab.com/api/v4/", "graphql_endpoint": "https://gitlab.com/api/graphql/"}]}
```

A host is signed in when its `state` is `success`. With a token GitLab refuses, `state` is
`error`, the host carries `"error": "GET https://gitlab.com/api/v4/user: 401 {message: 401
Unauthorized}"`, and glab exits 1 while still printing the JSON, so the app decodes the output
whatever the exit status. The call asks GitLab for `/user` once per host, so it is made when
Settings, the welcome window or a refusal asks, and never on every poll of the bar: a 401 from a
read (`glab: 401 Unauthorized (HTTP 401)` on standard error) is what tells the bar it is signed out.
`--show-token` exists and is never passed.

The Git Hosting pane shows a GitLab section after Bitbucket's, with each signed in host as
`<user> on <host>`, a Sign In button that runs `glab auth login --hostname gitlab.com` in the
embedded login terminal, where glab itself asks for the browser or a pasted personal access token,
and Sign Out, which runs `glab auth logout --hostname gitlab.com`. The welcome window lists the
GitLab CLI last, optional like Bitbucket's: missing, it offers `brew install glab`; signed out,
`glab auth login --hostname gitlab.com`.

### Profiles

Every profile uses this Mac's glab sign-in, and Profile Settings offers no choice for GitLab.
glab can be pointed at another configuration with `GLAB_CONFIG_DIR`, and
`GLAB_USE_KEYRING=false` (or `glab auth login --insecure-storage`) keeps the token in that
directory's `config.yml` instead of the Keychain. Measured with an empty `GLAB_CONFIG_DIR`, glab
still reported `token_source: keyring` for `gitlab.com` and was refused with a 401, so the Keychain
item is not kept apart by the directory, and a second login per profile would have to use the
plaintext file store. Choosing that per profile would also need a column like Bitbucket's
`bitbucket_source`, and this fork adds no migration. So it is left out: `ProfileForgeChoice`
answers `.inherits` for GitLab, `Store.setSource` ignores it, and the pane's footer says every
profile uses this Mac's account.

## What the bar reads

Each refresh, shared between the pull request bar and the checks tab, makes up to three calls:

1. `projects/<path>/merge_requests?source_branch=<branch>&state=all&order_by=updated_at&sort=desc&per_page=50`.
   The list carries no pipeline. A merge request from another project (`source_project_id` is not
   `target_project_id`) is skipped; an open one wins, and a merged or closed one counts only if it
   closed after the workspace was made. With none on the branch and a number recorded on the
   workspace, the merge request is read by number.
2. `projects/<path>/merge_requests/<iid>`, for `head_pipeline`, `detailed_merge_status` and
   `has_conflicts`, which the list leaves out or keeps stale.
3. `projects/<path>/pipelines/<head_pipeline.id>/jobs?per_page=100`, skipped when there is no
   head pipeline (no pipeline is "No jobs"). A 401, 403 or 404 here keeps the merge request with
   its checks unreadable; any other failure fails the read.

| GitLab field | UplinkDev |
| --- | --- |
| `iid` | number |
| `title`, `web_url` | title, link |
| `state` `opened`, `locked` | `OPEN` |
| `state` `merged`, `closed` | `MERGED`, `CLOSED`, when from `merged_at` or `closed_at`, else `updated_at` |
| `draft` | draft |
| `source_branch`, `target_branch` | branch, base branch |
| `sha` | head commit |
| `author.id` | author, as the account that owns the branch |
| `source_project_id` is not `target_project_id` | from a fork |
| `has_conflicts` true, or `detailed_merge_status` `conflict` | `CONFLICTING`, so the bar offers Fix conflicts |
| `detailed_merge_status` `mergeable` | `MERGEABLE` |
| `unchecked`, `checking`, `preparing`, `approvals_syncing` | `UNKNOWN`, "Checking for conflicts" |
| `need_rebase` | `BEHIND` |
| any other status | `BLOCKED` |
| `not_approved`, `requested_changes` | review `REVIEW_REQUIRED`, `CHANGES_REQUESTED` |

Mergeability is only kept while the merge request is open; a merged one reports `not_open`. The
approvals endpoint (`merge_requests/<iid>/approvals`, with `approved`, `approvals_left` and
`approved_by`) was measured and is not read: it would be a fourth call on every refresh, and
`detailed_merge_status` already says when an approval is what blocks the merge. An approval that
is given but not required is therefore not shown.

### Jobs

A job is a check run: `name` is its name, `stage` its group in the checks tab, `web_url`
(`https://gitlab.com/<path>/-/jobs/<id>`) its link, and `started_at` and `finished_at` its
duration. `allow_failure: true` makes it optional, so it is shown failed without failing the merge
request, exactly as an optional GitHub check is.

| Job `status` | Check |
| --- | --- |
| `success` | passed |
| `failed` | failed |
| the two cancel states, as GitLab spells them | cancelled, which counts as failed as on GitHub |
| `skipped` | skipped |
| `manual` | no result: waiting for a person, never blocking |
| `running` | running |
| `pending`, `created`, `preparing`, `waiting_for_resource`, `scheduled` | queued |

Only `success` and `failed` were seen; the rest is the vocabulary GitLab documents. The summary
line counts jobs: `3 of 5 jobs passed`, `1 of 5 jobs failed` (required ones only), and while a
pipeline runs `2 of 5 jobs passed, 1 running`. A job that failed before it ran carries
`failure_reason` (`ci_quota_exceeded` was seen, with no runner and no log); it is shown failed, and
the merge steps tell the agent that such a failure is not the branch's to fix.

### A failed job's log

`GitLabJobTarget.parse` reads the host, the project path (everything before `/-/`) and the job id
from a job's link, and refuses a link to another host or project. Ask to fix, from the checks tab
or the bar, then reads `projects/<path>/jobs/<id>/trace` through `glab api`. `glab ci trace <id>`
prints the same log behind a `Getting job trace...` header, so the API is used. The raw trace
starts each line with a timestamp and a stream marker (`2026-11-24T10:36:16.376525Z 00O `, `00O+`
for a continued line, `00E` for standard error) and wraps each phase in
`section_start:<epoch>:<name>\r\e[0K` and `section_end:...` markers; `GitLab.cleanTrace` removes
those, and the text then goes through `CheckFailureHandoff.excerpt` exactly as a GitHub Actions
log does: the first 40 lines and the last 160, capped at 24,000 characters. The pull request auto
fix reads the viewer from `glab api user` (`id`) but no commit authors, because GitLab's commits
carry emails rather than accounts, so it does not vouch for a GitLab branch.

## Merging, opening, and the rest

- **Merge** is done by the workspace's agent in its chat, as on GitHub. The method becomes flags:
  merge commit `--auto-merge=false`, squash `--squash --auto-merge=false`, rebase
  `--rebase --auto-merge=false`. glab sets auto-merge on by default while a pipeline runs, and the
  app's equivalent of GitHub's refused `--auto` is to turn it off explicitly; there is no
  merge-when-the-pipeline-passes button. `MergeInstructions.gitLabCanonical` and `gitLabAppOnly`
  ask for `glab mr merge <number> <flags> --yes`, read a refusal from `glab mr view <number> -F
  json` (`detailed_merge_status`, `has_conflicts`, `head_pipeline`), wait with
  `glab ci status --branch <branch> --wait`, read a failed job with `glab ci trace <job id>`, never
  edit `.gitlab-ci.yml`, and delete the branch with git afterwards, as on GitHub.
- **Mark ready** asks for `glab mr update <number> --ready`.
- **Create pull request** sends `PullRequestInstructions.gitLabTurn`, which asks for
  `glab mr create --source-branch --target-branch --title --description --yes`, never `--fill` or
  `--web`, or attaches `.uplinkdev/pr-instructions.md` when the project has one.
- **Opening one directly.** `GitLab.createMergeRequest(worktree:base:title:body:draft:)` opens a
  merge request without an agent: it pushes the branch with the app's own `GitHub.push` when the
  remote does not have it, runs `glab mr create --source-branch <branch> --target-branch <base>
  --title <title> --description <body> --yes --repo <path> [--draft]`, and reads the result back
  through the API. `ForgePullRequests.create(...)` is the forge-neutral entry, calling
  `GitHub.createPullRequest` on GitHub; on Bitbucket it refuses, since bkt's create has not been
  measured. Nothing in the window calls it yet.
- **Start a workspace from a merge request.** The picker lists
  `projects/<path>/merge_requests?state=opened&order_by=updated_at&sort=desc&per_page=30`. A
  number, `!<number>`, or a link ending in `/-/merge_requests/<iid>` is read by number, with the
  whole project path as the repository. The checkout fetches
  `+refs/merge-requests/<iid>/head:refs/remotes/<remote>/merge-requests/<iid>` from the base
  remote (`origin` unless the repository says otherwise), then creates the local branch there. A
  local branch of that name already at or ahead of it is checked out as it stands, one behind it
  is fast forwarded, and one that has moved apart is refused with nothing changed. A merge request
  from this project tracks its source branch.
- **The bridge.** `workspace_merge` and `workspace_list` read a GitLab workspace's merge request
  through glab.
- **Feedback.** Send Feedback and Submit a Prompt file an issue on the fork's own private project,
  `uplinkswitch/uplinkdev` on gitlab.com (`AppRepository`), through
  `GitLab.createIssue(project:title:body:labels:images:)`: `glab issue create --repo https://gitlab.com/<path>
  --title <title> --description-file <file> --yes`, a `--label` for each label and an `--attach`
  for each screenshot. `--attach` is marked experimental in glab's help, so a glab that answers
  `unknown flag` is asked again without the images, and the issue says they stayed behind. glab
  prints the issue's link, `https://gitlab.com/<path>/-/issues/<iid>`, and only a link of that
  project counts as filed. No answer within three minutes is not read as a refusal, because the
  issue may exist. The route is chosen by `GitLab.access(host:directory:)`: glab installed and
  signed in to gitlab.com files it; otherwise the project's `/-/issues/new` page opens with
  `issue[title]` and `issue[description]` filled in and the labels as a `/label ~"bug"` quick
  action at the end of the description, since that page takes no label parameter. None of this
  was run against GitLab: it is pinned by faked processes in `GitLabIssueTests`.

## Not supported

- A GitLab installed in a subfolder (`https://example.com/gitlab/`): the project path would
  include the subfolder.
- A sign-in of its own per profile, for the reasons under Profiles.
- Starting points (merge requests assigned to or awaiting the owner), which are GitHub only.
- Approvals that are given but not required, and the approval rules themselves.
- GitLab's host keys for an ssh clone are not written into the app the way Bitbucket's are.
- The app still writes a number as `#24`, where GitLab writes `!24`.
