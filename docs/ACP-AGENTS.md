# Custom ACP agents

Any command line agent that speaks the Agent Client Protocol over stdio can run a UplinkDev chat. The
owner registers it in Settings, Agents, Custom agent; the chat is then of kind `.custom` and runs on
`ACPRunner` like Grok, Antigravity, Kilo and OpenCode.

## What an agent is

`CustomAgent` (`Sources/Core/Agent/CustomAgent.swift`), with a typed `CustomAgentID`:

| Field | Meaning |
| --- | --- |
| `name` | What the composer and Settings show. Two agents may not share one. |
| `executable` | A path, `~` allowed, or a command found on the login shell's `PATH` through `Shell.which`. |
| `arguments` | What follows it, for example `["acp"]` or `["--experimental-acp"]`. |
| `environment` | Variables for the process, merged after the account environment. |
| `modelMechanism` | `none` (the agent picks), `configOption` (`session/set_config_option` `model`), or `flag(name)` (a launch argument; a change of model starts a new process). |
| `approveEverythingArguments` | Added in Bypass. With none, Bypass answers every question "allow once" itself. |
| `gatewayVariable` | A variable that receives an OpenCode style inline configuration naming the gateway as provider `uplinkdev`. |
| `gatewayBaseURLVariable`, `gatewayTokenVariable` | For agents that take an OpenAI base URL and key from the environment, such as `OPENAI_BASE_URL` and `OPENAI_API_KEY`. Both or neither. |

The list is JSON under the settings key `agents.custom` (`CustomAgentList`, loaded and saved like
`ModelPresetList`). `CustomAgentWording.problems(with:)` and `CustomAgentList.problems(with:)` give the
validation as sentences, and Save waits until there are none.

## Secrets

A value written `keychain:<reference>` is read at launch from the `UplinkDev Gateway` keychain service,
the one `GatewaySecrets.keychain()` holds, so no secret sits in the settings table. A reference the
keychain lacks leaves the variable out. Two ways to use it:

- Mark a variable Secret in the editor: on Save its value is written to the keychain as
  `agent.<agentID>.<NAME>` and the setting keeps `keychain:agent.<agentID>.<NAME>`. Deleting the agent
  deletes those items.
- Point at a key the gateway already holds: `keychain:provider.<providerID>` reads the key of that
  gateway provider.

## Models

A custom chat names its agent in the model string: `<agentID>::<model>` (`CustomAgentModel.parse` and
`format`). An empty model part, `<agentID>::`, is the agent's own default. `<agentID>::gateway:<name>`
routes the chat through the gateway with that model, for an agent that has a gateway variable.

`CustomAgentModelCatalog` lists every registered agent whose executable is found: it opens one short
session in the scratch directory, reads the models the agent advertises (`configOptions`, `models` or
`_meta.modelState`, whichever it sends), closes it, and caches the answer for fifteen minutes or until
the agent is edited. Each becomes `<agentID>::<model>`, shown as `<Agent name>: <model>`. An agent that
lists none, or fails, is offered once as `<agentID>::` under its own name.

## Running

`ACPRunner` is created with the `.unregistered` placeholder for a custom chat and finds the agent in
the registry when it connects, by the id in the model, so an edit applies to the next process. A chat
whose agent was deleted fails its send with `CustomAgentError.notRegistered` and starts nothing.
`ACPDialect.custom(agent)` builds the dialect. Resuming uses `session/resume` or `session/load` as
`initialize` advertises, falling back to a new session; `session/close` is sent only when advertised.

The Test button in the editor runs `CustomAgentProbe.handshake`: `initialize` only, then the process
is ended. It answers with the agent's own name and version, or why it did not answer.

## Templates

The editor offers two one-click templates. **Both are unverified**: neither CLI was installed or
measured here, so the arguments are what their documentation suggested at the time.

| Template | Executable | Arguments | Model | Bypass |
| --- | --- | --- | --- | --- |
| Gemini CLI | `gemini` | `--experimental-acp` | flag `--model` | `--yolo` |
| Kiro CLI | `kiro-cli` | `acp` | none | none |

`docs/ANTIGRAVITY.md` says why Gemini CLI refuses a personal Google sign in; it may still work with an
API key set as `GEMINI_API_KEY` in the agent's own environment, ideally as `keychain:<reference>`. The
inherited one is stripped, as every `GEMINI` variable is, before the agent's own are added.
