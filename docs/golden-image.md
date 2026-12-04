# Golden setup layers

The first boot personalizes a sealed Debian arm64 disk containing Hermes and its public tool configuration. Toolbox, Deep Memory and opencode install on the working disk after the gateway answers. Home uses the normal per-plugin progress, failure and Try Again rows. Resetting the working disk installs the selected add-ons again. A customized Toolbox uses its own recipe.

## Build once per input change

Run on an Apple Silicon Mac with Xcode, virtualization, zstd, Python 3.9 or newer, network access and APFS space for sparse disk clones and the archives. Use an isolated Debug builder home. An initial build provisions Debian, then seals a clone with networking detached. The builder exports the locked Hermes command, its Python environment and public settings. It removes identity, logs, credentials, build caches and optional command-line tools. Personalization runs offline and generates the VM identity and SSH keys. The memory pack creates the database and its credentials on the destination VM.

```sh
export AGENT_HARNESS_HOME="$HOME/harness-build/golden-builder"
scripts/golden-build.sh "$DICTATOR_BUILD" "$ASSETS"
export DICTATOR_GOLDEN_CATALOG="$ASSETS/$DICTATOR_BUILD/manifest.json"
```

The Telegram release job runs this step before packaging Dictator. An existing catalog can be supplied by an earlier job for the same build. Both CLI and app bundles carry the catalog under their code signatures. Keep the output tree, including `published/<name>/<input-fingerprint>.json`, between releases. The input digest covers the layer recipe, its locks, the actual generated guest scripts used by the layer and its required base. Debian is pinned by archive SHA-256 and package snapshot. Hermes uses its commit and lockfiles. Deep Memory uses an exact arm64 Python lock, including OpenAI 2, and both models’ pinned content hashes. The opencode release archive has an exact version and checksum.

`bootstrap` is an input of the base, so a tool, guard or skill change must leave its text alone; otherwise every release rebuilds and republishes the base. The app serves `bootstrap` and the files it fetches afresh whenever the agent starts, so new values travel in those files. The guard plugin whose hash it checks lists a fixed set of Dictator's tools (`GuestGuardPlugin.toolsNotAsked`) and asks Dictator about every other tool; Dictator allows its own current tools there, and a `tool_call` whose calls, parsed as Hermes parses them, name only those tools (`GuestGuardPlugin.leftToDictator`); it guards their calls itself. A listed name Dictator no longer owns (`GuestGuardPlugin.retiredToolNames`) is dropped from model requests and refused on the tool route, so nothing else can run under it unasked. To replace a skill's shipped copy, add its hash to `GuestSkills.retired`: `repair_skills.py` deletes that copy before `bootstrap` installs the new one, and the skill lines in `bootstrap` keep `goldenBootstrapRetired`. `GoldenImageTests` pins the base recipes.

The builder checks the recorded archive before skipping that layer. The app build number selects a catalog. It does not participate in the layer fingerprint, so unchanged layers can serve multiple releases. The local build record tracks available artifacts. The channel publisher must separately record successful uploads so a failed upload can be retried.

## Publish through the Dictator updates channel

Telegram's `buildbox/dictator-assets-publish.py` takes each new pair from `$ASSETS/<name>/<fingerprint>/`, adds `dictatorBuild`, signs the sidecar with Telegram's Ed25519 update key (the `SUPublicEDKey` that also signs Telegram's feed and Loom updates) and posts `dictator-<name>-<fingerprint>.tar`, then the signed `.json`, to the release's Dictator updates channel before the appcast. A record per channel and fingerprint keeps an unchanged layer from being posted again. The appcast must stay the newest post: released Telegram builds without the asset fetcher read only the newest post. Telegram verifies the signature before it parses the sidecar, checks the archive's size and SHA-256, never opens the archive and stores the pair, unchanged, under its group container's `AgentHarness/assets/<name>/<fingerprint>/`.

The sidecar lists the archive length and SHA-256, its files, its fingerprint and the required base for an add-on. For each file, join its path, decimal byte length and lowercase SHA-256 with tabs. Sort the lines, join them with LF and no trailing LF, hash the UTF-8 bytes with SHA-256 and take the first 16 hex characters. The self-describing `pack.json` is outside this file list. The hash of the complete tar covers it as well.

The base tar carries `dictator-arm64.raw.zst` and its input inventory. Each add-on carries `inputs.json`, `pack.json`, a filesystem payload in `payload.tar.xz`, an idempotent `install.sh`, and `check.sh`. The checks run before the VM records installation. Both Python environments are prepared at build time. Add-on installation uses local Debian archives and does not contact a package index or a model host.

Dictator reuses its verified private copy or imports the shared archive, asks the connected Telegram client for `assets.fetch` with the name, fingerprint and build, follows its progress and gives up after a minute without any, checks the shared folder again and then tries HTTPS. Only the catalog inside the signed app pins an archive: a build without a catalog never sets up from a golden image, and nothing from Telegram, the shared folder or the mirror is used unless its size and SHA-256 match the catalog. The HTTPS mirror is `dictator-golden/<name>/<fingerprint>/<archive>` under the stable or beta updates prefix; the publisher uploads it when the update host is configured. Support byte ranges for interrupted transfers. If the base is unavailable, setup provisions Debian. If a pack is unavailable or fails its check, the VM uses the normal background installer. On that path Deep Memory uses the Mac model downloader, its stall detector and upstream fallback.

## Release checks

- Verify a second build number skips each unchanged layer and yields the same four archive hashes.
- In a fresh isolated home, test the locally staged channel pairs with the guest network device disabled. Send a message through Hermes, check Deep Memory readiness and confirm all three working-disk records. Reset and repeat. Personalization must give independent machines distinct keys and database credentials.
- Repeat with an empty base cache over a rate-limited range-capable HTTPS endpoint. Exercise missing, interrupted and damaged assets. Withhold the packs in an internet-enabled run and check the normal install rows, real downloads and retry.
- On a distribution-signed build, pair Telegram, evict one shared pair and confirm the client socket request downloads the matching sidecar and archive from the intended updates channel.
