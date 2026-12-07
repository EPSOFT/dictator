# Contributing to Agent Harness

Agent Harness is built so that new abilities are small, local changes. Everything the app can do can also be done
from the AI Assistant chat: the window is just a view over the same controls the agent uses.

```
Telegram AI Assistant chat ──unix socket──▶ ClientServer (/v1/*)        ──▶ AgentLink ──vsock──▶ Hermes in the VM
                                                                                                │
Hermes tools (mcp__<service>__<tool>) ──▶ harness_mcp.py ──▶ ProxyServer /harness/<service>/<tool>
                                                             └─▶ ToolRouter ──▶ ToolHandler (one per service)
```

Dictator is the submodule `tools/agent-harness` of Telegram for macOS and builds only inside that checkout; README →
Install says how to check it out, build it and land a change. Only guides live in this repository. Reports, audits,
plans, coverage maps and speed notes stay outside it, and `.gitignore` keeps the old ones out.

From the Telegram checkout, `tools/tgdocs/tgdocs search "<words>"` searches these guides together with Telegram's, and
`tools/tgdocs/tgdocs module <Name>` describes any Telegram package this table names (`LocalAgent`, `AIAssistantUI`,
`AssistantStudio`, …): its screens, libraries, hooks, dependents and the command that runs its tests.

## Where things live

