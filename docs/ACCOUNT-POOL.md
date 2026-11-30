# The Claude account pool

The owner may hold several Claude subscriptions. Each one is an account UplinkDev already knows: a
directory handed to the real `claude` binary through `CLAUDE_CONFIG_DIR`, signed in with `claude auth
login` in the embedded sign-in terminal (see [AGENTS-INTEGRATION.md](AGENTS-INTEGRATION.md), "A second
account per process"). The pool is a set of those accounts the owner has ticked, and it decides two
things: which of them a new Claude Code chat runs under, and where a chat goes when its account reaches
its usage limit.

It decides nothing else. It never reads, copies or moves a sign-in, never talks to Anthropic, and never
starts a process of its own: every turn is still the local `claude` under one account's directory, and
the move between accounts is the segment switch of [CHAT-SEGMENTS.md](CHAT-SEGMENTS.md), with the
conversation carried over by the hand-off delta. It applies to Claude Code alone.

## Membership

Settings, Agents, Claude Code has an Account pool section. It lists every Claude Code account the active
profile can reach (its own accounts or Unified's, and this Mac's `~/.claude`), each with a checkbox. A
ticked account is a member. "Add Claude account…" opens the same naming sheet and sign-in as "Add
account…" below it, so a new account is a directory under UplinkDev's own accounts root like any other.

Membership belongs to the profile that holds the accounts, as `ProfileAccounts.holder` gives it: a
profile that uses Unified's accounts shares Unified's pool, and a profile with accounts of its own has
its own. Removing an account leaves its id in the list, and an id that is no longer among the present
accounts is never picked.

## Linked accounts

A Claude Code account another app already signed in, such as one of Orca's profiles, can be
**linked** rather than signed in again. Linking adds an `agent_accounts` row whose `directory` is
that app's folder, exactly as written, and nothing else: no folder is made, nothing is copied, and
the sign-in is not touched. It is done by the workspace setup file's `claudeAccounts` key
([WORKSPACE-SETUP.md](WORKSPACE-SETUP.md)); there is no button for it.

It is the only safe way for two apps to share one sign-in. Claude Code keeps the sign-in of an
account that is not `~/.claude` in the login Keychain under `Claude Code-credentials-<first 8 hex
of sha256 of the CLAUDE_CONFIG_DIR path>`, so a sign-in belongs to the exact path string. UplinkDev
starts `claude` with `CLAUDE_CONFIG_DIR` set to the linked path, the CLI finds the same Keychain
item the other app uses, and a token it refreshes is refreshed for both. Copying the credential
instead would make two holders of one refresh token, and the first to refresh would sign the other
out. Because the path string is the key, the setup file's path has to be the one the other app uses;
`--workspace-summary` says "signed in (keychain)" when the item for that exact path is there.

An account is owned only when its folder is `<support>/AgentAccounts/<provider>/<id>`, where
`<support>` is the folder of this build's database with links resolved, and `AgentAccounts`, the
provider folder and the account folder are each a real folder, checked with `lstat`, never a
symbolic link (`AgentAccountLink.ownedDirectory(of:support:)`). Every other non-default account is
linked: another app's folder, a folder that merely has a component named `AgentAccounts`, and an
account under an `AgentAccounts` that points elsewhere. That one function decides removal, the
orphan sweep, Sign In Again and the Keychain cleanup, and the same walk gates a new sign-in:
creating an account under an `AgentAccounts` or provider folder that is a link is refused with
"UplinkDev's accounts folder is a link to somewhere else, so it did not sign in there: <folder>",
and the setup file's "inside UplinkDev's own accounts folder" refusal uses it too. The support
folder itself may be a link (the whole `Application Support/UplinkDev` moved elsewhere): it is
resolved first, and everything below it is checked. The decision is taken once, where the accounts are read
(`AgentAccountRoster.standings(support:)`), and carried on `AgentAccountStanding.isLinked` and
`AgentAccountPanel.Row.isLinked`, which the Settings row's Linked chip reads. For it, UplinkDev:

- **removes by forgetting.** Remove in Settings forgets the row, frees the project and profile choices
  and the chats recorded on it, as for any account, and leaves the folder, its transcripts and its
  Keychain items as they are. The warning says so: "This forgets the account. Its folder belongs to
  another app and is left as it is, with the sign-in kept in your keychain."
- **never signs it in again.** Sign In Again is not offered, since it would write the other app's
  Keychain item; when the CLI reports it signed out, the notice says to sign it in again in the app
  that owns the folder.
- **never lists it as an unfinished sign-in.** The orphan sweep reads only UplinkDev's own accounts
  folder.

What is not defended: the folder is deleted by path after the check, so a process running as the
same user that swaps a parent folder for a link between the check and the delete could redirect
it. Such a process can already delete the folder itself, and removal deletes by path as it did
before linking existed.

A linked account is a member of the pool like any other. `AgentAccountLinkTests` holds all of this.

## What it saves

One setting, `agents.claudePool`, JSON, read and written by `ClaudeAccountPool`:

```json
{
  "autoPick": true,
  "rotation": "ask",
  "members": [{ "profile": "unified", "accounts": ["default.claudeCode", "work"] }],
  "cooldowns": [{ "account": "work", "until": "2026-08-25T19:50:00Z", "source": "cli" }],
  "picks": ["default.claudeCode", "work"]
}
```

`rotation` is `off`, `ask` or `automatic`. `source` is `cli`, `quota` or `assumed`. `picks` is the order
the accounts were last picked in, the oldest first. A setting that cannot be read is an empty pool that
asks; a key it does not know is ignored and the rest is kept. There is no table and no migration.

## Status

Each member reads one of:

- **Ready.**
- **Active in N workspaces**, counting the workspaces with a chat mid turn or waiting on the owner whose
  `sessions.account_id` is that account (`ClaudeAccountPool.activeWorkspaces`).
- **Rate-limited until 19:50, resets in 2h 3m**, while it has a cooldown. The countdown is redrawn every
  second.

A cooldown is recorded when a turn on the account stops on the usage limit
(`TurnStopCause.usageLimit`, see "The limit stop and the resume" in [CHAT-SEGMENTS.md](CHAT-SEGMENTS.md)).
Its end is, in this order, the `resetsAt` the CLI wrote on the limit line
(`api_error_params.rate_limit_info.resetsAt`), the reset of the account's last quota reading (the latest
reset of a spent window, or the nearest reset when no window reads spent), and an hour from now when
neither names a time in the future. It ends when that time passes or when a turn on the account
succeeds.

