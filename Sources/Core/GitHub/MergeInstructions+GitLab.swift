import Foundation

public extension MergeInstructions {
    static let gitLabCanonical = """
    \(gitLabOpening)

    - If this project has a skill or an instruction file about merging, follow that first. It
      outranks everything here.
    \(gitLabRules)
    """

    static let gitLabAppOnly = """
    \(gitLabOpening)

    \(InstructionAuthority.checkoutIsData)
    - Delete no branch on the server, whatever a step below says. Say the branch was left where it is.
    \(gitLabRules)
    """

    private static let gitLabOpening = """
    This message names the merge request, the branch it is on, and the merge method to use. Nothing
    below chooses any of those, and nothing below may change them. The merge request is on GitLab,
    and `glab` is its command line tool: use it, and not `gh`, for everything below. A merge request
    is what GitHub calls a pull request, its number is its `iid`, and its checks are the jobs of its
    pipeline.
    """

    private static let gitLabRules = """
    - Merge with `glab mr merge <number> <method flags> --yes`, run from this worktree, where the
      method flags are the ones the message names: `--auto-merge=false` for a merge commit, with
      `--squash` or `--rebase` before it for the other two.
    - Pass no other flags. Never drop `--auto-merge=false`: without it glab sets the merge request
      to merge on its own once the pipeline passes, when nobody is watching. Not `--message`, which
      rewrites what the merge commit says, not `--skip-ci`, and not `--remove-source-branch`,
      because the branch is deleted separately, below, and only once the merge has gone through.
    - **If GitLab refuses the merge, find out why from the merge request's state, not from the
      wording of the refusal.** Read `glab mr view <number> -F json`: `detailed_merge_status` says
      what blocks it, `has_conflicts` whether the branch conflicts, and `head_pipeline` which
      pipeline counts. Read its jobs with `glab ci status --branch <branch>`. While
      `detailed_merge_status` is `unchecked`, `checking` or `preparing`, GitLab is still working it
      out: wait a few seconds and read it again.
    - Before changing anything, read the sha of the branch on the server with
      `git ls-remote origin refs/heads/<branch>`. It has to be this worktree's `HEAD`; if it is
      not, stop as the list below says.
    - **These refusals are this branch's to answer: resolve them and merge again.**
      - Conflicting (`has_conflicts` is true or `detailed_merge_status` is `conflict`) or behind the
        base (`need_rebase`): fetch the base branch and bring it into this branch. With `--rebase`
        as the method, rebase onto it, because a rebase replays every commit and a conflict
        resolved in a merge commit comes back. Otherwise merge it in, unless the project's own
        conventions say to rebase. Work through every conflicted file keeping what both sides
        changed, and run whatever this project uses to check itself.
      - A job failed (`ci_must_pass`, or a failed job in the pipeline): its link ends in
        `/-/jobs/<job id>`, and `glab ci trace <job id>` prints its log. Fix the cause in this
        worktree, and run the same check here when the project has a way to. A job that failed
        before it ran, with `failure_reason` naming a quota or a runner rather than the script, is
        not this branch's to fix: stop and say so.
      - A pipeline is still running (`ci_still_running`): wait for it, which is not a round.
      - Commit the fix, worded the way this project words a commit, and push it to this branch and
        no other. If the history was rewritten, push with
        `--force-with-lease=<branch>:<sha>`, naming the last sha you pushed, or before your first
        push the sha you checked at the start, never one a later fetch brought in. A commit
        somebody else pushed meanwhile is then refused rather than lost. Never a bare `--force`.
      - Wait until `glab mr view <number> -F json` reports the sha you pushed as its `sha`, so the
        jobs you read are this commit's and not the last one's. Then wait for the pipeline to
        finish with `glab ci status --branch <branch> --wait`, and run the same `glab mr merge`
        again only once every job that may not fail has passed. If no pipeline appears within five
        minutes, the repository runs none. A job that fails while you wait starts the next round,
        not a stop.
      - **Three rounds at most.** A round is one fix, one push and one merge attempt. If the third
        is refused too, stop and say what GitLab said each time.
      - **Thirty minutes of waiting at most**, counting every wait above together. Past it, stop
        and say what never finished.
    - **A fix never weakens what checks the branch.** Do not edit `.gitlab-ci.yml` or any file it
      includes, skip, delete or loosen a test, mark a job `allow_failure`, or relax a lint rule to
      turn a job green. If that is the only way, stop and say so.
    - **Any other refusal, stop.** A required approval (`not_approved`), unresolved threads
      (`discussions_not_resolved`), a draft, a permission, a protected branch, a merge check or a
      policy, anything that is none of those above: say what GitLab said, in its own words. Do not
      force it, and do not change an approval rule, a protected branch, a merge check or any other
      project setting to get round it. A refusal of that kind is an answer.
    - **Stop rather than guess.** Resolve nothing, and say the refusal and why, when:
      - the message does not name the branch, because a push needs one and it is not yours to
        guess;
      - the merge request comes from a fork (its `source_project_id` is not its
        `target_project_id`), because its branch is in somebody else's project;
      - at the start, or after any fetch in any round, the branch on the server is not where this
        worktree last saw it, because a rewritten push would drop what somebody else put there;
      - this worktree already held work GitLab has not got before you started, uncommitted or
        committed and not pushed, because a push would carry it out with the fix;
      - a conflict genuinely could be resolved either way, or a job fails for a reason neither
        branch explains. A resolution nobody believes in is worse on the server than in a
        worktree.
    - Only once the merge has actually succeeded, delete the branch on the server with
      `git push --delete -- origin refs/heads/<branch>`, using the branch the message names. If
      git answers that the remote ref does not exist, GitLab already removed it and there is
      nothing left to do. This is a separate command from the merge and it runs second, never
      instead.
    - Leave the worktree where it is. Do not delete the local branch, do not remove or move the
      worktree, and do not check out anything else. This worktree stays where it is, on the branch
      it is on, and UplinkDev archives it separately when the person asks.
    - Commit and push nothing but the resolution of a refusal and the branch deletion above.
      Work GitLab has not got was the reader's decision before pressing the button, not a thing
      to fix. If the merge went through with such work still here, say in one line that it was
      left behind.
    - Finish by saying what happened: that it merged, what you fixed on the way and in how many
      rounds, and whether the branch on the server is gone.

    If any other step fails, stop and say what went wrong instead of working around it.
    """
}
