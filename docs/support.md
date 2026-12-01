# Diagnostics, crash reports and tests

What to collect for a bug report, where crash reports go, and how to run the tests.

## Diagnostics for bug reports

Activity → **Share Diagnostics…** (also in the menu bar menu) makes one `Dictator-diagnostics-<date>.zip` and offers
to share it (AirDrop, Mail, Messages, Telegram) or show it in Finder. It holds the activity journal and its rotated copy,
the VM console logs, the ten newest Dictator, AgentHarness and Telegram crash, hang and diag reports from the last two
weeks, `config.json` and `dictation.json` with keys, tokens and passwords removed, and a `summary.json` (version, Mac,
chip, RAM, free disk, status, provider and model, VM settings, plugins, incidents, dictation status). Queued messages and
background task results are only counted; nothing comes from the Keychain. Chat titles and agent activity in the journal
are included. `POST /v1/diagnostics/bundle` on the agent socket makes the same archive and returns its path.
Each export is assembled in a private working directory (mode `0700`). Dictator sets the ZIP's permissions to
`0600` (owner read/write) before moving it into place.

## Crash reports

Dictator crashes go through the same route as Telegram's. After a crash, Telegram's chat list shows "Dictator quit
unexpectedly"; sending opens @macos_stable_updater_bot with the macOS `.ips` report and a "Crash report from Dictator
<version> (<build>, harness)" caption. Telegram finds the reports in `~/Library/Logs/DiagnosticReports` by the
`org.telegram.agent-harness` bundle identifier, wherever the app is installed, and offers each one once. The Overview
page in Dictator shows the same notice with **Open Telegram**. The harness CI job posts `Dictator.app.dSYM` (and
the harness Telegram.app dSYMs) to the dSYM channel as `#harness` through `buildbox/harness-dsyms.sh`, so the crash
service symbolicates these reports like other builds; `dry_run=1` prints the file name and caption without uploading.

## Tests

```sh
swift test                                   # this package: HTTP, policies, proxy, sockets, MCP, Mac scripts (real osascript)
cd ../../packages/LocalAgent && swift test   # client, signature check, permissions, dispatcher, action service

# end-to-end against the real VM and model, with a fake Telegram account.
# The agent must be running (app or CLI). Quit Telegram first so it doesn't pick up the test's actions.
LOCAL_AGENT_E2E=1 swift test --filter LocalAgentEndToEndTests

# live evaluation against your signed-in Telegram: real requests on test conversations, checked against the replies
# and the journal (profile, a batched multi-step lookup, call history, harness and plugin control, a custom .md plugin
# created, installed, used and removed, a widget, a widget tap answered by its handler, an automation, memory across chats)
scripts/live-eval.py --account <your Telegram user id>

# live checks without touching your chats: basic skills, agents working together (parallel questions, delegation,
# a simulated hotel negotiation, a staff mission) and longer read-only jobs
agent-harness eval --suite team
```

The end-to-end suite has 13 scenarios: plain chat with session memory, unread count, the chat list without
protected chats, reading with consent, a declined read, the service chat being refused, a draft that isn't sent, a
declined send, a prompt injection inside chat messages, an opencode coding task, the app being disconnected, a Mac
notification, and a Mac script the user doesn't allow.

`build.sh` signs with your Apple Development identity and a fixed identifier, so the Keychain allows the app and the
command line tool without asking again after rebuilds. It replaces binaries atomically, so a running agent isn't
killed by a rebuild.