## A new chat

When a Claude Code chat sends its first message, `ClaudeAccountPool.placement` looks at it before the
runner is built. It picks only when all of these hold:

- the project has no account chosen and the profile no default for Claude Code, so the account resolved
  is this Mac's own (`AgentAccountChoice.Reason.providerDefault`): a chosen account always wins;
- the launch is allowed: a profile that refuses to run without its own account still refuses, because
  `AgentAccountLaunch` is asked first and the pool never sees a refused launch;
- auto-pick is on and the pool has two members or more;
- the chat has no account recorded and no conversation yet, and its model is not a `gateway:` model.

The members not in cooldown are ranked by the fullest window of their last quota reading (an account
with no reading counts as unused), then by fewest active workspaces, then by the one picked longest ago,
so two chats started in the same second go to different accounts. The pick is written to
`sessions.account_id` by `AgentSessionSettlement` and `AgentSessionRecord`, exactly as the resolved
account is on a first send, so the conversation resumes under the directory it started in. When every
member is in cooldown the chat runs the account it would have run anyway.

A chat recorded on a member stays on it from then on, while the project has no choice of its own, the
account is still a member and still present. Otherwise the chat follows the account it resolves to, and
moves with the notice `AgentSessionSettlement` gives.

## The limit

After every Claude Code turn the pool reads the turn's end. A clean turn clears the account's cooldown.
A limit stop records one and then, by the setting "When an account hits its limit":

- **Off**: nothing more. The menu bar panel still offers the other accounts, as it always did.
- **Ask**, the default: a notice says the account reached its limit and names the member the pool would
  pick, and the menu bar panel's offer lists that member first. Its button moves this chat alone, with
  the resume the offer describes, and does not change the project's account.
- **Move automatically**: the chat moves to that member at once and the interrupted turn is sent again.
  The move is `AgentTurnRestart` with `keepsProjectChoice`, which goes straight to `AgentSwitch` and
  `Store.switchSegment`, and `InterruptedTurnResume` queues the resume with its fixed instruction. The
  queue does not drain to the old account first.

When the other members are all in cooldown, the notice says so and names the first to reset and when,
and nothing moves. Nothing is offered or moved for a chat whose model is a `gateway:` model, since the
subscription is not what limited it, for a chat whose account is the project's chosen one (the menu bar
offer stays what it was, and choosing there changes the project's account), for a chat whose account is
not a member, and for a pool of one.

## Not measured

- No usage-limit stop has been seen on the stream with `api_error_params`. The reset time is read from
  `Tests/fixtures/claude-usage-limit.ndjson`, line 2, whose fields come from the binary (`claude
  2.1.309`). A real line without them falls back to the quota reading, then to an hour.
- The pool reacts to the turn's `result` line. A limit stop that ends without one records no cooldown
  and moves nothing, and the owner's next message is sent as before.
- The menu bar panel shows the quotas of the account the project resolves to, not the member a pooled
  chat runs under.

---

[Profiles](PROFILES.md) · [Chat segments](CHAT-SEGMENTS.md) · [Agent CLIs](AGENTS-INTEGRATION.md)
