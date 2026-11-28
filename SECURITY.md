# Security Policy

## Reporting a vulnerability

Report it privately, through GitHub: on this repository's
[Security tab](https://github.com/UplinkSwitchLLC/uplinkdev/security), choose **Report a
vulnerability**. Only the maintainers see the report. If you cannot use GitHub, write to
[hello@uplinkswitch.com](mailto:hello@uplinkswitch.com) with "UplinkDev security" in the subject.

Do not open a public issue or discussion for it.

Things that matter most here, because of what the app does: the embedded gateway (it listens on
the loopback interface and holds provider keys), the MCP bridge and who may call what through it,
computer use and its gates, and anything that lets a workspace reach outside its worktree when it
should not.

We will confirm receipt within 72 hours and send a fuller answer, with the next steps, within
7 days.

A vulnerability that is also in upstream's Unified Dev is passed on to Akira Foundation through
their own policy once you agree.

## Disclosure policy

We follow coordinated disclosure. After a fix is released, we publish a security advisory on this
repository with credit to the reporter, unless they prefer to remain anonymous.

## Supported versions

| Version | Status |
|---------|--------|
| Latest release | Supported |
| Older | Upgrade to the latest release; the app checks for it once a day |