| You want to add | Edit | Test in |
|---|---|---|
| A plugin (CLI, API, MCP server) | one `.md` file in `plugins/` | `PluginManifestTests` |
| A tool the agent can call | a `ToolService` + `ToolHandler` in `Sources/HarnessCore/Tools/` | `ToolServicesTests` |
| A setting the agent can change from chat | `HarnessControls` + `HarnessTools.swift` | `ToolServicesTests` |
| A Telegram action | `telegram-tools.json` and its area file in `Packages/LocalAgent/Sources/LocalAgent/Areas/` | `LocalAgentEngineActionTests` |
| A chat feature in Telegram | `packages/AIAssistantUI`, records in `Packages/LocalAgent/Sources/LocalAgent/AIAssistantHistory.swift` | `AIAssistantConversationsTests` |
| What the agent can build in Telegram (add-ons, starters, the add-on guide) | `packages/AssistantStudio` in Telegram, then regenerate `GuestAddons.generated.swift` and `docs/assistant-capability-guide.md` ([docs/building-ui.md](docs/building-ui.md#knowledge)) | `StarterTests`, `AddonToolsTests` |
| Changes to Telegram's own screens | the fast design lane `change_design` in `Sources/HarnessCore/Design`, the `loom_*` tools in `packages/Loom/Sources/LoomTools/Agent` and `Areas/LoomActions.swift`, the guide in `GuestFiles.screenChangeGuide` | `DesignLaneTests`, `AgentToolsTests` (LoomTelegram), `AddonToolsTests` |
| Message widgets and games | `Sources/LoomWidgetKit`, `GuestWidgets.swift` | `LoomWidgetTests` |
| A client endpoint | `ClientServer.swift` (chat, status, controls) or `ClientServer+Workspace.swift` (tasks, automations, plugins, models, agents, memory), and `LocalAgentClient.swift` | `AgentBridgeTests`, `LocalAgentClientTests` |
| A chat command that works without the model | a handler method in `Sources/HarnessCore/Commands/<Topic>Commands.swift` and one `ChatCommand` line, with its help, in `ClientServer.commands`; `/commands` and every client get it | `ClientCommandsTests` |
| A chat command that runs a prompt | `commands:` in the plugin's `.md` front matter (`name: prompt with {args}`) | `PluginManifestTests` |
| A way for agents to work together | `Tools/TaskTools.swift` (`ask_agent`, `ask_agents`, `delegate_to_agent`), `BackgroundTasks.Delegation`, `CustomAgents` | `AgentTeamTests` |
| A kind of real-world job (outreach, booking, staff) | `Missions.swift`, the `missions` skill in `GuestSkills.swift` | `MissionsTests` |
| VM boot, provisioning, health and plugin installs | `Harness+Lifecycle.swift` | `HarnessCoreTests`, `PairingAndPluginTests` |
| The model key, pairing and model choice | `Harness+Credentials.swift` | `PairingAndPluginTests` |
| Limits, VM resources and disk | `Harness+Controls.swift` | `ToolServicesTests` |
| The remote control bot (Bot API polling, pairing, owner filter, streamed replies, media both ways, ephemeral group commands, inline answers) | `Sources/HarnessCore/TelegramBot/` | `TelegramBotEphemeralRulesTests`, `TelegramBotSingleReplyTests`, `TelegramBotEphemeralRunnerTests`, `TelegramBotSendGlueTests`, `TelegramBotRulesTests`, `TelegramBotRunnerTests`, `TelegramBotStreamTests`, `TelegramBotStreamingRunnerTests`, `TelegramBotIncomingMediaTests`, `TelegramBotOutgoingMediaTests`, `TelegramBotMediaRunnerTests`, `TelegramBotDeliveryDivertTests`, `TelegramBotHarnessTests` |

## Plugins

A plugin is one Markdown file: front matter, a guide, and an optional `bash setup` block. See
[plugins/README.md](plugins/README.md) for the format. Built-ins live in `plugins/`; users' own files live in
`~/Library/Application Support/AgentHarness/plugins/`. The agent can write one from chat with
`create_plugin { markdown }` and share one with `export_plugin`.

- `kind: vm` installs into the VM (`install_plugin`); the guide is copied to `~/.harness/plugins/<id>/GUIDE.md`.
- `kind: mcp` is an MCP server on the Mac, connected with `add_mac_server` after the user approves it on the Mac.
- An MCP server that runs inside the VM needs no plugin: the agent installs what it needs (Node or uv go into
  `~/.local` without sudo), checks the command starts and calls `add_vm_server { id, command, args, secrets }`.
  `HarnessConfig.vmServers` keeps the list, `GuestScripts.vmServerLines` writes it into Hermes' config at boot, and
  removed ids go to `retiredVMServers` so the next boot unsets them.

When the user says "connect my Gmail", the agent calls `connect { service }`. It matches loose words against plugin
ids, names, summaries and the aliases in `PluginToolHandler.aliases`, installs the plugin, asks for each missing
secret in Agent Harness and opens the first link it finds in each secret's description (built-in plugins only). So
write secret descriptions as "What it is: site.com/page/where/you/get/it". Add an alias when users would call the
service something else ("todo" → todoist).

## Tool services

A service is a static spec plus a handler.

```swift
extension ToolCatalog {
    public static let weather = ToolService(id: "weather", instructions: "Forecasts for the user's cities.", unavailable: "weather is not available", tools: [
        tool("forecast", "The forecast for a city.", ["city": ["type": "string"]], required: ["city"])
    ])
}

final class WeatherToolHandler: ToolHandler {
    func call(_ tool: String, body: Data) -> ToolReply {
        let arguments = ToolArguments(body)
        switch tool {
        case "forecast":
            return .ok(["city": arguments.trimmed("city"), "forecast": "sunny"])
        default:
            return .fail("unknown weather action")
        }
    }
}
```

Then:

1. Add the service to `ToolCatalog.services`. The VM's MCP config and `harness_mcp.py` are generated from it.
2. Register the handler: `proxy.tools.register("weather", WeatherToolHandler())`. Until it is registered, calls
   return the service's `unavailable` text.
3. Changing tool names changes the agent generation, which starts fresh agent sessions. Telegram re-seeds them from
   the visible chat, so nothing the user sees is lost.

Return `.ok(...)` or `.fail("...")` and write error text for the model: say what to do next.

## Chat controls and approvals

`HarnessControls` is a struct of closures the app fills in (`Harness.controls()`), so handlers never reach into the
app. Anything that loosens security or raises spending must go through `controls.confirm`, which shows an alert on
the Mac. Tightening never asks. The rule is `deny < confirm < allow`: moving right asks.

A change that only takes effect after the agent restarts (approvals, VM MCP servers) calls
`restartWhenIdle(reason:)`. It waits, however long it takes, until no chat is answering and no background task runs,
and requests that arrive meanwhile share that one restart. Never restart the agent under a running task.

Never let the agent:

- read or move secrets (they go from the Keychain to the VM as environment variables only);
- reach secret chats or service notifications;
- approve its own confirmation.

With "Run commands without asking" off (`autoApprove`, always off in Lockdown), Hermes holds risky terminal commands
for approval. Its API server can't send that prompt anywhere itself, so it puts an `approval.request` event in the
streamed turn. `AgentLink` takes it out of the stream (it never reaches the activity feed) and hands it to
`Harness.commandApproval`, which asks the user: the Telegram bot in place for a bot conversation, otherwise a card in
the Telegram chat that asked, otherwise an alert on the Mac. The answer goes back to `POST /v1/runs/<run>/approval`
(`once`, `session`/`always` for Always Allow outside Lockdown, or `deny`). A card nobody answers denies the command,
and a conversation started by an incoming message or an evaluation chat is denied without asking. Tests:
`AgentApprovalTests`.

## Telegram actions

A call travels like this: Hermes calls `mcp__telegram__<action>`; `harness_mcp.py telegram` in the VM posts the
arguments to the proxy (`POST /harness/telegram/<action>`); `ToolRouter` applies Lockdown and the injection guard,
and `TelegramToolHandler` hands it to `ActionBroker`, which queues it; Telegram's long poll (`GET /v1/actions/next`) picks it up
with the current policy; `LocalAgentActionDispatcher` validates the arguments, enforces the policy (asking the user
when the rule is Ask) and runs it on the caller's account; Telegram posts `/v1/actions/result`, and the proxy returns
that as the tool result. The schema and the default rule come from `telegram-tools.json`, so the harness, the
dispatcher and Settings → Telegram always agree. Telegram reports the actions it really has
(`POST /v1/telegram-tools`); the broker refuses any other one with "this Telegram build doesn't offer it".

Actions are grouped by area, one file each in `Packages/LocalAgent/Sources/LocalAgent/Areas/` (accounts, bots,
gifts, live locations, the Mac's location, QR codes, storage and network usage, ...; `ls` the folder). An area file holds
everything for its actions: the environment protocol with "unsupported" defaults, the dispatcher cases that validate
arguments and ask for consent, and the Telegram implementation. Chats, messages and news use the core
`LocalAgentEnvironment` protocol in `LocalAgentActions.swift`, implemented in `TelegramAgentEnvironment.swift` (chats, folders, messages, search) and `LocalAgentEngineService.swift`; media,
links and moderation cases are in `LocalAgentEngineActions.swift`. `batch` stays in `LocalAgentActions.swift`. The shared value types (`LocalAgentChat`,
`LocalAgentMessage`, ...) live in `LocalAgentModels.swift`, and the argument readers every dispatcher case uses
(`chat`, `text`, `messageId`, `int`, `date`, `confirmIfNeeded`) in `LocalAgentActionDispatcher+Params.swift`.

To add an action to an existing area:

1. Describe it in `Packages/LocalAgent/Sources/LocalAgent/Resources/telegram-tools.json`: name, group, title,
   default rule, description and JSON-schema parameters. The harness and the Telegram settings UI both read it.
2. In the area file, add the method to the area's protocol and its default, a `case` in the area's `perform…`
   function, and the implementation in the `TelegramAgentEnvironment` extension.
3. Implement the method in a test fake and add a test. `Tests/LocalAgentTests/FakeEnvironment.swift` is the shared
   fake (chats "1" Mom, "-100" Work Team, "-200" Bank, "9" Saved); put the test for a new area in
   `LocalAgentAreaTests.swift`. `EngineEnvironment` in `LocalAgentEngineActionTests.swift` covers media and links.
4. `TelegramCatalogEntriesTests` fails if an action has no title, description, rule or known group, and
   `LocalAgentCatalogConsistencyTests` fails if a catalog action has no `perform…` handler registered.
   `scripts/telegram-coverage.py [file]` prints the actions as a table, to stdout or to a file outside the repository.

When an action needs app code that `LocalAgent` can't import (a UI package, `AccountContext`, a system permission),
add an optional closure to `LocalAgentHooks` in `LocalAgentActionService.swift`, call it from the
`TelegramAgentEnvironment` extension with `wait(... |> take(1), timeout:)`, and fill it in
`Telegram-Mac/packages-integration/hooks/LocalAgentHooksInstall.swift`. `macLocation` (Location Services) and
`qrCode` (Telegram's styled QR codes) are small examples. Return errors that tell the model what the user can do.

Every logged-in account has its own dispatcher. The harness tags each agent call with the chat that made it (`_account`,
resolved per tool by `BackgroundTasks.callerChat`), and `LocalAgentActionService` runs it on that chat's account even
when another account is open. Background accounts run everything except the on-screen actions in
`LocalAgentActionDispatcher.foregroundActions`; those fail with a hint to call `switch_account` first. Add a new action
there when it opens UI in the main window.

Messages to the agent are durable: `PendingRequests` (`pending-requests.json`) keeps each one until its answer is
delivered, and replays it when the agent comes back after a restart or a crash. An entry belongs to its turn while the
turn runs (`answering: true`); only a cut-off turn hands it to the replay with `release`, so anything new that triggers
a replay can't send a message twice. Replays back off between tries, and a message that can't be answered within 6
hours or 3 tries gets a note asking the user to send it again. State files load through `StateFile`,
which keeps an unreadable file aside instead of overwriting it; use it for any new state file.
State written on every message or tool step (the memory turn log, recall counters, task transcripts, memory
vectors) is saved at most once per 2 s burst and at quit (`flush()`), so a test that reloads right after such a
change calls `flush()` first; explicit changes (saving, editing, forgetting) still write at once. Anything that starts
a process on the Mac stops it at quit through `Harness.stopChildren`, and a wait on a child reads its stderr as it
comes rather than after it exits. `Harness.loadConfig()` and `Harness.plugins` reuse the decoded file until its inode, time
or size changes (`Harness.fileStamp`), so anything that writes them must replace the file atomically (`.atomic`), as
`HarnessConfig.save` and `PluginStore.save` do.

For a new area, copy an area file, add its protocol to `LocalAgentEnvironment`'s list in `LocalAgentActions.swift`
and its `perform…` function to the area list at the top of `performEngine`. Check it end to end with `scripts/live-eval.py`.
`scripts/telegram-smoke.py` runs every read-only action against the running app and prints only ok or the error; add a
new read-only action to its list. Never check writes against a real account, and never use the test fakes' chat ids
there: an id Telegram can't decode used to crash the app.

## Protocol

Every hop is HTTP/1.1 with JSON bodies, and only the proxy's model calls leave the Mac. Routes live in
`ClientServer.swift` and its `ClientServer+<Topic>.swift` files (the socket Telegram and the `dictator` tool use) and
`ProxyServer.swift` (vsock 8080, used by the VM); Telegram's side is `LocalAgentClient.swift`.

- **Who may call.** `agent.sock` has mode 0600. Telegram checks the server's signature
  (`LocalAgentClient.serverRequirement`) before it sends anything. `ClientPeer` checks every caller with
  `LOCAL_PEERTOKEN`: Telegram and Dictator get every route, the `dictator` tool (`org.telegram.agent-harness.setup`)
  only the setup routes in `ClientRoutePolicy.setupRoutes`, anyone else only `GET /v1/status`.
- **Status.** Telegram polls `GET /v1/status` every 2 s: phase, pairing, provider and model, plugins, plus
  `permissionsVersion` and `hooksVersion`, which tell it when to refetch `/v1/permissions` or `/v1/hooks`.
- **Chat.** `POST /v1/message {chat, text, audio?, stream?, title?}`. With `stream` the answer is NDJSON:
  `{"transcript"}` for voice, `{"delta"}` lines, then `{"reply"}` or `{"error"}`; errors found before the agent is
  asked come back as a plain JSON status. `/v1/cancel` stops the chat's turn, `/v1/reset` starts a new session, and
  `/v1/command` answers slash commands without the model (`{"handled": false}` sends the text as a message).
- **Actions.** `GET /v1/actions/next?wait=20&features=…` returns `204` when idle or `{id, action, params,
  permissions}`; Telegram answers with `POST /v1/actions/result {id, ok, result | error}`. When Telegram hasn't polled
  for 40 s an action fails at once with "not connected". Telegram enforces the policy; the VM can't reach it.
- **Pairing.** Connect sets `pairingRequested`, Telegram shows its sheet and sends `POST /v1/pair {accept}`. An accept
  without a request is refused, and the result is sealed with a Keychain key, so writing `"paired": true` into
  `config.json` pairs nothing.
- **Sealed settings.** Telegram and Mac rules, Lockdown, internet, auto-approval, the daily limit and whether a
  provider was set up are sealed in the Keychain (`Harness+StateSeal.swift`). A file edit that loosens one is ignored,
  kept aside and shown on Home; tightening is adopted. Environment overrides of folders and the Keychain work only in
  Debug builds.
- **Guest files.** At boot the VM fetches `GET /harness/files/<name>` (`GuestFiles.file(named:)`): `harness_mcp.py`,
  `SOUL.md` and the guides. None holds a secret; `harness_mcp.py` loads its tool lists from `GET /harness/tools/<service>`.

A new route goes into the matching `ClientServer+<Topic>.swift`, with its client call in `LocalAgentClient.swift` and
a test in `AgentBridgeTests` or `LocalAgentClientTests`. A route the setup tool may use also needs an entry in
`ClientRoutePolicy.setupRoutes` and a check in `SetupScopeTests`.

## Conversations, memory and compaction

The Telegram chat is the source of truth. Every message sends the visible history, and a fresh agent session (after a
restart, an update or a compaction) is seeded from it (`AgentLink.seed`). `/compact`, or about 80 messages, asks the
agent for a summary (`POST /v1/compact`). The summary is stored as a `summary` record and leads every later seed, and
sending is paused while it runs. Custom agents keep one memory shared by their chat and `ask_agent`.

Long-term memory about the user (`UserMemory`, `memory.json`) is shared by every chat, agent, task and automation.
The agent writes it with the `memory` tools, a daily review of recorded turns adds and corrects items, and new
sessions start with `card()`. The Memory page in the app and the chat tools edit the same store.

Deep memory (`DeepMemory.swift`) is the Hindsight plugin plus its Mac-side client. `HarnessPlugins.defaults` installs
it in the provisioning boot, next to Hermes, like the toolbox. `DeepMemory.sync` sends unsent turns, changed or forgotten facts and
`UsageLog` digests and remembers what it sent. A missing bank (404 on `stats`) resets that state, so everything is
sent again. `UserMemory.context(..., deep:)` runs the deep recall alongside the local one under one deadline, so a
slow VM never delays a reply. App usage comes from Telegram through `POST /v1/usage` (`LocalAgentUsageCollector`) and
is kept only while learning is on (`POST /v1/memory/settings`). Tests: `DeepMemoryTests`, `UsageLogTests`, with
`FakeHindsight`.

## Agent teams

Custom agents (`CustomAgents`) are named roles with their own Hermes session (`agent-<id>-<created>`). The chat a
user has with an agent is mapped back to its Telegram conversation (`CustomAgent.conversation`), so anything an agent
starts (a task, a file, a widget) is delivered to the right chat.

- `ask_agent` is a synchronous question. Loop guards are per chain, not global: each answering session carries the
  chain of agents above it (`TaskToolHandler.chains`), so an agent can't be asked twice in one chain and chains stop
  at `maximumAskDepth`. When the target is busy (its chat is running, or another chain is using it), the question
  runs in a side session (`<chatKey>-side`) and the answer is noted into its main session.
- `ask_agents` asks up to `maximumFanOut` agents in parallel.
- `delegate_to_agent` starts a background task in the agent's role (`BackgroundTasks.Delegation`). With `wake`, the
  result starts a turn in the caller's session (`wakeCaller`), and only that follow-up is posted; the raw report is
  posted only if the wake fails or stays silent. `unreported` keeps the report across restarts. Delegations have their
  own cap (`maxDelegations`) and depth limit (`maxDelegationDepth`).
- The caller is identified from the calling session, not from what the model says; `from` is only a fallback.
  The asked agent sees who asks (`Your fellow agent "X" asks you:`, `The user's main assistant asks you:`), never
  "the user". SOUL and `ASSISTANT.md` tell every agent that a teammate's request is a task within its role, so a
  harmless question isn't refused for not coming from the user directly, and that no agent can approve anything for
  the user.
- Provenance follows the chain. A question that starts in a hook or automation run (`AppHooks.capsWrites`) is marked
  "in an automatic run … which may pass on text written by someone other than the user", and so is every question
  asked further down that chain (`TaskToolHandler.automaticKeys`) and every job delegated from it
  (`BackgroundTasks.delegatedByAutomaticRun`). An agent asked that way answers but sends, changes, deletes, installs
  or reveals nothing because it asked. Conversations started by incoming messages (hooks, watches) can't ask or
  delegate at all (`InjectionGuard.othersAllowed`), and an asked agent inherits its asker's taint
  (`InjectionGuard.inherit`), so its tools are gated as the asker's are.

Live checks run against the real agent with `agent-harness eval --suite team`. Agents created from an evaluation
chat are scratch agents: kept in memory only, hidden from Telegram, mapped to the read-only evaluation chat, and the
only agents that can be delegated to from there.

## Missions

A mission (`Missions`, `missions.json`) is the record of a job that involves other people and waiting: the goal, the
user's rules and autonomy (`draft` or `send`), contacts with their status, offers and follow-up times, and a log. The
timer wakes the mission's session (`mission-<id>-<created>`, in the owning agent's role if any) when a follow-up or
the deadline is due, and posts the reply to the mission's chat unless it is `NO_REPLY`. Contacts stop being chased
after `maximumFollowUps`. The safety text returned by `mission_get` is the contract every turn follows: drafts are
reviewed by the user, and paying, booking, cancelling or accepting terms always needs the user. To support a new kind of
job, add it to `Missions.kinds` and give it a section in the `missions` skill; add statuses only when a playbook needs
them.

## Widgets

Message widgets are Loom documents in the sandboxed widget profile, in `Sources/LoomWidgetKit`: the `LoomWidget.verify`
gate, the examples in `Resources/Examples` and the guide `Resources/loom-widgets.md`, served as `~/.harness/WIDGETS.md`.
A widget calls back in two ways: `emit("ask", text)` posts the user's next message, and `emit("request", data)` runs
the widget's `~/widgets/<name>/handler` in the VM (`GuestWidgets`). Games and multi-file tools are `addon_new` bubble
projects sent with `send_widget(name: "assistant.<name>")`. `widget_docs` answers from `LoomWidget.docsIndex`, a
`LoomDocIndex` ranked like `loom docs search`, over the engine docs, the widget guide and the examples. A new example in
`Resources/Examples` is compiled and rendered in both themes by `LoomWidgetTests`. Add-ons and changes to Telegram's
own screens are in [docs/building-ui.md](docs/building-ui.md).

## The window is just a view

Every page of the app has a chat equivalent in `HarnessTools.swift`; `show_window { section }` brings a page forward.
When you add a page or a setting, add the tool too. A tool that loosens security, spends more or can't be undone
(internet on, a bigger disk, a higher daily limit) asks the user on the Mac through `approve`. Only provider keys,
secret values, pairing and the factory reset stay window-only.

## Setup for outside AI agents

`dictator` (Sources/DictatorTool, logic in Sources/DictatorSetup, no HarnessCore dependency) talks to the setup
routes in `ClientServer+Setup.swift`. A new setup step goes into `SetupSnapshot` (filled by `Harness.setupSnapshot`
and `HarnessController.fillSetup`) and `SetupReport.build`, with a test in `SetupReportTests`. A new setup action is a
`SetupAction` case, an entry in `ClientRoutePolicy.setupRoutes`, a handler installed with `setupRoutes.on`, a CLI
subcommand and an MCP tool. Never add a setup action that sends anything, acts in Telegram, approves pairing,
changes Lockdown or loosens a rule; `SetupScopeTests` lists routes that must stay refused.

## Localization

Dictator ships in English, Russian, Ukrainian, Spanish, Italian and Persian. User-facing text lives in
`Sources/AgentHarnessApp/Resources/<lang>.lproj` and `Sources/HarnessCore/Resources/<lang>.lproj`; lookups follow the
preferred app language and fall back to English. `Packages/LocalAgent` and `Packages/AgentAccessibility` run inside Telegram, so their text
is Telegram's: keys in Telegram's `Telegram-Mac/en.lproj/Localizable.strings`, accessors in `Strings+<Target>.swift`
written by Telegram's `python3 -B tools/l10n gen`, translations from Telegram's language packs. `CoreL10n.diagnostic` translates diagnostics where they are shown,
while `HarnessMessage.diagnostic` keeps English for the journal, the model and retry logic. CLI usage, debug routes,
tool payloads for the model and evaluation fixtures stay English and are never reused as UI labels.
`LocalizationTests` runs `Tests/LocalizationLint.py`, which finds hard-coded UI text, and checks every language has
every key.

- Concise, neutral UI language. Product names, commands, tool names and code stay as they are.
- Address the user politely in Russian and Ukrainian. Persian uses Persian punctuation and half-spaces.
- Keep the established terms:

| English | Русский | Українська | Español | Italiano | فارسی |
|---|---|---|---|---|---|
| agent | агент | агент | agente | agente | عامل |
| model | модель | модель | modelo | modello | مدل |
| dictation | диктовка | диктування | dictado | dettatura | گفتارنویسی |
| plugin | плагин | плагін | plugin | plugin | افزونه |
| pairing | сопряжение | сполучення | vinculación | abbinamento | جفت‌سازی |
| confirmation | подтверждение | підтвердження | confirmación | conferma | تأیید |
| Lockdown Mode | режим блокировки | режим блокування | modo de bloqueo | modalità di blocco | حالت قفل |
| Full Access | полный доступ | повний доступ | acceso completo | accesso completo | دسترسی کامل |
| Allow / Ask / Never | разрешить / спрашивать / никогда | дозволити / запитувати / ніколи | permitir / preguntar / nunca | consenti / chiedi / mai | اجازه دادن / پرسیدن / هرگز |
| virtual machine / VM | виртуальная машина / ВМ | віртуальна машина / ВМ | máquina virtual / MV | macchina virtuale / VM | ماشین مجازی |
| memory / deep memory | память / глубокая память | пам’ять / глибока пам’ять | memoria / memoria profunda | memoria / memoria profonda | حافظه / حافظهٔ عمیق |
| secret | секрет | секрет | secreto | segreto | دادهٔ محرمانه |
| background task | фоновая задача | фонове завдання | tarea en segundo plano | attività in background | کار پس‌زمینه |
| take over | взять управление | взяти керування | tomar el control | prendi il controllo | در دست گرفتن کنترل |
| settings | настройки | налаштування | ajustes | impostazioni | تنظیمات |
| sign in / disconnect | войти / отключить | увійти / від’єднати | iniciar sesión / desconectar | accedi / disconnetti | ورود / قطع اتصال |
| permission | разрешение | дозвіл | permiso | permesso | مجوز |

## Tests

```
cd tools/agent-harness && swift test
cd Packages/LocalAgent && swift test
```

Every plugin file is parsed and its setup is checked with `bash -n`. Every tool service must have instructions and
unique tool names. Add a test with every change, especially when you refactor.
