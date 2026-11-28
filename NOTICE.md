# Notice

UplinkDev is a fork of Unified Dev, copyright Akira Foundation, published at
<https://github.com/akira-foundation/unified-dev-swift> under the GNU Affero General Public
License, version 3. The licence is unchanged and is in `LICENSE`; upstream's history is in
`CHANGELOG.md`, left as it was written.

The fork is maintained by Uplink Switch LLC. What it changes:

- The name. `Tools/rebrand.sh` rewrites upstream's name, bundle identifier and paths into this
  fork's, and nothing else, so the same script can be run over a later upstream tree before it is
  merged. The head of that script has the three commands.
- Where it is built. The fork is hosted on GitLab and has no hosted macOS runner, so upstream's
  GitHub workflows are kept in `.github/upstream-workflows` as a record of how upstream gates a
  merge, where GitHub does not run them. The gate here is `make build`, `make test`,
  `make test-browser`, `make lint` and `make swiftlint` on the machine doing the work.
- Where the app points. Feedback, the About window and the update check name this fork's own
  repository, not upstream's, so nothing written here is filed on a public tracker. The daily
  update check is off unless it is switched on in Settings, because the fork publishes no releases.
- What is added. `docs/GATEWAY.md` and the documents beside it describe the embedded gateway,
  the additional agent runners and the orchestration built on top.

Upstream is called Unified Dev throughout this file because that is its name. Everywhere else in
the tree the app is UplinkDev, and `make lint` holds that.
