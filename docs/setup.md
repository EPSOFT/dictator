# Setting up Dictator

Getting started, setting it up with another AI agent, installing, and running it.

## Getting started

1. Open Dictator. It starts preparing the agent's computer (its private Linux VM) in the background right away. The
   first setup uses a prebuilt computer when available and otherwise provisions Debian. Home shows progress. The agent can answer while Toolbox and Deep Memory finish installing in the background. [Golden VM images](golden-image.md)
2. Press **Connect** in the Set up your agent card. Telegram comes to the front and asks you to allow Dictator.
3. Press **Choose** and sign in with your ChatGPT plan (the recommended, key-free option), or add an API key or a model
   that runs on this Mac.
4. When the computer is ready the agent starts on its own, and Home tells you where to find it: **AI Assistant** at the
   top of Telegram's chat list.
5. Press **Got It** when you've found it. Home then suggests plugins picked for the apps on this Mac (Xcode, Blender,
   a browser, your files); none are needed to start chatting.

If setup stops (no network, GitHub blocked, not enough disk space), Home says why. It tries again on its own a few
times, and **Try Again** starts it at once.

## Set up Dictator with an AI agent

Ask Claude Code, Claude Desktop, ChatGPT or Codex to "set up Dictator". They do everything that doesn't need you
and tell you exactly what does, through `dictator`, a small command line tool inside the app at
`Dictator.app/Contents/Helpers/dictator`:

```
dictator guide            # the playbook the agent follows: order of steps, what needs you, what it must never do
dictator doctor [--json]  # every setup step: done, in progress, or what is missing and who has to do it
dictator setup provision  # set up the agent's computer, retry a failed setup, or start the agent
dictator setup provider --provider anthropic --api-key-stdin   # a key you gave the agent, read from stdin
dictator setup chatgpt    # opens the ChatGPT sign-in; you sign in
dictator setup connect    # Telegram asks to connect; you click Allow
dictator setup open microphone|accessibility|speech|dictation|...
dictator setup preferences --launch-at-login on --auto-update-agent on --auto-install-updates on
dictator setup plugins install whisper
dictator launch           # open Dictator and wait until it answers
```

`dictator mcp` serves the same steps as MCP tools (`dictator_doctor`, `dictator_start_setup`,
`dictator_set_provider`, `dictator_start_chatgpt_sign_in`, `dictator_request_pairing`, `dictator_open`,
`dictator_install_plugin`, `dictator_set_preferences`, plus `dictator_status`, `dictator_launch` and
`dictator_guide`; the guide is also a prompt and a resource). Home shows these commands with the real path of
your copy of Dictator and a Copy button. To register it:

```
claude mcp add dictator /Applications/Dictator.app/Contents/Helpers/dictator mcp
```

Claude Desktop (`~/Library/Application Support/Claude/claude_desktop_config.json`) and other clients that read an
`mcpServers` block:

```json
{"mcpServers": {"dictator": {"command": "/Applications/Dictator.app/Contents/Helpers/dictator", "args": ["mcp"]}}}
```

Codex CLI (`~/.codex/config.toml`): `[mcp_servers.dictator]`, `command = "/Applications/Dictator.app/Contents/Helpers/dictator"`,
`args = ["mcp"]`. ChatGPT's desktop app connects to MCP servers that its own settings allow; point it at the same
command where it offers local servers.

