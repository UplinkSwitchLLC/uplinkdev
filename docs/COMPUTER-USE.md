# Computer use

An agent in a workspace can be allowed to see and act in the windows of other apps on this Mac: a
native app it is building, or real Chrome beside the WebKit browser pane. It is off for every
workspace until the owner turns it on, it reaches only the apps the owner ticks, it is never able
to reach a short list of apps whatever is ticked, it shows that it is on while it is on, and
Command-Escape stops it everywhere at once.

The decisions are all in `Sources/Core/ComputerUse/` and tested through fakes in
`Tests/CoreTests/ComputerUse*Tests.swift`. The parts that touch macOS (ScreenCaptureKit,
Accessibility, CGEvent, the Carbon hot key, the status item) are in
`Sources/UplinkDev/System/ComputerUse/`, each behind a small protocol, and nothing in the test
suite calls them.

## The switch

`ComputerUseSwitch` is per workspace, stored under the settings key
`workspace.<id>.computerUse`, and off when the row is missing. It is saved from one place,
`ComputerUseSection`, the sheet behind **Computer Use…** in a workspace's menu, and
`Tools/house-rules.sh` refuses `ComputerUseSwitch.save`, `ComputerUseSwitch.key` and the raw key
anywhere else. The reach suite (`OrchestratorUnaskedReachTests`) calls every bridge tool with every
role and arguments naming the key, and proves the switch and the allow list are still unset after
each call.

Two things can turn it off from elsewhere, and neither can turn it on: the **Turn Off** button in
the banner and in the status item's menu, and the kill switch. Both go through
`ComputerUseSwitch.turnOff`, which only ever deletes the row.

An orchestrator never gets it: the item is disabled in an orchestrator's menu, every tool refuses
an orchestrator by its row and by how its chat was launched, and
`OrchestratorToolGuard.refusedBridgeTools` names all seven.

## The allow list

`ComputerUseAllowList`, stored as a JSON array of bundle ids under
`workspace.<id>.computerUseApps`, saved from the same sheet and guarded by the same block. The
sheet offers the regular apps that are running, minus the ones that are never reachable, plus any
already ticked. Computer use only ever sees windows of apps on that list; **an empty list reaches
nothing even with the switch on**, and the tools say so.

**Ticking a browser exposes everything that browser is signed in to.** The allow list works on
bundle ids, so once Safari or Chrome is ticked the agent can open any site in it, a web password
manager, mail or a bank included, and read it through the picture and the tree. That cannot be
policed from outside the browser, so it is said at the moment of choice instead:
`ComputerUsePolicy.browsers` lists the browsers (Safari, Chrome and its channels, Chromium, Arc,
Dia, Edge, Brave, Firefox, Orion, Vivaldi, Opera and others), and the sheet shows
`ComputerUseAllowList.browserWarning` under any ticked browser: the agent will see and act in every
site it is signed in to, and a separate browser profile kept for testing, or UplinkDev's own WebKit
browser pane, is the safer choice. As a courtesy, `computer_tree` on a browser window replaces the
value of a text field whose title or description contains "password", "passcode", "one-time",
"otp", "verification code", "card number", "cvv", "cvc" or "security code" (in any case) with its
length (`ComputerUsePolicy.looksSensitive`). That is a courtesy filter, not a boundary: a label
it does not know, a picture of the page, or the page's own text still shows what the site shows.

## What it can never touch

`ComputerUsePolicy.verdict` decides each window, in this order, and the order is tested:

| Refused | Why |
| --- | --- |
| UplinkDev's own process, and any bundle id starting `com.uplinkswitch.uplinkdev.` | An agent must not press its own approval card or change its own settings |
| A window macOS names no app for | Nothing to check it against |
| System Settings | It changes what every app may do |
| Keychain Access, Passwords, 1Password, Bitwarden, LastPass, Dashlane, KeePassXC | They hold passwords |
| Terminal, iTerm2, Warp, kitty, Ghostty, Alacritty, Hyper, WezTerm | Typed commands would run outside the agent's own tool guard |
| VS Code, Cursor, Zed | The same, through the terminal built into each |
| Script Editor, Automator, Shortcuts | They run scripts with this Mac's permissions |
| The login window, the password dialog (`SecurityAgent`), the Dock, Control Centre, Notification Centre, Spotlight | They reach every app or the Mac itself |
| A window that is not on the normal window layer | Menus, panels and status items |
| An app the owner has not ticked | The allow list |

The deny list beats the allow list: ticking Terminal changes nothing. The list is by bundle id in
`ComputerUsePolicy.denied` with the reason beside each, and the reason is what the agent is told.

