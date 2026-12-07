# Using Dictator

Chat commands, the command line, agents working together, and Loom widgets.

## Connect Calendar

Choose **Plugins → Calendar → Connect → Allow** to give Dictator full calendar access. You can connect before starting the VM. The Calendar row shows the number of visible calendars and their accounts, including iCloud, Exchange, CalDAV and Google accounts that sync with Calendar on this Mac.

To see Google calendars here, add your Google account in **System Settings → Internet Accounts** and enable Calendars for that account. If Dictator shows denied, restricted or write-only access, choose **Open Privacy Settings** and check **Privacy & Security → Calendars → Dictator**. A managed Mac may require an administrator to change this setting.

Ask “Which calendars can you see?”, “What’s on my work calendar today?” or “When am I free across Work and Home tomorrow?” Dictator asks before it creates, changes or deletes an event. For a repeating event it changes just the selected occurrence unless you ask for this and future events. **Disconnect** in the Calendar row stops the agent from using this connection.

Existing automations that call `today_events` use the Mac Calendar connection and keep their Mac script approval rule.

Builds with a configured Google OAuth client also show **Google Calendar**. Choose **Connect** there to sign in directly with Google. When both connections are active, the agent uses the Mac calendars by default. Choose **Use Google Calendar** in the Google Calendar row to switch.

## Chat commands

Everything the Agent Harness window does can also be done from the assistant chat in Telegram, without the AI model.
Telegram sends messages starting with `/` to `POST /v1/command`, and `/commands` lists them. The commands cover:
- status, the model, the VM and `/restart`;
- plugins and `.md` plugin files;
- MCP servers on the Mac;
- tasks, automations and custom agents (`/ask`);
- memory (`/memory`, `/remember`, `/recall`, `/forget`, `/memory review`, `/memory clear confirm`);
- Telegram permissions, Full Access (`/permissions full on|off`) and blocked chats;
- approvals for the agent's commands in its VM (`/approvals ask|auto`);
- Mac scripts, secrets (`/secrets add NAME` asks for the value on the Mac), the daily limit and the journal;
- any harness tool, through `/tool <service>/<tool> {json}`.

A change that loosens security (a looser rule, Full Access, auto-approval,
unblocking a chat, a higher limit, a new MCP server, turning internet on) still has to be approved on the Mac. Secret values are typed on the Mac, never in chat.

Local memory search and deduplication normalize ASCII text directly. Text with non-ASCII characters uses Unicode
letter and number matching.

Resetting an assistant conversation clears both its current goal and its last finished goal from the local goal store.

After a break, recurring automations run once and resume on their original schedule. Whole-day intervals follow the local calendar.

An automation that is waiting to start uses its current settings. Pausing, removing, or moving it to a later time takes effect before the next run starts. A run that has already started can still finish.

## Command line

`dictator` (above) is the setup tool for end users and their AI agents. `agent-harness` is the developer tool;
it isn't shipped in the app.

| Command | Effect |
|---|---|
| `agent-harness run [--fresh]` | run without the app (Ctrl-C stops). Mac scripts that ask are declined, since there's no UI |
| `agent-harness status` | provisioning, key, config, socket path |
| `agent-harness ask <chat> <text>` | talk to the agent through the same socket the client uses |
| `agent-harness reset` | wipe the agent disk and chat sessions |
| `agent-harness memory list` / `memory forget <id>` | the shared memory about the user, as on the Memory page |
| `agent-harness provision [--force]` | build or rebuild the image; the old snapshot is kept until the new one succeeds |
| `agent-harness secret set llm` | read the model key from stdin into the Keychain |
| `agent-harness config show` / `config set <key> <value>` | settings |
| `agent-harness permissions` | Telegram policy: `full-access on\|off`, `set <action> allow\|confirm\|deny`, `block @chat`, `disable` |
| `agent-harness secret env` | Secrets for the agent: `list`, `set NAME` (value from stdin), `remove NAME` |
| `agent-harness mac` | Mac scripts: `set <script> allow\|confirm\|deny`, `disable` |
| `agent-harness eval [--suite default\|quick\|team\|work\|cases] [--case id] [--json]` | live checks against the running agent in throwaway evaluation chats (read-only Telegram, temporary agents); `cases` replays everyday jobs and honesty checks from `EvalSuites` in `Evals.swift` |

