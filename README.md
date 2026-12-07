# Dictator

Dictator (`Dictator.app`; the command line tool is `agent-harness`) runs an AI agent ([Hermes Agent](https://github.com/NousResearch/hermes-agent)) in an isolated Linux VM on your Mac and connects it to Telegram for macOS, where it is the **AI Assistant** chat. It reads and acts in Telegram within the permissions you set, builds add-ons, widgets and screen changes with Loom, and controls the Mac only when you allow it.

The model key never enters the VM: the app's proxy adds it.

## Start here

1. Build and run it inside a telegrammacos checkout: `./build.sh`, then open `bin/Dictator.app` ([setup](docs/setup.md)).
2. Press **Connect** in Home and accept in Telegram; choose a model; the **AI Assistant** chat appears at the top of Telegram's chat list.

## Documentation

- [Setting up Dictator](docs/setup.md): Getting started, setting it up with another AI agent, installing, and running it.
- [How Dictator is built](docs/architecture.md): The pieces, what isolates the agent, and the VM's storage.
- [Using Dictator](docs/usage.md): Chat commands, the command line, agents working together, and Loom widgets.
- [Diagnostics, crash reports and tests](docs/support.md): What to collect for a bug report, where crash reports go, and how to run the tests.
- [Building UI with Loom](docs/building-ui.md): add-ons, Telegram's own screens, widgets and games, and where to find the Loom docs.
- [Contributing](CONTRIBUTING.md): where things live, how a Telegram action is wired, the protocol, localization.

## License

Dictator is available under the [MIT License](LICENSE). Bundled third-party components keep their own licenses (`third-party/`, `App/Licenses/`).