Inside an allowed app:

- **Typing into a password field is refused.** Before typing, the app reads the focused element
  through Accessibility; `ComputerUsePolicy.isSecure` (subrole `AXSecureTextField`) refuses it, and
  so does not being able to tell what has focus. A tree never carries a password field's value.
- **A chord cannot reach a password field either.** `computer_key` asks Accessibility for the
  focused element first, the same way, and `ComputerUsePolicy.chordRefusal(_:focus:)` decides:
  every chord is refused while a password field has focus; when focus cannot be told, only the
  navigation keys (the arrows, tab, return, escape, home, end, page up and page down, with or
  without Shift) are pressed, so Command-V, Command-C, Command-X, Command-A and plain letters are
  refused.
- **Key chords are limited.** `ComputerUsePolicy.deniedChords` refuses Command-Q, the log out and
  lock screen chords, Command-Space, Command-Tab, the display screenshot chords
  (Shift-Command-3, 4, 5, 6), Force Quit, Command-Escape (the stop key), Mission Control and Spaces
  (Control and an arrow), the Dock toggle and F11.
- **Typing is at most 2,000 characters a call, a scroll at most 50 lines each way.** Text is
  typed a few characters at a time (`ComputerUseTyping.chunks`: at most 8 characters and 16 UTF-16
  units, never splitting a character), with a short pause between, and before each piece the desk
  checks the call is not cancelled and the kill switch is not tripped. A call stopped midway says
  how many characters were typed before it stopped.
- **Rate limits:** 60 looks and 30 actions a minute per workspace (`ComputerUseRateLimit`).

## Where an agent may point

Never at a raw screen position. A target is either:

- an element id like `ax:12` from the last `computer_tree`. `ComputerUseTreeSnapshot` holds the
  mapping from id to the element's path in the window's tree, its role and its frame. The ids are
  good until the next click, type, key or scroll in that workspace, or the next tree; after that
  the id is refused with a sentence saying to read the tree again. The snapshot also keeps a
  `ComputerUseFingerprint` of each element (role, subrole, title or description, identifier and
  frame rounded to whole points). The app walks the path again and presses only if the element
  there has the same fingerprint, so a changed interface that put another element of the same role
  at that path is refused with the same sentence; or
- a point `{"x", "y"}` in the pixels of the last `computer_screenshot` of the same window.
  `ComputerUseShot` reads the picture's size from its PNG header, scales the point to the
  window's frame in points, and refuses it outside the picture or the window.

A click on an element that has an Accessibility press action is performed with
`AXUIElementPerformAction(kAXPressAction)`, which moves nothing. Anything else, and every key,
text and scroll event, is a `CGEvent` posted to the window's process with `postToPid`, so the
owner's pointer and frontmost app are left alone. Some apps ignore events delivered that way;
that is a limit, not a fault. No window is ever brought forward.

## The tools

Workspace role only, served (`isServed`) only to a workspace whose switch is on while the kill
switch is not tripped, so an agent that may not use them does not see them listed. None is in
`BridgeToolApproval.selfApproved`, so each call stops on the permission card unless the owner
allowed it. Every check uses the calling workspace from `BridgeIdentity`, never an argument.

