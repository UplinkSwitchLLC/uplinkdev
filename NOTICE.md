# Notice

UplinkDev is a fork of Unified Dev, copyright Akira Foundation, published at
<https://github.com/akira-foundation/unified-dev-swift> under the GNU Affero General Public
License, version 3. The licence is unchanged and is in `LICENSE`; upstream's history is in
`CHANGELOG.md`, left as it was written, and every commit upstream made is kept in this
repository's history under its original author.

The fork is maintained by Uplink Switch LLC and published at
<https://github.com/UplinkSwitchLLC/uplinkdev>. It is not made or endorsed by Akira Foundation,
and a problem found in UplinkDev belongs on this fork's issues, not upstream's. What it changes:

- The name. `Tools/rebrand.sh` rewrites upstream's name, bundle identifier and paths into this
  fork's, and nothing else, so the same script can be run over a later upstream tree before it is
  merged. The head of that script has the three commands.
- Where it is built. The maintainers merge on a private GitLab project, which has no hosted macOS
  runner, and every merge is pushed to the GitHub repository above. Upstream's GitHub workflows are
  kept in `.github/upstream-workflows` as a record of how upstream gates a merge, where GitHub does
  not run them. The gate here is `make build`, `make test`, `make test-browser`, `make lint` and
  `make swiftlint` on the machine doing the work.
- Where the app points. Send Feedback and Submit a Prompt open an issue on the fork's own GitHub
  repository, never upstream's; the About window and the Help menu's readme link point at the same
  repository. The daily update check reads that repository's releases, and is on unless it is
  switched off in Settings.
- How it is signed. Releases are signed with a Developer ID issued to Kendra Holdings LLC and
  notarised by Apple, so macOS names Kendra Holdings LLC as the developer when the app is first
  opened.
- What is added. `docs/GATEWAY.md` and the documents beside it describe the embedded gateway,
  the additional agent runners and the orchestration built on top.

Upstream is called Unified Dev throughout this file because that is its name. Everywhere else in
the tree the app is UplinkDev, and `make lint` holds that.
