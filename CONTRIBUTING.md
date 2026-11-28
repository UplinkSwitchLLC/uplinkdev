# Contributing to UplinkDev

Thanks for your interest in contributing.

## Questions and ideas

Ask in [Discussions](https://github.com/UplinkSwitchLLC/uplinkdev/discussions): Q&A for how
something works, Ideas for what UplinkDev should do next, Show and tell for what you built with it.

## Bugs and feature requests

Use Send Feedback in the app's Help menu, which opens an issue on this repository through `gh`
(or the new issue page when `gh` is missing or signed out), or open one at
<https://github.com/UplinkSwitchLLC/uplinkdev/issues/new/choose>. Include:

- What you expected to happen.
- What actually happened.
- A minimal reproduction.
- Versions: UplinkDev (About UplinkDev), macOS, and the agent CLI involved.

A security problem is not an issue: see [SECURITY.md](SECURITY.md).

A problem that is also in upstream's Unified Dev is still reported here first; the maintainers
pass it on to upstream when the fix belongs there.

## Working on a pull request

1. Fork the repository and create a branch from `main`.
2. Add tests for the change. A decision that needs a test belongs in `Sources/Core`, not in a view.
3. Run `make lint`, `make swiftlint`, `make build` and `make test` before pushing, and
   `make test-browser` when the change touches the browser scripts or the bridge. Zero warnings.
   Building needs macOS 26, an Apple silicon Mac and Xcode 26.
4. Use conventional commit messages: the changelog is generated from them via
   [git-cliff](https://git-cliff.org).
5. Open the pull request against `main` and fill in the template. Keep the diff focused:
   refactors, feature work and dependency bumps belong in separate pull requests.

Nothing builds a pull request for you: GitHub runs no workflow on this repository, because the
gate needs a macOS 26 machine. A maintainer runs the whole gate on one, has the change read by a
second reviewer, and merges it; your commits keep your name, and the pull request is closed with a
link to the commit that carries it.

[CLAUDE.md](CLAUDE.md) is the full working agreement, for people and for agents alike.

## Style

- Match the existing project conventions: `make lint` and `make swiftlint` are the source of truth.
- No comments in code beyond a one line `// TODO:`.
- British spelling, and no em dashes or en dashes anywhere.
- No drive-by refactors in feature pull requests.
- No emojis in code, copy, commit messages or pull request descriptions.

## Conduct

Everyone taking part is expected to follow the [Code of Conduct](CODE_OF_CONDUCT.md).

## Licence

By contributing, you agree that your contributions will be licensed under the GNU Affero General
Public License v3, as described in [LICENSE](LICENSE).