| Tool | Arguments | Answer |
| --- | --- | --- |
| `computer_windows` | none | The reachable windows as `{window, app, bundle, title, frame}`, fenced as untrusted, and how many others were left out |
| `computer_screenshot` | `window` | A PNG of that one window, longest side at most 2,048 pixels, refused over 4 MB |
| `computer_tree` | `window`, `max_depth` (1 to 25, default 10) | The Accessibility tree, at most 500 elements, each with `id`, `role`, `subrole`, `title`, `value`, `enabled`, `pressable` and `frame` inside the window in points, fenced as untrusted |
| `computer_click` | `window`, `target` | A sentence saying how it clicked |
| `computer_type` | `window`, `text` | How many characters were typed |
| `computer_key` | `window`, `keys` such as `cmd+s` | The chord pressed |
| `computer_scroll` | `window`, `target` (optional, the window's middle), `dx`, `dy` in lines | Where it scrolled |

`window` is the number `computer_windows` gives, which is the window server's window number.
Window titles, Accessibility titles and values are written by the app, so they arrive between the
markers every bridge answer quoting untrusted text uses (`ComputerUseUntrustedText.wrap`), and
nothing an app wrote is ever printed outside them.

An agent sees the tools from the next time its agent process lists the bridge's tools; the bridge
sends no change notice, so a chat already running when the switch is turned on may need a new
session.

## Permissions

| Permission | macOS API it gates | Needed for |
| --- | --- | --- |
| Screen Recording | ScreenCaptureKit: `SCShareableContent`, `SCScreenshotManager.captureImage` with `SCContentFilter(desktopIndependentWindow:)`; also window titles from `CGWindowListCopyWindowInfo` | `computer_screenshot`, titles in `computer_windows` |
| Accessibility | `AXUIElement*` reads and `AXUIElementPerformAction`, and posting `CGEvent`s to another process | `computer_tree`, `computer_click`, `computer_type`, `computer_key`, `computer_scroll` |

A tool call only **checks** them, with `CGPreflightScreenCaptureAccess()` and
`AXIsProcessTrusted()`, and never asks: when one is missing the tool refuses with a sentence naming
the System Settings pane. The sheet shows both states with a **Request…** button each, which calls
`CGRequestScreenCaptureAccess()` or `AXIsProcessTrustedWithOptions` with the prompt option, and
only the owner's click runs them. macOS may need UplinkDev reopened after granting either.

`Resources/Info.plist` carries `NSScreenCaptureUsageDescription`. No entitlement is needed: the
app is not sandboxed, and the hardened runtime has no entitlement for ScreenCaptureKit,
Accessibility or event posting (`com.apple.security.automation.apple-events` is for Apple Events,
which this does not send), so there is no `Resources/UplinkDev.entitlements`.

## Seeing that it is on

- **A banner** at the top of each workspace that has it on: "Computer use is on for
  <workspace>", in the warning colour, with **Computer Use…** and **Turn Off**. Its dot pulses
  (`PulsingDot`) while a command is running.
- **A menu bar item** while any workspace has it on, with the same sentence, a **Turn Off for**
  item per workspace and **Stop Computer Use**. Its dot pulses while a command runs.
- **macOS's own screen recording indicator** appears in the menu bar while a picture is taken.
  UplinkDev does nothing to suppress it.

## The kill switch

Command-Escape, registered with Carbon `RegisterEventHotKey` only while some workspace has the
switch on (so the chord is not taken from other apps the rest of the time; it needs no
Accessibility permission and no event tap), and **Workspace > Stop Computer Use** with the same
key. Either one:

1. trips `ComputerUseKillSwitch` in `ComputerUseControl`, which cancels every command in flight
   (one that was running answers that it was stopped and that some of it may have happened) and
   forgets every tree and picture;
2. deletes the switch row of every workspace, archived ones included;
3. posts a notice saying how many were turned off.

Until the owner turns a workspace's switch on again by hand in its sheet, every workspace is
treated as off, even one whose row could not be deleted.

## What is logged

`ComputerUseAudit` keeps the last 200 calls in memory, across workspaces, and the sheet lists the
workspace's own under **What it just did**: the time, the tool, the app and window title, and the
sentence the agent was given or the refusal. **Pictures are never kept**, only their size. Nothing
is written to disk, so the list is empty after UplinkDev restarts.

## Checking it by hand

Nothing on the app side is exercised by the test suite. Five minutes in the dev copy
(`make dev-fast`):

1. A workspace's menu shows **Computer Use…**; the sheet shows the switch off, no apps ticked, and
   both permissions with their state. No banner, no menu bar item.
2. In a chat there, ask the agent to list its tools: no `computer_` tool.
3. Turn the switch on and tick TextEdit (open a document first). The banner and the menu bar item
   appear. Start a new chat and ask for `computer_windows`: it asks you, then lists only TextEdit.
4. With Screen Recording not allowed, ask for a screenshot: it refuses naming the pane, and no
   macOS dialog appears. Press **Request…** in the sheet, grant it, reopen the dev copy, and the
   screenshot comes back with macOS's recording indicator showing.
5. Allow Accessibility the same way. `computer_tree`, then click a toolbar button by its `ax:` id,
   then type into the document: the pointer does not move and TextEdit stays behind.
6. Tick Safari: the warning about every signed in site shows under it. Ask it to type into a
   password field (Safari's sign in page), then to press `cmd+v` there: both refused.
7. Ask for `computer_key` with `cmd+q`: refused. Ask for a Terminal window after ticking it: never
   listed.
8. While a long `computer_type` (a thousand characters) runs, press Command-Escape: it stops
   midway and says how many characters it typed. While a long `computer_tree` runs, press Command-Escape: the notice says it was stopped, the
   banner and the menu bar item go, the sheet's switch is off, and the next call is refused.
9. Quit the dev copy with the switch off and check another app still receives Command-Escape.
