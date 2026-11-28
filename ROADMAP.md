# Roadmap

What is being worked on, in roughly the order it will be done. Each item links to its issue once it
has one; the [issues](https://github.com/UplinkSwitchLLC/uplinkdev/issues) are where the detail and
the discussion live. Ideas for what should be here go to
[Discussions, Ideas](https://github.com/UplinkSwitchLLC/uplinkdev/discussions).

## Now: proving it on real machines

Everything below was built with tests and offscreen probes, and the first public releases are where
it meets real use.

- **A first walk through every pane on a real screen** ([#1](https://github.com/UplinkSwitchLLC/uplinkdev/issues/1)): Settings (Providers and Gateway, Agents,
  MCP Servers, Skills and Plugins, Launch Presets), Quick Launch (`⇧⌘N`), the Wire and Visual
  inspector tabs, the Fleet window (`⌥⌘L`), and a hand-off from the composer's agent picker.
- **Computer use against a real window** ([#2](https://github.com/UplinkSwitchLLC/uplinkdev/issues/2)): the two permission prompts, the indicator and `⌘⎋`, with
  the manual checks at the end of [docs/COMPUTER-USE.md](docs/COMPUTER-USE.md).
- **An OpenCode turn end to end** ([#3](https://github.com/UplinkSwitchLLC/uplinkdev/issues/3)). Its runner is tested against a scripted process only.
- **A real `glab mr create`, a real `gh issue create` from Send Feedback, and a plugin import from
  a link** ([#4](https://github.com/UplinkSwitchLLC/uplinkdev/issues/4)). Their arguments and parsing are tested against faked processes.
- **Drawing cost under load** ([#5](https://github.com/UplinkSwitchLLC/uplinkdev/issues/5)). The load audit in [docs/PERFORMANCE.md](docs/PERFORMANCE.md) ran the
  models with no window; the window's own cost with eight streaming workspaces is not measured yet.

## Next

- Scheduled automations: a task that starts a workspace on a schedule.
- A command line beyond `--seed-projects`.
- Remote hosts over SSH, and cloud hosts.

## Always

- Taking in upstream's work as it moves, through `Tools/rebrand.sh`, as
  [NOTICE.md](NOTICE.md) describes.