Settings: `model` (default `anthropic/claude-sonnet-5.5`), `allowedModels`, `dailyRequestLimit` (default 0, no limit), `maxTokens`,
`toolsets` (Hermes tools for the API server; default `terminal, file, skills, todo, cronjob`, which run inside
the VM; Hermes' own `memory` is always left out because the shared memory service replaces it), `llmBaseURL` (any OpenAI-compatible endpoint), `cpus`, `memoryMB`, `diskGB`, `hermesChannel`, `embeddingModel`,
`autoSpeed` and `fastModel` (quick messages and agents set to fast), `effort`, and for the ChatGPT plan
`serviceTier priority` (faster steps that use the plan's limits faster; it turns itself off if the plan refuses it)
and `verbosity`.

While the agent is running, Settings and status show today's request count from the running limit counter.
When the agent is stopped, they read the last saved count.

## Agents working together

Custom agents are named specialists with their own memory. Any agent can ask another (`ask_agent`), ask several in
parallel (`ask_agents`), or hand one a whole job in the background (`delegate_to_agent`); the delegating agent gets a
turn with the result. An asked agent treats a teammate's request as work within its role, so a "director" agent can
split a request you gave it between specialists. A teammate is never you, though: no agent can approve a send, a
payment, a booking or a risky command on your behalf, those still ask you. Questions that start in a hook or an
automation are marked as such all the way down the chain, and agents asked that way only answer and research.
Missions keep long jobs with other people (hotel quotes, bookings, staff tasks) on record with
contacts, offers and follow-ups that wake the agent, and every message to a contact waits for the user's approval
unless they allow otherwise. Once a mission reaches 40 contacts, existing contacts can still be updated. An
addition rejected at the limit leaves the saved mission and its update time alone. See CONTRIBUTING.md for
how these features fit together and how to extend them.

The shared memory is searched by meaning as well as words. Saved facts and past conversations from every chat are
embedded with the provider's embeddings endpoint and kept on the Mac in `memory-vectors.json`. `embeddingModel`
picks the model: the default is `nvidia/nemotron-3.5-embed-8b:free` on OpenRouter (it works without credits),
`text-embedding-3-small` on OpenAI and `nomic-embed-text` on Ollama, and `off` turns it off. Each message gets the
facts and the conversations from other chats that closely match it. Recall falls back to words when the endpoint
fails or is slow. `/recall <question>` searches from chat.
Clearing shared memory also discards pending and already cached recall context on the Mac.
When the embedding model changes, results that started under the previous model are discarded from the local search index.

Deep Memory is a default plugin that runs [Hindsight](https://github.com/vectorize-io/hindsight) (MIT), an
open-source agent memory engine, inside the VM: PostgreSQL with pgvector, multilingual ONNX embeddings
(`multilingual-e5-small`) and a FlashRank reranker, all local. The VM never downloads the models itself: Dictator takes
the pinned files (`MemoryModels`, checked against their built-in SHA-256) from the folder Telegram fills from the
updates channel (`<Telegram group container>/AgentHarness/assets/memory-models/<fingerprint>/`, holding
`dictator-memory-models-<fingerprint>.tar` and its signed `.json`; the fingerprint is the first 16 hex digits of the
SHA-256 of the sorted `path<TAB>bytes<TAB>sha256` lines joined by line feeds). When the archive isn't there and
Telegram is connected, Dictator sends it `assets.fetch` with the name, fingerprint and build; Telegram joins its own
download if one is running, otherwise finds `dictator-memory-models-<fingerprint>.json` in the updates channel, checks
its Ed25519 signature (Telegram's update key) before reading it, downloads the `.tar`, checks its size and SHA-256 and
stores the pair, unopened, in that folder, reporting `POST /v1/assets/progress`, which the Deep Memory row shows.
Dictator unpacks only the listed members into its own cache and checks every file against the SHA-256 built into it.
If Telegram is away, fails or makes no progress for a minute, Dictator downloads the files from huggingface.co with
resume and a 30-second stall limit, and the install copies
them in through the proxy (`/harness/models/`) and runs Hindsight with `HF_HUB_OFFLINE=1`. If neither source works,
the install stops at once with the reason, Home offers Try Again, and the next start tries again.
`scripts/pack-memory-models.py --build <n> --out <folder>` packs the same files and a manifest for the channel;
Telegram's `buildbox/dictator-assets-publish.py` signs the manifest and posts both before the appcast, which must stay
the newest post because released Telegram builds without the asset fetcher read only the newest post.
The packages install with uv (`UV_HTTP_TIMEOUT=30`, three tries, a retry after 90 seconds without progress) and report
their size as they arrive. Extraction calls go through the proxy on the fast lane
(`harness-fast`). Conversations are sent in batches (4 turns, or after 10 minutes), saved facts mirror one document
each, and with "Learn from how I use Telegram" on, a daily digest of which chats and features were opened (names and
times, never message text) is added too. Hindsight turns them into dated facts, entities and observations. Every
message gets up to 6 matching ones within 1.5 seconds, `recall` returns them as `learned`, and `reflect_memory`
reasons across all of them. The Mac stays the source of truth (`deep-memory.json` tracks what was sent): if the VM disk
is reset, the bank is rebuilt from `memory.json`. The Memory page turns it off and on, shows what it learned and
answers questions about it.
Forget Everything clears the displayed facts and answers immediately. The page waits for Deep Memory to finish
clearing before fetching facts or answering another question.

The local app-usage log keeps 30 days of chat and feature openings. Reopening the log, reading its count or building
a digest also removes expired openings, even when Telegram has sent no new activity.

Files live in `~/Library/Application Support/AgentHarness` (`AGENT_HARNESS_HOME` overrides it for the tools and the
client):

- `vm/base.raw`: the clean snapshot (an APFS clone);
- `vm/disk.raw`: the agent's disk with its memory;
- `vm/console.log`: the guest console;
- `sessions.json`: maps chats to Hermes sessions;
- `telegram-permissions.json` and `mac-permissions.json`: the policies.

The app starts provisioning in the background when it opens without a VM, so it runs while the user connects
Telegram and chooses a model. Removing the VM turns that off until the user sets one up again.

1. Downloads `debian-13-genericcloud-arm64.tar.xz` (`-amd64` on an Intel Mac) and checks it against Debian's `SHA512SUMS`.
2. Builds a cloud-init `NoCloud` seed ISO with `hdiutil` (`GuestScripts.userData`).
3. Boots over EFI with NAT networking (up to 6 CPUs and 6 GB, `HarnessResources.setup`), while the provision script:
   - installs the packages the agent's installer needs (`GuestScripts.firstPackages`: `socat`, `git`, `libatomic1`
     for Node, ...), then starts Hermes (`--non-interactive --skip-browser --skip-computer-use`) and opencode at once,
     while `build-essential` (`laterPackages`) installs alongside; the snapshot still waits for every package;
   - copies the uv that Hermes' installer verified to `/usr/local/bin/uv` before the agent ever ran, so root's plugin
     installs use it instead of bootstrapping uv with pip;
   - runs Hermes and opencode once while the network is up, so their dependencies are cached;
   - applies the agent's settings once with the boot-time `/harness/bootstrap.sh`, so the first start re-runs only the
     settings that changed since (the model, the per-boot key) instead of every `hermes config set`;
   - then powers off.

   When the VM has internet (the default), the default plugins (Toolbox, Deep Memory) are not part of this step: the
   agent starts first, and `HarnessPlugins.backgroundLauncher` installs them in a `systemd-run` unit on the agent's
   own disk once the agent answers. Home shows them as still installing. They are recorded with `diskOnly`, every boot
   compares the disk's `/var/lib/harness/defaults/<id>` with the plugin's signature and installs what is missing,
   and a reset to the clean snapshot installs them in the background again. Without internet they install during
   setup and before the first start, as before (`HarnessPlugins.setupScript`, served as `/harness/maintenance.sh`;
   each plugin's `aptFirst` step runs before the jobs fork).

   apt is forced to IPv4 with timeouts, skips source and translation indexes, waits for the dpkg lock, and dpkg skips
   fsync until the end. If the guest reports nothing for 10 minutes, the harness restarts provisioning (3 attempts).
   `SetupProgress` turns the guest's `provision:` and `plugin <id>:` lines into the steps the Overview shows.
4. The disk is saved as `base.raw`. Later runs attach a NAT device only when `internet` is on; the boot-time
   maintenance hook then turns on DHCP.

On every boot `hermes-gateway.service` fetches `/harness/bootstrap.sh` from the proxy. It sets the model, the proxy
endpoint, the placeholder key, the per-boot API key, the toolsets and the two MCP servers (`telegram` and `mac`, both
`harness_mcp.py`, which loads its tool list from the proxy). Config changes don't need a new image.

## Blender renders

For Blender renders on the Mac, Dictator checks the 40 MiB attachment limit before loading the finished image.
For larger images, reduce the render size or choose JPEG output.

## Loom widgets

The agent writes simple widgets as one `.loom` file and games or multi-file tools as `addon_new` bubble projects. Dictator and Telegram use the same sandboxed widget compiler, game profile and Loom renderer.

| Tool (`mcp__widgets__…`) | What it does |
|---|---|
| `widget_docs` | One English query: a symbol, a topic (long topics come in parts, `animation 2`), `search <words>` for the best sections of every widget doc, a section id from a search, `guide`, `examples`, a library or a named example (`example calculator`; `example beacon` for 3D, `example platformer` or `example arcade` for 2D). |
| `check_widget` | Compiles at `.untrusted` trust in XPC. The profile admits bounded 2D and 3D games, inline art and the widget libraries. Compiler errors carry line and column. |
| `preview_widget` | Renders the widget with LoomUI (light or dark, any width, optional taps and state) and saves a PNG to `~/previews` in the VM, with the element tree, final state, emitted events and notes about events Telegram would ignore. |
| `send_widget` | Sends a saved widget by name, or a tested bubble project by its id `assistant.<name>`; resending a project updates its message, and Install there opens Telegram's install sheet. Runs the full gate (`LoomWidget.verify`: compile, validate, warnings as errors, headless render in both themes at the requested size with no runtime errors) and only then sends `{loom, loomVersion, width, height, name, state}`. A failure goes back to the model; after five failed attempts in a row it stops and the model answers in text. Only source is ever sent, never `.loomb`; the app recompiles it. The payload is specified in `docs/loom/plugins/loom-widgets.md`. |
| `show_table`, `show_review` | Built-in Loom cards (`TableCard.loom`, `ReviewCard.loom`) filled through `state`; a review's picture is sent as a photo before the card. |

The agent writes `~/widgets/<name>/widget.loom` directly and sends it by name. The guest attaches the source.
The guest stops bundling project files once the compressed backup exceeds 4 MiB. The widget source still sends.
A resend uses the same saved file. Standalone checks and previews are available for diagnostics and interaction tests.
The short guide is `~/.harness/WIDGETS.md`. Examples live in `Sources/LoomWidgetKit/Resources/Examples`.
Dictator lists the packaged examples once per process and reads an example's source when requested.
Games get the keyboard and gestures while focused, mouse look with `.onLook` and the pointer lock, and leave with Esc
(see [docs/building-ui.md](building-ui.md#games-and-input)).
`LoomWidgetTests` compiles every example through the widget XPC endpoint and renders it in both themes,
checks that invalid code fails with a located error, that host libraries and bytecode are refused, and that the payload
matches the app's format.
