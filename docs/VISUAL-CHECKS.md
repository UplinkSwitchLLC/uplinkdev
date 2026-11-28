# Visual checks

A visual check is a pair of pictures of one thing, taken before and after a change, so a reviewer
sees what the change did and not only what it changed in the code. The thing is either a page in
the workspace's WebKit browser pane (a dev server route such as `http://localhost:3000/pricing`) or
a native window, photographed through computer use. An agent takes them with bridge tools; the
owner can take them again from the inspector.

Everything that decides is in `Sources/Core/VisualCheck/` and tested in
`Tests/CoreTests/VisualCheck*Tests.swift` and `VisualDiffTests.swift` with fakes. Nothing in the
suite opens a browser, captures a window or runs `glab`.

## What a check holds

`VisualCheck`: the workspace, a name (at most 80 characters, unique in the workspace without regard
to case), the subject, and up to two shots.

| Subject | Means |
| --- | --- |
| `route(url, viewport)` | A page in the browser pane open to agents. `viewport` is the width and height it is meant for, when the agent gave one |
| `window(bundle, titleMatch)` | A native window whose title contains `titleMatch`, in the app `bundle` it was first found in |

Each shot records its file, its size in pixels, its byte count, when it was taken, `git rev-parse
HEAD` and whether `git status --porcelain` was empty at that moment (`VisualCheckGitState`), so a
reader can tell which commit and whether uncommitted work each picture shows.

The second capture of a check may leave the subject out and the first one's is used; giving a
different one is refused, so one name never compares two different pages. Capturing a phase again
replaces that picture and deletes the old file.

## Where pictures live, and why they are never committed

The PNGs are written to `.uplinkdev/scratch/visual/` inside the workspace's worktree, which is the
scratch folder the app already keeps out of git for its own files (`WorktreeScratch.generated`,
shielded by a `.gitignore` of `*`). They are never put anywhere tracked and never in the home
directory: a screenshot can show anything on the owner's screen, and a picture committed by an
agent would publish it with the branch. Recording one leaves `git status` as it was.

The index is JSON under the settings key `visual.<workspace id>`, written only by
`VisualCheckShelf`, an actor, so two captures cannot lose each other's row. No table and no
migration. A shot whose file has gone (an archived worktree, a cleaned folder) reads as missing.

Each workspace keeps at most 24 checks and 96 MB of pictures (`VisualCheckLimits.standard`). Past
either, the check touched longest ago is removed with its files, oldest first, and the check just
captured is always kept.

## The comparison

`VisualDiff` decodes both PNGs with ImageIO into 8-bit RGBA in sRGB and compares them pixel by
pixel. A pixel has changed when any channel differs by more than 8 of 255
(`VisualDiff.defaultTolerance`), which absorbs anti-aliasing and colour-profile noise without hiding
a real change. Two pictures of different sizes are not compared at all.

The diff picture is the after picture with unchanged pixels turned grey and faded toward white,
changed pixels tinted red, and a red outline three pixels outside the bounding box of the change,
so one changed pixel can still be found. It is written beside the shots as `<check id>-diff.png`.

`VisualCheckVerdict` turns the outcome into one sentence:

| Verdict | Sentence starts |
| --- | --- |
| unchanged | "Nothing changed: every pixel of the after picture matches" |
| changed | "N pixels changed (x% of the picture), inside the W × H pixel area whose top left corner is X, Y." |
| size changed | "The picture changed size, from … before to … after" |
| missing a side | "There is only a before picture: capture after to compare." (or the other way round) |

A side whose file cannot be decoded counts as missing.

## The tools

Workspace role only, not self-approved, and every one takes the workspace from the caller's token.
A workspace never sees or adds to another workspace's checks; the owner's client reaches none.

| Tool | Arguments | Answer |
| --- | --- | --- |
| `visual_check_capture` | `name`, `phase` (`before` or `after`), and for a new check either `route` {`url`, `width`?, `height`?} or `window` {`title`} | Where the picture is, its size, and the commit and uncommitted state it was taken at |
| `visual_check_list` | none | The checks as JSON: subject, and per side its path, size, time, commit and `uncommitted_changes` |
| `visual_check_compare` | `name` | The verdict sentence and the three paths, with the diff picture as an image when the two could be compared; an error naming the missing side when one is missing |

A route is captured by sending the browser pane exactly what `browser_go` and then
`browser_screenshot` send, through the same `driveBrowserForBridge`, so a pane not open to agents
refuses with the sentence those tools use, and the screenshot waits for the page to settle. The
pane is not resized: the picture is the pane's visible part at its own size, scaled to 900 pixels
wide, and a `viewport` that differs is reported in the answer rather than imposed.

A window is captured through computer use's own path: the switch, the kill switch, the
orchestrator refusal, the allow list, the deny list and the rate limit all apply, with the same
sentences, and the capture is listed in the computer use sheet's **What it just did**. The window
is found among the reachable ones by its title; none or more than one is refused.

## The inspector

A **Visual** tab appears next to **Changes** while the workspace has at least one check. Each check
shows its subject, the before, after and diff thumbnails side by side, the verdict, and **Capture
Before** / **Capture After**, which take the picture again through the same path as the tool. A
thumbnail opens the full-size viewer, which switches between Before, After, Diff and a Slider that
wipes from one to the other. **Delete Check** is in the row's menu.

**Copy Report** copies `VisualCheckReport.markdown(for:on:)`: a `## Visual checks` section with each
check's name, subject, verdict and a table of its pictures.

## The upload, and what it publishes

Pictures in a description need URLs, and the two forges differ:

- **GitLab.** `glab` has no upload command, but its `api` command can post a multipart form, and
  `POST /projects/:id/uploads` answers with a `markdown` field. **Attach to Merge Request…** runs,
  per picture, `glab api --hostname <host> --method POST projects/<path percent encoded>/uploads
  --form file=@<png>` from the worktree. It must be `--form`: `-F file=@<png>` reads the file into a
  JSON string field instead of uploading it. The report is then copied with GitLab's markdown in
  the table, for the merge request description.
- **GitHub.** `gh` cannot attach an image to a pull request description. The report lists the
  verdicts and each picture's path inside the worktree (never an absolute path, which would carry
  the home directory) and says why; the pictures stay in the app.

The upload publishes pictures of the owner's screen to the project, where anyone who can open it
can open them by link, and GitLab keeps them after the merge request closes. So it only ever runs
on the owner's click, after a dialog that says exactly that, and never from a tool, a test or a
build.

## Limits

- The browser pane is photographed as it is drawn, visible part only; scroll or resize it first.
- A window picture depends on Screen Recording having been granted, as for `computer_screenshot`.
- A pull request or merge request is not edited by the app: the report is copied for the
  description. When the app's own creation path exists (`ForgePullRequests.create`), it should take
  `VisualCheckReport.markdown(for:on:)` for the body.
- Nothing remembers an upload: a second click uploads the pictures again.