What an outside agent can't do, by design: `dictator` is signed as `org.telegram.agent-harness.setup` and Dictator
gives that signature the setup scope only (see [CONTRIBUTING.md](../CONTRIBUTING.md#protocol)). It can't send or read
messages, act in Telegram, turn Lockdown off, approve the Telegram connection, loosen Telegram or Mac rules, change a
provider once one was set up, add a custom model endpoint, turn updates off, or install anything but built-in plugins.
A local model or a plugin install asks you on the Mac first, and repeated Connect requests or permission prompts slow
down. Telegram's Allow sheet (it never takes focus, and Return doesn't accept it), macOS permission prompts, the
ChatGPT sign-in and Lockdown stay with you. Editing Dictator's files doesn't get around this either: pairing, the
Telegram and Mac rules, Lockdown, internet, auto-approval, the daily limit and whether a provider was set up are kept
in the Keychain, and an edit that would loosen them is ignored and shown on Home (see
[CONTRIBUTING.md](../CONTRIBUTING.md#protocol)). Environment overrides of Dictator's folders and Keychain work only in
Debug builds.

```
 Telegram for macOS                 Agent Harness.app (menu bar)                     Linux VM (Debian 13, no NIC)
 ┌──────────────────────┐  unix    ┌───────────────────────────────────┐  vsock   ┌───────────────────────────────┐
 │ pinned AI Assistant  │  socket  │ agent.sock (0600, signed server)  │  :8642   │ Hermes API server             │
 │ chat (local, text +  │─────────▶│  pairing, provider key, status    │─────────▶│  memory, skills, todo, tools  │
 │ voice)               │◀─────────│  session per chat, memory scope   │  :8643   │  opencode in ~/work           │
 │ pairing sheet        │          │  voice → Whisper plugin ─────────────────────▶│  faster-whisper (plugin)      │
 │                      │          │ action queue + Telegram policy    │◀─────────│ mcp__telegram__* (harness_mcp)│
 │ action service       │◀─ poll ──│                                   │  vsock   │ mcp__mac__*      (harness_mcp)│
 │  fixed rules enforced│          │ approved Mac scripts → osascript  │  :8080   │                               │
 └──────────────────────┘          │ proxy /llm/v1/* → OpenRouter      │◀─────────│ model.base_url = …:8080/llm/v1│
                                   │  Keychain key, limits, journal    │          │ api_key = vm-placeholder      │
                                   └───────────────────────────────────┘          └───────────────────────────────┘
```

## Install

Needs a Mac on macOS 14 or later. On an Intel Mac the VM is Debian amd64 and the first setup provisions it from Debian's
cloud image, because the golden image is arm64 only. Building requires Xcode 26 or later to compile the Icon Composer app icon
(`App/Teleharness.icon`). Its red BETA corner ribbon is `BetaRibbon.svg`, drawn with the lettering as outlined paths by
`swift scripts/beta-ribbon.swift` run from this folder.

```sh
git clone https://github.com/TelegramMessenger/telegram-macos.git
cd telegram-macos
git submodule update --init -- packages/Loom submodules/telegram-ios
git submodule update --init --recursive -- tools/agent-harness    # with third-party/agent-desktop
tools/agent-harness/build.sh    # builds bin/Dictator.app and bin/agent-harness
cp -R tools/agent-harness/bin/Dictator.app /Applications/
open /Applications/Dictator.app
```

The public checkout still lists `submodules/telegram-ios` with a GitLab SSH URL. You need access to that repository
to initialize the submodule.

Dictator lives in its own repository (`git@github.com:TelegramMessenger/Dictator.git`) but builds only inside a Telegram for
macOS checkout, where it is the submodule `tools/agent-harness`: `Package.swift` takes TGUIKit, Loom and the other
packages it shares with Telegram from `../../packages`, and `build.sh` takes the Loom compile service, the Telegram tool
catalog and the update keys from the same checkout. agent-desktop is this repository's own submodule at
`third-party/agent-desktop`.

To change Dictator, commit inside `tools/agent-harness` and push to `main` of TelegramMessenger/Dictator, then commit the
moved gitlink in Telegram with `git add -- tools/agent-harness`. Files Telegram generates into Dictator (the assistant
guide from `packages/AssistantStudio`, the duck rig from `tools/duck-sprites`) follow the same path: generate, commit
inside the submodule, push to Dictator, commit the gitlink. Telegram's beta CI builds Dictator when the gitlink moves
and something outside `Tests/`, `.github/` and the root Markdown files changed, or agent-desktop moved.

`build.sh` signs with the first Apple Development identity in your keychain, or ad hoc when there is none. Set
`CODESIGN_IDENTITY` to pick another one. Virtualization.framework needs the app to be signed with its entitlements,
so always build the app with `build.sh`; `swift build` and `swift test` in this folder are enough for compile checks
and tests. agent-desktop is built from its submodule with rustup, which installs the pinned Rust toolchain the first
time.

Telegram only talks to a harness signed as `org.telegram.agent-harness` by team `6N38VWS5BX`
(`LocalAgentClient.serverRequirement`), so a build signed with another identity, or ad hoc, runs but can't pair with
Telegram. Use a build signed by that team, or a Telegram Debug build with the requirement changed to your own team.

### Google sign-in for distribution builds

The built-in Mac Calendar connection uses EventKit and works without a Google client. To offer direct Google sign-in, set `DICTATOR_GOOGLE_OAUTH_CLIENT_FILE` to the path of Dictator's registered Google **Desktop app** client JSON when running `./build.sh`. Enable the Google Calendar API in that project and configure its consent screen for calendar list, event editing and availability. The build embeds the desktop client configuration in the signed app and CLI. Account tokens are obtained at sign-in and stored in the Mac Keychain. The same client serves Gmail and Calendar, which request their permissions separately.

Local builds can also use the existing Gmail client configuration at `~/Library/Application Support/AgentHarness/google-oauth.json` or the `AGENT_HARNESS_GOOGLE_CLIENT_ID` and `AGENT_HARNESS_GOOGLE_CLIENT_SECRET` environment variables.

## Export source

Run `scripts/export.sh <destination>` from the Dictator checkout after building its helper binaries. The exporter
reads current contents of files listed in the Git index. Stage a new file with `git add -- path/to/file` to
include it. The script also copies the required catalog and built helper binaries.

Use an empty destination for a clean snapshot. Reusing an existing destination updates exported files in place
and leaves other destination files intact.

## Run it

1. Run Telegram for macOS (Debug) and press **Connect to Telegram** in Agent Harness.
2. Telegram shows the permission sheet. Press Connect.
3. Dictator opens its Model page. Sign in with ChatGPT, paste an API key or pick a model on this Mac. Dictator
   checks the key with the provider, stores it in the Keychain, sets up the VM (about 6 minutes the first time) and
   starts the agent. The pinned AI Assistant chat shows the progress in its header.
   Dictator discards an unsaved provider key when you leave the Model page or close Settings.
4. For voice messages, install Whisper in Agent Harness → Plugins. Plugins install in a maintenance boot with NAT,
   even when internet access is off.
5. Connect Calendar, Reminders, Contacts and Notes individually in Dictator → Plugins. Allow full access for Calendar
   and Reminders, Contacts access for the address book, and Automation access to Notes. Each change asks for approval.

The app starts the agent automatically at launch once it is paired and set up.
Choosing Stop cancels automatic recovery for the current run. Starting the agent again enables recovery for the new run.

The sandboxed Release build of Telegram can only reach a socket inside its app group container. The app tries to
serve one there (`agent-harness.sock`), but macOS allows it only when Agent Harness is signed with a provisioning
profile for the `6N38VWS5BX.ru.keepcoder.Telegram` app group. A local Apple Development signature isn't enough, so
for now Release builds can't reach the agent.
