# Contributing to UplinkDev

Thanks for your interest in contributing.

## Bugs and feature requests

Use Send Feedback in the app's Help menu, which opens an issue on the fork's private GitLab
project through `glab`, or open one at https://gitlab.com/uplinkswitch/uplinkdev/-/issues. Include:

- What you expected to happen.
- What actually happened.
- A minimal reproduction.
- Versions: UplinkDev, macOS, and the agent CLI involved.

## Working on a pull request

1. Fork the repository and create a branch from `develop`. `main` receives release merges only.
2. Add tests for the change. A decision that needs a test belongs in `Sources/Core`, not in a view.
3. Run `make lint`, `make swiftlint`, `make build` and `make test` before pushing, and
   `make test-browser` when the change touches the browser scripts. Zero warnings.
4. Use conventional commit messages: the changelog is generated from them via
   [git-cliff](https://git-cliff.org).
5. Open the pull request against `develop`. Keep the diff focused: refactors, feature work and
   dependency bumps belong in separate pull requests.

[CLAUDE.md](CLAUDE.md) is the full working agreement, and
[.github/upstream-workflows/branch-policy.yml](.github/upstream-workflows/branch-policy.yml) says which base each
branch prefix may target.

## Style

- Match the existing project conventions: `make lint` and `make swiftlint` are the source of truth.
- No comments in code beyond a one line `// TODO:`.
- British spelling, and no em dashes or en dashes anywhere.
- No drive-by refactors in feature pull requests.
- No emojis in code, copy, commit messages or pull request descriptions.

## Licence

By contributing, you agree that your contributions will be licensed under the GNU Affero General
Public License v3, as described in [LICENSE](LICENSE).
