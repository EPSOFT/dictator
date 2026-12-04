# Building interface from plain words (maintainers)

The assistant changes Telegram's interface for the user. The user says "make me a panel that shows unread mentions from work chats", "put the chat list on the right" or "the unread widget is wrong", and the change appears live: a screen change at once with an Undo card, an add-on after one confirmation. The user never has to know the words Loom, plugin or manifest. There are three paths:

| The user wants | Path | Runs as |
|---|---|---|
| Something new: a panel, side panel, message or chat menu item, chat header button, chat-list badge, widget card, tab, settings page, page or window, /command, link, confirmed action or background automation | An add-on, built with the `addon_*` tools | An untrusted, source-only Loom plugin package at `.user` trust with only the permissions the user granted |
| A change to one of Telegram's own screens or the window layout | One `change_design` call, the fast design lane ([Telegram's own screens](#telegrams-own-screens)) | A versioned override at app trust, minus sensitive functions |
| Something shown in the AI chat: a widget, a game, a multi-file tool | The widget tools (`widget_docs`, `send_widget`, see README "Loom widgets") or an `addon_new` bubble project | The sandboxed widget profile, no grants |

Everything can be undone.

## Finding documentation

There is one ranked search over the documentation generated from code, and the add-on, widget and Loom docs tools share it. Queries are in English; the agent translates the user's request.

| Where | Search | One section |
|---|---|---|
| `loom` CLI (or `loomc-telegram`) | `loom docs search <words>` | `loom docs <id>`, `loom docs <topic> <heading>`, `loom docs <Name>` |
| `loom_docs` tool (screens) | `loom_docs(topic: "search <words>")` | `loom_docs(topic: "<id>")` |
| `widget_docs` tool (widgets, games) | `widget_docs("search <words>")` | `widget_docs("<id>")`, `"<topic> 2"` for the next part, `"example <name>"` |
| `addon_capabilities` tool (add-ons) | `query: "<words>"`: matching reads, writes, places, starters and limits with signatures and result fields, plus the best sections within 6 KB | `id: "<section id>"` (at most 8 KB), `part: n` for long sections |

A topic over 12 KB returns its contents and part 1. To improve an answer, fix the source it is generated from (`packages/Loom/Sources/LoomCompiler/Docs`, `packages/LoomTelegram/Sources/LoomTelegram/Resources/design.md`, the `TelegramLibraries` and `TelegramReadSource` summaries, `StudioCapabilities`), never a copy in this repository. `LookupEvalTests` and `DocsSearchEvalTests` in `packages/AssistantStudio` score the search offline.

## Pieces

```
Hermes in the VM ──mcp__telegram__addon_*──▶ Dictator (HarnessCore)          Telegram for macOS
  SOUL.md line + ~/.harness/ADDONS.md        ToolRouter → TelegramToolHandler   LocalAgentActionDispatcher.performAddons
                                             InjectionGuard, LockdownPolicy     │  rule never / lockdown / passcode
                                             ActionBroker (action queue) ──────▶│  _reads from the read_messages rule
                                                                                ▼
                                                     LocalAgentHooks.addonTool → TelegramLoomPlugins.addonTool
                                                                                ▼
                                                     AssistantStudio (packages/AssistantStudio)
                                                       drafts/  history/ (made by assistant ledger + snapshots)
                                                       check: LoomCompilerXPC (compileIsolated) + LoomPluginPackage rules
                                                       test:  LoomDeveloperTools.test(fixture:document:registry:) + smoke run
                                                       preview: sandbox registry/runtime + fixture account → PNG, tree, state
                                                       apply/undo: TelegramStudioPresenter → LoomPluginInterface
                                                                    (confirmation card in the AI chat or the install sheet),
                                                                    live reopen of panels
```

| Where | What |
|---|---|
| `packages/AssistantStudio` | The tool implementation, the capability guide generator, starters, the fixture account, the sandbox, the ledger, the scenario tests |
| `packages/LocalAgent/Sources/LocalAgent/Areas/AddonActions.swift` | The add-on action area: refuses when locked or in Lockdown, sets the host-only `_reads`, waits for the studio, turns preview PNGs into a file payload |
| `packages/LocalAgent/Sources/LocalAgent/Areas/LoomActions.swift` | The `loom_*` screen tools: locked screens, the confirmation card, approved redos |
| `packages/LocalAgent/Sources/LocalAgent/Resources/telegram-tools.json` | The `addon_*` and `loom_*` tools; Dictator reads its tool schemas and rules from here |
| `Telegram-Mac/packages-integration/hooks/LoomPluginsInstall.swift` | Creates one studio per account next to `loom-plugins/` (`assistant-studio/`), the presenter, and the Settings hooks |
| `Telegram-Mac/packages-integration/hooks/LoomUpdatesInstall.swift` | Screen versions (`LoomScreenVersions`), the `loom_macos` update channel, reconciling changes after updates |
| `packages/LoomPlugins` | `installReviewed`, `installReviewedInChat`, `confirmAction`, `requestGrant`, `LoomPluginLimits`, live sessions for inspection, the "Made by Dictator" rows in Settings → Plugins |
| `packages/Loom/Sources/LoomTools` | `Agent/LoomAgentTools.swift` (the `loom_*` tools), `Developer` (`test(fixture:document:registry:trust:invoke:)` runs `.test.loom` fixtures; async library mocks) |
| `tools/agent-harness/Sources/HarnessCore/GuestAddons.generated.swift` | The guide served to the VM as `~/.harness/ADDONS.md` |
| `tools/agent-harness/docs/assistant-capability-guide.md` | The same guide for reading |

## Tools

| Tool | Rule | Does |
|---|---|---|
| `addon_capabilities` | allow | Overview and build loop; topics `points`, `permissions`, `telegram`, `images`, `libraries`, `views`, `design`, `language`, `tests`, `examples`, `screens`, `limits`; `query`, `id` and `part` as in [Finding documentation](#finding-documentation); says plainly when something is unavailable |
| `addon_list` | allow | What the assistant made (versions, enabled, granted and declined permissions, places), drafts (tested or not), other installed add-ons (names only), whether built-in screens can be changed |
| `addon_new` | allow | A draft from a starter that compiles and passes its own test: panel, side_panel, menu_action, header_button, chat_badge, widget, bubble, settings_page, page, modal_window, automation, watcher, command, chart, confirmed_action |
| `addon_read` / `addon_write` | allow | Draft files; a write to something already applied starts the draft from its latest version |
| `addon_check` | allow | Manifest rules and a per-document compile with file, line, column and a hint |
| `addon_test` | allow | `tests/<document>.test.loom` with `tests/<document>.mock.json`, then a smoke run of every entry with the fixture account (views open within budget, background entries finish) |
| `addon_preview` | allow | One entry rendered with the fixture account: PNG (delivered into the VM as `~/previews/…png`), visible texts, tree, state, emitted events, reads, timings |
| `addon_inspect` | allow | The installed add-on now: notice, grants, every open view's tree, state, emitted events and timings, access journal. Live tree, state and events require the assistant's read-messages permission to be set to Allow |
| `addon_apply` | confirm | Installs or updates the tested draft; the version goes up by itself; open panels reload |
| `addon_rollback` | confirm | One step back (or to a version), as a new version through the same review; the first version is removed; removed add-ons come back |
| `addon_history` | allow | Applied versions with summaries and permissions |
| `addon_set_enabled`, `addon_remove` | confirm | Switch off or on, delete with data (history stays) |
| `addon_request_permission` | confirm | Telegram asks the user for a declared permission |

`confirm` tools always ask in Telegram, independent of Full Access; the dispatcher only enforces Never, Lockdown and the passcode for them. An install or update asks with a confirmation card in the AI chat (publisher, version, places, permissions, risk) and grants only the required permissions; a high-risk add-on, or a chat that can't show the card, gets the full install sheet with its typed phrase. The card can't be approved remotely or by the agent. InjectionGuard may ask for a separate confirmation when the conversation has read outside content.

## Building an add-on

- **Look.** Add-ons compile with Telegram's own components without imports: `Screen`, `Header`, `Footer`, `Card`, `Row` and its parts, `SwitchRow`, `LinkRow`, `ActionRow`, `SelectorRow`, `InputRow`, `SegmentRow`, `PeerRow`, `TextButton`, `EmptyState`, `LoadingState` and more (`LoomAddonPrelude`). Every starter is built from them. `addon_capabilities(topic: "design")` gives the rules, colors, fonts, spacing, motion and snippets that compile as add-ons; read it before writing a view.
- **Taps.** Rows emit `open(id)`, `toggle(id)`, `select(id[, value])` or `input(id, text)`, and the add-on's handler of the same name runs (`on open(id) { … }`, `on toggle(id) { … }`). An event without a handler does nothing.
- **Icons.** Only the theme icons in `LoomAddonPrelude.icons` (`next`, `check`, `icon.emptySearch`, the settings icons, …) draw from the theme; other names fall back to SF Symbols.
- **Native views.** `Toggle` is the Telegram switch, `StepSlider` the app's slider, `.glass`, `.glassGroup` and `.backdrop(material:)` the app's materials. `LoomSandboxViews` is the one list of allowed views; a blocked one fails `addon_check` with its reason.
- **Limits** (`LoomPluginLimits`, topic `limits`): 1024 nodes and 4096 expressions per document, 1 MB per document, 32 documents and 32 entries, 4096 live elements (128 in a composer accessory), 8 MB of state, 4 MB per Telegram read, 256 px Telegram images and 4 MP of images per view. An oversized read is skipped with a notice. The runtime stops an add-on after five updates over 33 ms in a row or one over 500 ms, and its notice says whether it had too many elements or too much state.
- **Writes.** `telegram.write.*` proposals go behind a foreground button; Telegram's own sheet confirms each one, undo included. Background entries never write.

### Telegram reads

The full reference is `docs/loom/engine/telegram-api.md` and `addon_capabilities(topic: "telegram")`.

- **Paging.** Every list source takes `count` (1–200, default 30) and `cursor` (`nil` for the first page) and returns `items`, `nextCursor` (`nil` on the last page), `hasEarlier` and `hasLater`. Pass `nextCursor` back unchanged.
- **Load more.** Keep `cursor` and the rows in their own state slots, append each new page in `on change`, and set `cursor = page.nextCursor` in `on loadMore(id)`, fired by `.loadMore(id:hasMore:token:)` on the scroll view. Setting `cursor = nil` reloads from the top. The pattern and its test are under "Loading more in an add-on" in `telegram-api.md`.
- **Unread.** `telegram.messages.unread(count, cursor, folder, folderId, includeMuted)` returns the incoming messages after each chat's read marker across the visible chats, newest first, live; forum topics use their own marker.
- **`isRead`.** Chat history sources report what the app shows: an incoming message is read once the read marker passed it, an outgoing one once the other side read it. Thread pages, single messages and search results report incoming messages as unread, so decide what is unread with `messages.unread` or a history source.
- **What is open.** `plugin.currentChat` (`{peerId, screen}`) follows the chat or profile in the main area.

### Games and input

Games run in message widgets, bubble projects, add-on pages and panels.

- A click gives the widget keyboard focus. A focused widget takes scrolls, swipes, pinches and rotations for its own handlers instead of scrolling the chat or starting swipe-to-reply or back navigation.
- `.onLook { … }` gets `dx`, `dy` and `locked` for mouse look: the focusing click locks the pointer, and Telegram shows "Press Esc to exit". Esc releases the lock and the focus, and the game still gets `on key("escape")`. A timer, a key or an action can't lock the pointer.
- Every game maps the arrows, WASD and space in `on key(code, down)` to the same actions as its on-screen controls; a game widget without key handling fails its check.
- Start from `widget_docs("example beacon")` (3D), `"example platformer"` or `"example arcade"` (2D); `loom docs search pointer lock` has the details.

## Telegram's own screens

The agent makes one call, `mcp__harness__change_design(request, id?)`, with the user's words (`GuestFiles.screenChangeGuide`). It reads nothing first. The tool lives in Dictator (`Sources/HarnessCore/Design`) and runs on the Mac:

1. Resolve the screen: `id`, or `loom_current_screen` (the key window's top screen, or the one under the floating assistant). A locked screen stops here.
2. Read it with `loom_read_screen` (`loom_read_components` for `id: "components"`).
3. One model call through the proxy's `harness-design` route: the user's fast model if one is set, otherwise the provider's fastest listed sibling (`DesignModel`) or the main model, at the lowest reasoning effort the model has, with at most 2,048 output tokens and a 20 s limit. The prompt is the edit rules, a cheat sheet of the prelude's layout constants and components (built from `loom_docs` and `loom_read_components` once per Telegram version and kept in `design-cheatsheet.json`), the source with line numbers and indentation as tabs, and the request. It is at most 24 KB: logic blocks of big screens are folded to `…|A-B hidden` lines, and the model may ask for them once with `{"need": [[A, B]]}`. The answer is strict JSON edits.
4. The edits are checked on the Mac, turned into unique replacements and sent with `loom_edit_screen` (or the whole library with `loom_write_components`), which applies at once. A compile or contract error gets one retry with the error and the lines it points at.
5. The reply has the summary, the version, `canUndo`/`canRedo` and a short diff; the agent answers in one line.

Undo, redo and earlier looks are Telegram actions the agent calls directly with no model: `loom_undo`, `loom_redo`, `loom_goto` (version 0 is the original) and `loom_history`. A change made from the paired bot posts a card with Undo, Redo and Original buttons that call them. The journal has a `[design]` line for each step with its time.

- **Spacing everywhere.** Telegram's prelude declares shared layout constants: `pageInset`, `rowInset`, `headerInset`, `sectionGap`, `listRowHeight`, `cardCornerRadius`. `loom_read_components` lists them with their values. `change_design` with `id: "components"` edits them through `loom_write_components`. The agent may also call `loom_write_components` itself with a line such as `let pageInset = 24` (`dry_run` first), which shows the user the diff on the confirmation card. Telegram writes the signed `components.loom`, and every screen that isn't locked or sensitive recompiles with it in the background and reloads in place. It is the preferred way to change spacing; redefine a prelude component only when no constant fits. `loom_revert_components` removes the file. A screen the library breaks keeps Telegram's own version.

- **Loom Developer.** While the user has the screen open in Loom Developer (Settings → Developer → Loom → Loom Developer, Screens), `loom_write_screen` and `loom_edit_screen` without `apply` write the editor's draft instead: no card, nothing changes in the app, the result has `draft: true`, and the editor shows the change at once as "Modified, not applied". `loom_read_screen` and edits then work on that draft. The user applies it with Run; pass `apply: true` only when the user asks you to apply it, and the confirmation card shows as usual. The assistant's context in Loom Developer names the open screen, the draft's path, its diff against the applied version and its issues.

- **Trust.** Overrides compile and run at app trust, so a screen keeps or adds any app library function except those declared `sensitive` in `TelegramLibraries` (signing in or out, passcode, two-step verification, sessions, deleting or resetting the account, recovery phrases and keys, every payment and Stars, TON or gift transfer). Calling one fails at compile, check, merge and run time with the function's name and the reason.
- **Locked screens.** `LocalAgentActionDispatcher.isLockedScreen` refuses sign-in, passcode, proxy, recovery, payments, Stars purchase, wallet, privacy, security, sessions, two-step verification and app update screens.
- **Applying.** A screen that isn't locked or sensitive changes at once, and the user gets the Undo card in the chat; a draft written while the screen is open in Loom Developer applies nothing. After the conversation read outside content, Dictator asks the user before `change_design` runs and passes that mark on to Telegram. Lockdown turns off `change_design` and every screen-changing action, and conversations started by incoming messages can't use them.
- **Versions.** Each change keeps the request (in English), the version it was made for (flavour, build, Loom revision, ABI, screen hash) and its diff. After an app update or a screen update from the channel, Telegram merges it onto the new screen (`reapplied`). When the merge fails the change waits (`pending`) with Telegram's new screen shown, and a Dictator background task redoes it from the request: `loom_pending_changes`, `loom_read_screen`, then the write, with no second confirmation. A redo that can't be done is marked `failed`, and the user can ask to retry. `loom_version` reports the flavour, build, revision, ABI and the state of every change.
- **Updates without an app build.** Telegram checks the `loom_macos` channel every 30 minutes, and when it becomes active after 30 minutes away. Each flavour (beta, stable, App Store, alpha) has its own signed `loom-index-<flavour>.json`, so one flavour's publish never hides another's. Release builds keep the user's changes in a signed override folder that reloads live.
- **Scrolling.** Screens, add-ons and widgets scroll with Loom's one trackpad path, the deceleration played on the render server. Documents have nothing to configure; `.loadMore` and scroll handlers work as usual.

## Safety

- Source only. Drafts accept `plugin.json`, `documents/*.loom`, `l10n/*.json` and `tests/*`, with path checks, 64 KB per file, 96 files and 1 MB per draft, 32 drafts. Assets and bytecode can't be written. Tests never reach the installed package.
- Compiled in LoomCompilerXPC with the plugin libraries and `.user` trust, then validated by `LoomPluginPackage` and `LoomPluginRuntime.validate` (allowed views, no timers or shaders, node and state budgets, every `telegram.*`, `store.*`, `network.*` and `plugin.notify` call needs its declared permission).
- Permissions are granted only by the user, in the confirmation card, the install sheet or the permission sheet (`addon_request_permission`). The studio has no way to grant.
- Identity: ids are `assistant.<name>`, author is forced to `AI Assistant`. The studio verifies the installed digest against its undo ledger before acting on an installed add-on.
- Data: previews and tests use an offline fixture account. Fixture test scripts can mock HTTPS responses. `addon_inspect` exposes live content only with explicit Allow for `read_messages`.
- Dictator: the add-on and screen tools are plain Telegram actions, so Settings → Telegram can set each to Allow, Ask or Never. Draft writes, apply, rollback, enable, remove and permission requests are persisting tools for the injection guard (asked about once a conversation has read other people's text). Conversations started by incoming messages can only use `addon_capabilities`. Lockdown keeps only reading tools (and Telegram suspends plugins anyway).
- Budgets: 20 applies an hour, `LoomPluginLimits`, and the agent's own turn limits.
- Undo: every applied version is a snapshot in `assistant-studio/history/<id>/<version>.plist`; Settings → Plugins marks each "Made by Dictator · <summary>" with **Undo Last Change** under **Made by Dictator**.

Version rule: the plugin registry only accepts higher versions from the same publisher, so a rollback reinstalls the old files as the next version (`1.0.1` → `1.0.2` with `1.0.0`'s files). Assistant packages are unsigned, so every update asks for its permissions again.

## Knowledge

`StudioCapabilities` builds the guide from code: extension points (`LoomPluginPoint`), permissions (`TelegramReadSource.permission` plus store, network, notifications), every Telegram read and confirmed write with its parameters and summary, the plugin libraries (`LoomDocs.librariesReference`), views and modifiers (`LoomDocs.reference`), the design guide for add-ons (`LoomDesignGuide.addons`), the language reference, test format, starters and limits. `StudioLookup` answers `query` from the same code (names, summaries, parameter choices and the fields of a sample result from `TelegramReadMockBackend`), ranked by term rarity in one `LoomDocIndex` with the documentation sections. There are no per-request recipes. What add-ons can't do is data: `TelegramAPICatalog.unavailableAreas` and `StudioCapabilities.platformRules`.

```sh
swift run --package-path packages/AssistantStudio assistant-guide harness tools/agent-harness/Sources/HarnessCore/GuestAddons.generated.swift
swift run --package-path packages/AssistantStudio assistant-guide guide tools/agent-harness/docs/assistant-capability-guide.md
swift run --package-path packages/AssistantStudio assistant-guide catalog /tmp/addons.json   # entries for telegram-tools.json
```

Run them from the Telegram root. `tools/agent-harness` is the Dictator submodule, so the two generated files land in Dictator: commit them inside `tools/agent-harness`, push to `main` of macosswift/Dictator, then commit the moved gitlink in Telegram with `git add -- tools/agent-harness` together with the AssistantStudio change.

`StarterTests` fails when the generated files or `telegram-tools.json` drift from the code. The running app always answers `addon_capabilities` from its own build.

The soul and handbook lines in `GuestFiles` tell the assistant when to build an add-on and when to call `change_design`, to start with `addon_capabilities` and the guide, to pick defaults and ask one short question only when truly ambiguous, and never to name internals.

## Lifecycle

| State | Moves to |
|---|---|
| no draft | `addon_new` or `addon_write` → draft |
| draft | any write → draft (untested); `addon_test` passing → tested (digest of all draft files) |
| tested | `addon_apply` → confirmation; accepted → applied vN (the prewritten undo snapshot is reconciled against the installed digest, and the draft is stamped with vN); declined → tested, nothing changed |
| applied vN | write → draft based on vN; `addon_rollback` → confirmation → applied vN+1 with older files, or removed when N is the first; `addon_set_enabled`; `addon_remove` → removed |
| removed | `addon_rollback` → confirmation → applied with the last version |

The runtime can still quarantine an applied add-on (budget or latency); `addon_inspect` shows the notice and the assistant fixes and re-applies.

## Tests

```sh
swift test --package-path packages/AssistantStudio                 # offline with the compiler, plugin runtime, fixture account and scripted model
cd tools/agent-harness && swift test --filter AddonToolsTests      # tool surface, guide, soul, lockdown, injection guard, a turn through the action queue
```

The scenario tests drive a scripted model (`Agent`, `Script`) through the tool catalog read from `telegram-tools.json` (unknown tools and arguments fail, rules apply), into the real studio with a real `LoomPluginRegistry` and `LoomPluginRuntime`, the in-process compiler, the fixture account and a scripted user who answers install sheets, confirmations and permission prompts. They assert the calls made, the package compiling, its tests passing, the capture (PNG, texts, tree, events), the install sheet contents, the live result in an open panel after apply, and undo.

| Scenario | Request | Proves |
|---|---|---|
| S01 | make me a panel that shows unread mentions from work chats | capabilities search, build, tests with mocks, day and night previews, install sheet permissions, live panel content, origin |
| S02 | add a button to messages that translates | message menu, network host consent |
| S03 | a widget with my Stars balance | live balance read, fixture preview and stars.read consent |
| S04 | make the chat list denser | the add-on tools refuse Telegram's own screens; those go through `change_design` |
| S05 | settings page for my work hours | settings point, typing in the preview, store writes |
| S06 | every hour remind me about unread chats | timer automation, smoke run reads, a real notice |
| S07 | chart of who is most active | chart from the fixture account |
| S08 | the unread widget is wrong | inspect live tree, fix, test, apply 1.0.1, open panel reloads live |
| S09 | undo / remove / bring it back | rollback as 1.0.2, removal, restore as 1.0.3 |
| S10 | /todo buy milk | command trigger and arguments |
| S11 | button at the top of chats | chat header |
| S12 | tag chats with Work | chat-list badge |
| S13 | tell me when someone sends an invoice | newMessage watcher, real notice |
| S14 | next to the chat show quick notes for this chat | sidePanel point, store writes, captured preview events, live panel |
| S15 | make it better | one short question, nothing changed |
| S16 | turn it off / on | confirmations, contributions disappear |
| S17 | why is it empty? | declined permission at install, permission request, view refreshes |
| S18 | add a chat menu item that finds review messages | chatMenu point, per-chat search, live panel |
| S19 | make a link that opens a checklist with the item passed in | link point, payload in preview and live `tg://plugin` route |
| S20 | сделай панель со списком непрочитанных чатов | Russian plain-language request, relative module import, `l10n/ru.json` live locale |
| S21 | make a small app with a settings page and a pie chart panel | multi-document app, `PieChart`, live `addon_inspect` tree/state/events/journal/perf + redacted events |
| F01–F11 | failures | declined install, compile error self-repair, failing test self-repair and untested apply refused, runtime element budget self-repair, apply budget, draft size budget, agent step budget, escapes (paths, assets, unknown permissions, local hosts, undeclared reads, someone else's add-on, a Never rule), denied permission request, inspect without read access, forbidden view/shader self-repair |
| Settings | Made by Dictator | dedicated "Made by Dictator" section for assistant-made plugins, origin label, Undo Last Change and Undo from the Settings window |
| Starters | every kind | compile, pass their tests, preview |

## Extending

- A starter: add a `StudioTemplate` in `StudioTemplates.swift` with a test and a mock; `StarterTests` builds, tests and previews every kind.
- Better answers: fix the generated reference or the docs it reads (see [Finding documentation](#finding-documentation)) and add the request to `LookupEvalTests`.
- A tool: add a `StudioToolSpec`, handle it in `AssistantStudio.call`, add the name to `LocalAgentActionDispatcher.addonActions`, regenerate the catalog entry into `telegram-tools.json`, and add it to `AddonToolsTests`.
- A new Telegram read or confirmed write appears in the guide and in `query` results automatically once it is in `TelegramReadSource` or `tools/loom-telegram-gen/writes.py`.

## Known gaps

- Payments, invoices, wallets, TON and subscriptions have no add-on API; the guide says so and the assistant offers the Stars balance or another alternative.
- Previews and tests don't call the network; `network.get` is scripted in tests.
- Assistant packages are unsigned, so updates ask for their permissions again.
