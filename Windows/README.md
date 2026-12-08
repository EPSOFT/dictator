# Dictator for Windows (preview)

An experimental Windows desktop bridge for connecting Telegram to an OpenAI-compatible AI service.

**Created and adapted for Windows by Ehsan Paydar (EPSoft)**  
Website: [epsoft.ir](https://epsoft.ir)

This is an independent community project, not an official release of or affiliated with Telegram Messenger or the original Dictator maintainers. The macOS app and its Telegram for macOS integration are unchanged.

The app connects a Telegram bot to an OpenAI-compatible Chat Completions endpoint. The endpoint can be hosted on the PC, in WSL2, or by a remote provider. This first preview does not provision Hermes, reproduce the macOS VM/security boundary, or port Telegram's native AI Assistant UI and Mac-only tools.

## Requirements

- Windows 10 or later
- .NET 8 SDK to build
- A Telegram bot token from [@BotFather](https://t.me/BotFather)
- An OpenAI-compatible server and model; local servers may not need an API key

The desktop code is managed .NET and can be published for Windows x64 (Intel/AMD) and ARM64 (including Snapdragon). The app does not directly use a GPU or NPU. Any NVIDIA, AMD, or Snapdragon acceleration is selected and provided by the configured model server.

## Build and publish

From PowerShell in this `Windows` folder:

```powershell
dotnet run --project .\Dictator.Windows\Dictator.Windows.csproj
.\publish.ps1
```

The publish script creates self-contained single-file releases under `artifacts\win-x64` and `artifacts\win-arm64`. Build either architecture from an x64 development machine; run the ARM64 release on a supported Windows ARM64 device.

To download ready-to-run builds, see the repository's **Releases** page. Pushing a version tag such as `v0.1.0` runs GitHub Actions to build both Windows architectures and attach the executables to a release.

## Configure

1. Start an OpenAI-compatible Chat Completions server. Enter its complete `/v1/chat/completions` URL, model name, and (if needed) API key. Remote endpoints must use HTTPS; HTTP is accepted only for localhost.
2. To use a service inside WSL2, install and start that service in the WSL distribution, then use its Windows-reachable local URL. Keep the service bound to localhost and do not expose an unauthenticated model endpoint to the network.
3. Create a Telegram bot with @BotFather and enter its token.
4. Enter your numeric Telegram user ID. Only messages from that account in its private chat are forwarded. Other senders and group messages are ignored.
5. Press **Start**, then open the bot's private chat and send a message. `/new` clears the in-memory conversation.

The bot token and model API key are kept in memory only and are not written to disk by this preview. On startup, previously queued Telegram updates are discarded so old messages are not replayed. Do not share the bot token or API key.

## Current limitations

- Text-only Telegram messages; no voice, file, inline, or group support.
- One in-memory conversation for the configured owner; history is lost when the app exits.
- No automatic WSL installation, Hermes provisioning, plugin system, model setup, or app updates.
- The Telegram Bot API is not the same integration as the macOS Telegram client. Keep the bot private and use a unique bot token for this app.

## License

The original Dictator project is available under the MIT License. See the repository's `LICENSE` file for details.
