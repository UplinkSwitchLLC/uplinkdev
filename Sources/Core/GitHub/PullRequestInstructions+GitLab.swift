import Foundation

public extension PullRequestInstructions {
    static func gitLabTurn(_ text: String, in worktree: String, authority: InstructionAuthority) -> String {
        guard authority == .project else { return text + "\n\n" + gitLabAppOnlyMarkdown }
        if InstructionFile.isFile(projectPath, in: worktree) { return asking(text, toFollow: projectPath) }
        return text + "\n\n" + gitLabMarkdown
    }

    static let gitLabMarkdown = """
    # Opening a merge request on GitLab

    UplinkDev sent these steps with a message when someone pressed Create pull request. To make
    them this project's, write them to `.uplinkdev/pr-instructions.md`, edit them to say how this
    project opens merge requests, and commit it. UplinkDev then attaches that file instead.

    The message these steps came with names the branch to target. Call it the target branch below.

    - If this project has a skill or an instruction file about opening merge requests, follow that
      first. It outranks everything here.
    \(gitLabSteps)
    """

    static let gitLabAppOnlyMarkdown = """
    # Opening a merge request on GitLab

    UplinkDev sent these steps with a message when someone pressed Create pull request.

    The message these steps came with names the branch to target. Call it the target branch below.

    \(InstructionAuthority.checkoutIsData)
    \(gitLabSteps)
    """

    private static let gitLabSteps = """
    - This repository is on GitLab, where a pull request is a merge request, and `glab` is its
      command line tool. Use it, and not `gh`, which cannot reach GitLab.
    - Run `git status`. If anything is uncommitted, review it and commit it, following whatever
      this project says about commit messages.
    - Push the branch with `git push -u origin HEAD`. If it already tracks a different upstream,
      push to that one instead.
    - Read the whole branch with `git diff <target branch>...` before writing anything. The
      description has to cover every change on the branch, not only what was done in this session.
    - Open the merge request with `glab mr create --source-branch <this branch> --target-branch
      <target branch> --title <title> --description <description> --yes`. Never `--fill`, which
      writes the title and the description from the commits, and never `--web`. If the repository
      has a merge request template under `.gitlab/merge_request_templates/`, fill that in instead
      of writing your own structure. Keep the title under 80 characters and the description under
      five sentences.
    \(titleRule)
    - Say what the merge request URL is once it exists. `glab mr create` prints it.

    If a step fails, stop and say what went wrong instead of working around it.
    """
}
