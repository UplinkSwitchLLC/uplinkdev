# The OpenCode ACP protocol

**Nothing on this page was measured against `opencode`.** A hook on this Mac refuses to run the
`opencode` binary from a shell, because a second OpenCode server restarts every running OpenChamber
session in the middle of its turn, and that hook is respected rather than worked around. OpenCode 2.4.1
is installed (`/opt/homebrew/Cellar/opencode/2.4.1`); its changelog is the only source read.

UplinkDev therefore drives OpenCode the way it drives Kilo, which is an OpenCode fork measured on the
same day (`docs/KILO.md`), with the differences below. Treat every line as an assumption until
someone measures it from a context the hook allows.

## How UplinkDev invokes it

```
opencode acp
```

with the worktree as the working directory and empty `clientCapabilities`, as for Kilo.

## What is assumed from Kilo

- The handshake, `session/new` returning `configOptions` with a `model` and a `mode` option, and models
  chosen with `session/set_config_option` and a plain string. `ACPSession.decode` also reads `models`
  and `_meta.modelState` when OpenCode sends those instead, so either shape works.
- The modes `plan` and `code`. Plan is `plan`; everything else is `code`.
- `session/request_permission` for questions, `session/cancel` for Stop.
- Resuming by `session/resume` or `session/load`, whichever `initialize` advertises, and closing with
  `session/close` only when it is advertised.
- Tool names, input keys and `diff` content read as for Kilo.
- The model list from one short session in the scratch directory (`OpenCodeModelCatalog`).

## What is known to differ

- The changelog says `initialize` advertises `_meta.steering.supported` for the `_session/steering`
  extension, so OpenCode 2.4 puts `_meta` in `initialize` and Kilo 7.8 does not. UplinkDev ignores it:
  OpenCode does not accept a message mid turn here.
- `opencode acp` removes a session that a client creates with `session/new` and closes without
  prompting, which suits the model list: its short session leaves nothing behind.
- OpenCode 2.1 changed the SDK, HTTP and plugin contracts, so Kilo, a 1.x fork, may differ in places
  nobody has looked.

## The inline configuration

`OPENCODE_CONFIG_CONTENT` carries the same object Kilo takes in `KILO_CONFIG_CONTENT`: the gateway's
provider and the permission rules for the mode, built by `ACPDialect.environment`. Upstream OpenCode
documents the variable; the 2.4 changelog does not mention it, and Kilo ignores it, so whether 2.4
honours it is **not measured**. If it does not, a chat routed through the gateway falls back to
OpenCode's own default model and the permission rules do not apply. The permission keys and their
shapes (`"edit"`/`"bash"` as pattern objects, `"webfetch"` as a plain action) are Kilo's measured
schema, assumed for OpenCode.

## To measure

Run `scratchpad/cli-probe/scripts/rpc.py` against `opencode acp` from a context the hook allows, with
the messages in `kilo_msgs2.json`, and read `opencode debug config` (if it exists in 2.4) with
`OPENCODE_CONFIG_CONTENT` set. Then replace this page with what was seen.
