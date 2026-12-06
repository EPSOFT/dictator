import Foundation

public enum GuestScripts {
    public static let proxyPort: UInt32 = 8080
    public static let agentPort: UInt32 = 8642
    public static let placeholderSecret = "vm-placeholder"
    public static let guestProxyURL = "http://127.0.0.1:8080"
    public static let provisionSucceeded = "PROVISION_OK"
    public static let provisionFailed = "PROVISION_FAILED"
    public static let imageVersion = 2
    static let firstPackages = ["socat", "curl", "git", "ca-certificates", "libatomic1", "nftables", "xz-utils", "unzip"]
    static let laterPackages = ["build-essential"]
    static let gatewayEnvironment = [
        "Environment=HOME=/home/hermes",
        "Environment=PATH=/home/hermes/.local/bin:/home/hermes/.opencode/bin:/usr/local/bin:/usr/bin:/bin",
        "Environment=OPENCODE_DISABLE_AUTOUPDATE=1",
        "Environment=OPENCODE_DISABLE_MODELS_FETCH=1"
    ]

    static let nonDumpablePython = #"""
import sys

if sys.platform.startswith("linux"):
    try:
        import ctypes

        libc = ctypes.CDLL(None, use_errno=True)
        if libc.prctl(4, 0, 0, 0, 0) != 0:
            raise OSError(ctypes.get_errno(), "prctl(PR_SET_DUMPABLE) failed")
    except Exception as error:
        print("couldn't disable process dumps: %s" % error, file=sys.stderr)
"""#

    public static func shellQuote(_ value: String) -> String {
        return "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    public static func metaData(instanceId: String) -> String {
        return """
        instance-id: \(instanceId)
        local-hostname: hermes-vm

        """
    }

    public static func userData(config: HarnessConfig, hermes: HermesRelease? = nil, golden: Bool = false) -> String {
        let installArgs = HermesInstaller.arguments(channel: config.hermesChannel, release: hermes)
        let installerFolder = golden ? "" : "installer=$(mktemp -d)\n      chmod 755 \"$installer\"\n      "
        let installerFile = golden ? "/tmp/hermes-install.sh" : "\"$installer/hermes-install.sh\""
        let installerCommand = golden ? "'bash /tmp/hermes-install.sh \(installArgs)'" : "\"bash $installer/hermes-install.sh \(installArgs)\""
        let installerURL = HermesInstaller.scriptURL(hermes)
        return """
        #cloud-config
        hostname: hermes-vm
        output:
          all: "| tee -a /var/log/cloud-init-output.log /dev/hvc0"
        users:
          - default
          - name: hermes
            gecos: Hermes Agent
            shell: /bin/bash
            lock_passwd: true
        bootcmd:
          - [sh, -c, "systemctl mask --now apt-daily.timer apt-daily-upgrade.timer unattended-upgrades.service >/dev/null 2>&1 || true"]
          - [sh, -c, "mkdir -p /etc/dpkg/dpkg.cfg.d; echo force-unsafe-io > /etc/dpkg/dpkg.cfg.d/harness-setup; rm -f /var/lib/man-db/auto-update"]
          - [sh, -c, "sed -i -E 's/^Types: deb deb-src$/Types: deb/' /etc/apt/sources.list.d/*.sources 2>/dev/null; sed -i -E '/^deb-src /d' /etc/apt/sources.list 2>/dev/null; true"]
          - [sh, -c, "printf 'Acquire::ForceIPv4 \\"true\\";\\nAcquire::Retries \\"5\\";\\nAcquire::Languages \\"none\\";\\nDPkg::Lock::Timeout \\"900\\";\\nAcquire::http::Timeout \\"30\\";\\nAcquire::https::Timeout \\"30\\";\\n' > /etc/apt/apt.conf.d/99harness"]
          \(GuestScripts.networkCheckCommand)
        write_files:
          - path: /etc/modules-load.d/harness-vsock.conf
            content: |
              vmw_vsock_virtio_transport
          - path: /etc/default/grub.d/99-harness.cfg
            content: |
              GRUB_TIMEOUT=0
              GRUB_CMDLINE_LINUX_DEFAULT="$GRUB_CMDLINE_LINUX_DEFAULT console=hvc0"
          - path: /etc/systemd/system/harness-bridge.service
            content: |
              [Unit]
              Description=Agent harness vsock bridge to the host proxy
              [Service]
              ExecStartPre=-/sbin/modprobe vmw_vsock_virtio_transport
              ExecStart=/usr/bin/socat TCP-LISTEN:\(proxyPort),bind=127.0.0.1,reuseaddr,fork VSOCK-CONNECT:2:\(proxyPort)
              Restart=always
              RestartSec=1
              [Install]
              WantedBy=multi-user.target
          - path: /etc/systemd/system/harness-agent-listener.service
            content: |
              [Unit]
              Description=Expose the Hermes API server to the host over vsock
              [Service]
              ExecStartPre=-/sbin/modprobe vmw_vsock_virtio_transport
              ExecStart=/usr/bin/socat VSOCK-LISTEN:\(agentPort),reuseaddr,fork TCP:127.0.0.1:\(agentPort)
              Restart=always
              RestartSec=1
              [Install]
              WantedBy=multi-user.target
          - path: /etc/systemd/system/hermes-gateway.service
            content: |
              [Unit]
              Description=Hermes Agent gateway (API server for the Telegram client)
              After=harness-bridge.service
              Requires=harness-bridge.service
              [Service]
              User=hermes
              WorkingDirectory=/home/hermes
              \(gatewayEnvironment.joined(separator: "\n      "))
              ExecStartPre=/usr/local/bin/harness-bootstrap
              TimeoutStartSec=300
              ExecStart=/home/hermes/.local/bin/hermes gateway run --replace
              Restart=always
              RestartSec=5
              RestartPreventExitStatus=78
              [Install]
              WantedBy=multi-user.target
          - path: /etc/systemd/system/harness-maintenance.service
            content: |
              [Unit]
              Description=Run a maintenance task (plugin install) when the host offers one
              After=harness-bridge.service
              Requires=harness-bridge.service
              Before=hermes-gateway.service
              [Service]
              Type=oneshot
              ExecStart=/usr/local/bin/harness-maintenance
              TimeoutStartSec=3600
              [Install]
              WantedBy=multi-user.target
          - path: /usr/local/bin/harness-maintenance
            permissions: '0755'
            content: |
              #!/bin/bash
              for attempt in $(seq 1 30); do
                curl -fsS --max-time 2 \(guestProxyURL)/harness/ping >/dev/null 2>&1 && break
                sleep 1
              done
              if curl -fsS --max-time 10 \(guestProxyURL)/harness/maintenance.sh -o /run/harness-maintenance.sh 2>/dev/null; then
                bash /run/harness-maintenance.sh
              fi
              exit 0
          - path: /etc/systemd/system/harness-journal.service
            content: |
              [Unit]
              Description=Forward the Hermes gateway log to the host journal
              After=harness-bridge.service
              [Service]
              ExecStart=/usr/local/bin/harness-journal
              Restart=always
              RestartSec=2
              [Install]
              WantedBy=multi-user.target
          - path: /usr/local/bin/harness-journal
            permissions: '0755'
            content: |
              #!/bin/bash
              journalctl -f -n 0 -o cat -u hermes-gateway.service | while IFS= read -r line; do
                printf 'hermes: %s\\n' "$line" | /usr/local/bin/harness-log
              done
          - path: /usr/local/bin/harness-log
            permissions: '0755'
            content: |
              #!/bin/bash
              curl -fsS --max-time 5 --data-binary @- \(guestProxyURL)/harness/log >/dev/null 2>&1 || true
          - path: /usr/local/bin/harness-bootstrap
            permissions: '0755'
            content: |
              #!/bin/bash
              set -euo pipefail
              for attempt in $(seq 1 60); do
                curl -fsS --max-time 2 \(guestProxyURL)/harness/ping >/dev/null 2>&1 && break
                sleep 1
              done
              curl -fsS \(guestProxyURL)/harness/bootstrap.sh -o /tmp/harness-bootstrap.sh
              bash /tmp/harness-bootstrap.sh
          - path: /usr/local/bin/harness-provision
            permissions: '0755'
            content: |
              #!/bin/bash
              set -uo pipefail
              report() { echo "$*"; echo "$*" | /usr/local/bin/harness-log; }
              fail() { tail -n 40 "$1" | /usr/local/bin/harness-log; report "\(provisionFailed) $2"; sync; poweroff; exit 1; }
              netfail() { case "$1" in 5|6) kind=dns;; 7) kind=connect;; 28) kind=timeout;; 35|51|53|54|58|59|60|77|80|83|90|91) kind=tls;; 22) kind=http;; *) kind=unknown;; esac; report "\(SetupNetwork.guestPrefix)$2 $kind"; }
              reach() { curl -fsS --connect-timeout 10 --max-time 20 -o /dev/null "https://$1/" 2>/dev/null; code=$?; [ "$code" = 0 ] || [ "$code" = 22 ] || netfail "$code" "$1"; }
              export DEBIAN_FRONTEND=noninteractive
              aptget() { apt-get -o Dpkg::Options::=--force-confold "$@" 2>&1 | tee -a /var/log/harness-apt.log; }
              \(golden ? GoldenBuilder.pinPackages.replacingOccurrences(of: "\n", with: "\n              ") : "")
              packages=0
              for attempt in 1 2 3; do
                if aptget update && aptget install -y \(firstPackages.joined(separator: " ")); then packages=1; break; fi
                sleep $((attempt * 5))
              done
              if [ "$packages" != 1 ] || ! command -v socat >/dev/null 2>&1 || ! command -v curl >/dev/null 2>&1 || ! command -v git >/dev/null 2>&1; then
                echo "\(provisionFailed) packages: the Debian packages didn't install" | tee /dev/hvc0
                sync
                poweroff
                exit 1
              fi
              (
                for attempt in 1 2 3; do
                  aptget install -y \(laterPackages.joined(separator: " ")) >/dev/null && exit 0
                  sleep $((attempt * 5))
                  aptget update >/dev/null
                done
                exit 1
              ) &
              later=$!
              laterstatus=""
              waitlater() { if [ -z "$laterstatus" ]; then wait "$later"; laterstatus=$?; fi; return "$laterstatus"; }
              modprobe vmw_vsock_virtio_transport || true
              systemctl daemon-reload
              systemctl start harness-bridge.service
              for attempt in $(seq 1 20); do curl -fsS --max-time 2 \(guestProxyURL)/harness/ping >/dev/null 2>&1 && break; sleep 0.5; done
              report "provision: packages ready, kernel $(uname -r)"
              defaults=""
              if curl -fsS --max-time 10 \(guestProxyURL)/harness/maintenance.sh -o /run/harness-defaults.sh 2>/dev/null; then
                bash /run/harness-defaults.sh >/var/log/harness-defaults.log 2>&1 &
                defaults=$!
              fi
              (
                \(golden ? "exit 0" : "")
                report "provision: installing opencode"
                for attempt in 1 2 3; do
                  su - hermes -c 'curl -fsSL https://opencode.ai/install | bash -s -- --no-modify-path' >>/var/log/opencode-install.log 2>&1 && break
                  [ "$attempt" = 3 ] && { reach opencode.ai; reach github.com; fail /var/log/opencode-install.log "opencode install"; }
                  report "provision: retrying the opencode installer ($((attempt + 1)) of 3)"
                  sleep $((attempt * 10))
                done
                test -x /home/hermes/.opencode/bin/opencode || fail /var/log/opencode-install.log "opencode binary missing"
                ln -sf /home/hermes/.opencode/bin/opencode /usr/local/bin/opencode
                report "provision: opencode $(su - hermes -c '/home/hermes/.opencode/bin/opencode --version' 2>&1 | head -n 1)"
                su - hermes -c 'mkdir -p ~/.config/opencode ~/work && curl -fsS \(guestProxyURL)/harness/files/opencode.json -o ~/.config/opencode/opencode.json' || fail /var/log/opencode-install.log "opencode config"
                su - hermes -c 'cd ~/work && OPENCODE_DISABLE_AUTOUPDATE=1 timeout 180 /home/hermes/.opencode/bin/opencode run "reply with ok"' >/var/log/opencode-warmup.log 2>&1 || true
                if grep -qE "no model key in this mode|harness_policy" /var/log/opencode-warmup.log; then report "provision: opencode reaches the host proxy"; else tail -n 15 /var/log/opencode-warmup.log | /usr/local/bin/harness-log; report "provision: opencode did not reach the host proxy; it may not work offline"; fi
              ) &
              tools=$!
              update-grub >/var/log/harness-grub.log 2>&1 || report "provision: update-grub failed, console stays default"
              systemctl mask systemd-networkd-wait-online.service >/dev/null 2>&1 || true
              report "provision: installing the agent (\(hermes?.tag ?? config.hermesChannel))"
              \(installerFolder)curl -fsSL --connect-timeout 20 --max-time 180 --retry 3 --retry-delay 5 \(installerURL) -o \(installerFile) 2>/var/log/hermes-download.log
              code=$?
              if [ "$code" != 0 ]; then
                netfail "$code" raw.githubusercontent.com
                fail /var/log/hermes-download.log "couldn't download the agent installer from raw.githubusercontent.com ($(tail -n 1 /var/log/hermes-download.log)). The VM reaches the internet through this Mac: if GitHub is blocked on this network, turn on a VPN that covers the whole Mac, not just the browser, and set up the VM again"
              fi
              \(golden ? GoldenBuilder.shallowCheckout : "")
              chmod 644 \(installerFile)
              : > /var/log/hermes-install.log
              ( tail -n +1 -F /var/log/hermes-install.log 2>/dev/null | grep --line-buffered -E '^(→|✓) ' | while IFS= read -r line; do report "provision: agent: ${line#* }"; done ) &
              watcher=$!
              for attempt in 1 2 3; do
                su - hermes -c \(installerCommand) >>/var/log/hermes-install.log 2>&1 && break
                [ "$attempt" = 3 ] && { pkill -P "$watcher"; reach github.com; reach pypi.org; reach files.pythonhosted.org; fail /var/log/hermes-install.log "hermes install"; }
                report "provision: agent: the installer failed, trying again ($((attempt + 1)) of 3)"
                waitlater
                sleep $((attempt * 15))
              done
              sleep 1
              pkill -P "$watcher" 2>/dev/null
              kill "$watcher" 2>/dev/null
              if [ ! -x /home/hermes/.local/bin/hermes ]; then
                launcher=$(find /home/hermes/.hermes -maxdepth 5 -path '*/.hermes/bin/hermes' -type f -executable 2>/dev/null | head -n 1)
                if [ -n "$launcher" ]; then
                  su - hermes -c "mkdir -p ~/.local/bin && ln -sf '$launcher' ~/.local/bin/hermes"
                  report "provision: the installer left the hermes command off PATH; linked $launcher"
                else
                  ls -la /home/hermes/.local/bin /home/hermes/.hermes /home/hermes/.hermes/hermes-agent/.hermes/bin 2>&1 | /usr/local/bin/harness-log
                fi
              fi
              test -x /home/hermes/.local/bin/hermes || fail /var/log/hermes-install.log "hermes binary missing"
              report "provision: $(su - hermes -c '/home/hermes/.local/bin/hermes --version' 2>&1 | head -n 1)"
              report "provision: agent ready"
              uv=$(ls -1 /home/hermes/.hermes/tools/uv-*/uv 2>/dev/null | sort -V | tail -n 1)
              [ -n "$uv" ] && "$uv" --version >/dev/null 2>&1 && install -m 0755 -o root -g root "$uv" /usr/local/bin/uv
              wait "$tools"
              if ! waitlater; then
                fail /var/log/harness-apt.log "packages: \(laterPackages.joined(separator: ", ")) didn't install"
              fi
              report "provision: warming up the API server while the network is up"
              su - hermes -c '/home/hermes/.local/bin/hermes config set API_SERVER_KEY provision-warmup-0123456789 && timeout 90 /home/hermes/.local/bin/hermes gateway run' >/var/log/hermes-warmup.log 2>&1 &
              warmup=$!
              ready=0
              for attempt in $(seq 1 160); do
                if curl -fsS --max-time 2 http://127.0.0.1:\(agentPort)/health >/dev/null 2>&1; then ready=1; break; fi
                sleep 0.5
              done
              pkill -INT -u hermes -f "gateway run" || true
              wait $warmup || true
              if [ "$ready" != 1 ] || grep -qE "requirements not met|Installing Python dependencies failed" /var/log/hermes-warmup.log; then fail /var/log/hermes-warmup.log "api server warm-up"; fi
              su - hermes -c '/home/hermes/.local/bin/hermes config unset API_SERVER_KEY' >/dev/null 2>&1 || true
              report "provision: preparing the agent's settings"
              su - hermes -c 'curl -fsS --max-time 10 \(guestProxyURL)/harness/bootstrap.sh -o /tmp/harness-prepare.sh && timeout 300 bash /tmp/harness-prepare.sh' >/var/log/harness-prepare.log 2>&1 || report "provision: the agent's settings apply when it first starts"
              pkill -u hermes -f harness_widgets.py || true
              su - hermes -c '/home/hermes/.local/bin/hermes config unset API_SERVER_KEY; rm -f /tmp/harness-prepare.sh "$HOME/.harness/secrets.env"' >/dev/null 2>&1 || true
              report "provision: API server ready"
              if [ -n "$defaults" ]; then
                for attempt in $(seq 1 1200); do
                  kill -0 "$defaults" 2>/dev/null || break
                  [ $((attempt % 60)) = 1 ] && report "provision: waiting for the default plugins"
                  sleep 1
                done
                if kill -0 "$defaults" 2>/dev/null; then
                  report "provision: the default plugins took too long; they install before the agent starts"
                  pkill -P "$defaults"
                  kill "$defaults"
                  wait "$defaults" 2>/dev/null
                  pkill -x apt-get
                  pkill -x dpkg
                  sleep 2
                  dpkg --configure -a >/var/log/harness-dpkg-repair.log 2>&1 || true
                fi
                wait "$defaults" 2>/dev/null || true
              fi
              systemctl enable harness-bridge.service harness-agent-listener.service harness-journal.service harness-maintenance.service hermes-gateway.service
              rm -f /etc/dpkg/dpkg.cfg.d/harness-setup
              [ -d /var/lib/man-db ] && touch /var/lib/man-db/auto-update
              touch /etc/cloud/cloud-init.disabled
              apt-get clean
              report "\(provisionSucceeded)"
              sync
              poweroff
        runcmd:
          - [bash, /usr/local/bin/harness-provision]

        """
    }

    static let replacedToolsets: Set<String> = ["memory"]
    static let parallelAgents = 3
    static let skillNudgeInterval = 40
    static let requiredToolsets = ["vision", "delegation", "code_execution"]
    static let toolListingTokens = 12000
    static let deferredTools = [
        "vision_analyze", "image_generate", "text_to_speech", "web_extract", "execute_code", "delegate_task", "patch",
        "skill_manage", "session_search", "todo_list", "process_manage", "cronjob_manage", "manage_connections",
        "computer_use", "browser_exec", "browser_cdp", "browser_dialog", "browser_vault",
        "drive_preview", "gui_tour", "desktop_preview", "annotate_preview", "manage_catalog", "show_tip",
        "desktop_project", "close_terminal", "set_theme", "read_terminal", "read_window_below", "focus_pane"
    ]

    static func apiRetries(_ config: HarnessConfig) -> Int {
        return config.provider == "chatgpt" ? 1 : 3
    }

    static func recoveryCycles(_ config: HarnessConfig) -> Int {
        return config.provider == "chatgpt" ? 0 : 5
    }

    static func contextLength(_ config: HarnessConfig) -> Int {
        if LLMProviders.isCustomId(config.provider) {
            if let length = config.customEndpoint(config.provider)?.contextLength, length > 0 { return length }
            return 32_768
        }
        return config.provider == "chatgpt" ? 272_000 : 200_000
    }

    static func compressionThresholdTokens(contextLength: Int) -> Int? {
        guard (1...131_072).contains(contextLength) else { return nil }
        return max(1, contextLength * 15 / 100)
    }

    static let toolListingPercent = 10

    static func toolsets(_ config: HarnessConfig) -> [String] {
        let chosen = config.toolsets.filter { !GuestScripts.replacedToolsets.contains($0) && ($0 != "web" || config.internet) }
        return chosen + (requiredToolsets + (config.internet ? ["web"] : [])).filter { !chosen.contains($0) }
    }

    static let vmServerLauncher = "set -a; if [ -f \"$HOME/.harness/secrets.env\" ]; then . \"$HOME/.harness/secrets.env\"; fi; set +a; exec \"$@\""

    static func launcher(secrets: [String]) -> String {
        let names = secrets.filter { $0.range(of: "^[A-Za-z_][A-Za-z0-9_]*$", options: .regularExpression) != nil }
        guard !secrets.isEmpty, names.count == secrets.count else {
            return vmServerLauncher
        }
        let pattern = "^export (" + names.joined(separator: "|") + ")="
        return "if [ -f \"$HOME/.harness/secrets.env\" ]; then eval \"$(grep -E '\(pattern)' \"$HOME/.harness/secrets.env\")\"; fi; exec \"$@\""
    }

    static func vmServerLines(_ config: HarnessConfig) -> [String] {
        let reserved = Set(ToolCatalog.services.map(\.id))
        let active = config.vmServers.filter { HarnessConfig.VMServer.isValidId($0.id) && !reserved.contains($0.id) }
        let retired = config.retiredVMServers.filter { id in HarnessConfig.VMServer.isValidId(id) && !reserved.contains(id) && !active.contains { $0.id == id } }
        return retired.map { "\"$HOME/.local/bin/hermes\" config unset mcp_servers.\($0) >/dev/null 2>&1 || true" } + active.flatMap { server -> [String] in
            let args = ["-c", launcher(secrets: server.secrets), "mcp-\(server.id)", server.command] + server.args
            let encoded = (try? JSONSerialization.data(withJSONObject: args, options: [.withoutEscapingSlashes])).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
            return [
                "hermes config set mcp_servers.\(server.id).command /bin/bash",
                "hermes config set mcp_servers.\(server.id).args \(shellQuote(encoded))",
                "hermes config set mcp_servers.\(server.id).timeout 120"
            ]
        }
    }

    static let configuredStamp = "$HOME/.harness/configured"

    public static func bootstrap(config: HarnessConfig, agentAPIKey: String) -> String {
        return bootstrap(config: config, agentAPIKey: agentAPIKey, runtime: false)
    }

    static func bootstrap(config: HarnessConfig, agentAPIKey: String, runtime: Bool) -> String {
        let context = GuestScripts.contextLength(config)
        let toolsets = GuestScripts.toolsets(config).joined(separator: ", ")
        let mcp = ToolCatalog.services.flatMap { service -> [String] in
            let arguments = ["/home/hermes/.harness/harness_mcp.py", service.id] + service.serverArguments
            let args = "hermes config set mcp_servers.\(service.id).args \(shellQuote("[" + arguments.map { "\"\($0)\"" }.joined(separator: ", ") + "]"))"
            return [
                "hermes config set mcp_servers.\(service.id).command /usr/bin/python3",
                runtime ? "if [ ! -r \(GuestAgentAccess.mcpConfigPath) ]; then \(args); fi" : args,
                "hermes config set mcp_servers.\(service.id).timeout \(service.timeout)",
                "hermes config set mcp_servers.\(service.id).supports_parallel_tool_calls \(service.runsInParallel)"
            ]
        } + vmServerLines(config)
        var lines: [String] = [
            "#!/bin/bash",
            "set -euo pipefail",
            "applied=\(configuredStamp)",
            "confighash() { cat \"$HOME/.hermes/config.yaml\" 2>/dev/null | sha256sum | cut -c1-64; }",
            "reuse=0; if [ -f \"$applied\" ] && [ \"$(head -n 1 \"$applied\")\" = \"$(confighash)\" ]; then reuse=1; fi",
            "mkdir -p \"$HOME/.harness\"; : > \"$applied.next\"",
            "hermes() { local line; line=$(printf '%q ' \"$@\"); echo \"$line\" >> \"$applied.next\"; if [ \"$reuse\" = 1 ] && grep -Fxq -- \"$line\" \"$applied\"; then return 0; fi; \"$HOME/.local/bin/hermes\" \"$@\" >/dev/null; }",
            "hermes config set model.provider custom",
            "hermes config set model.base_url \(shellQuote(guestProxyURL + "/llm/v1"))",
            "hermes config set model.api_key \(placeholderSecret)",
            "hermes config set model.default \(shellQuote(config.model))",
            "hermes config set auxiliary.vision.provider custom",
            "hermes config set auxiliary.vision.base_url \(shellQuote(guestProxyURL + "/llm/v1"))",
            "hermes config set auxiliary.vision.api_key \(placeholderSecret)",
            "hermes config set auxiliary.vision.model \(shellQuote(config.model))",
            "hermes config set auxiliary.compression.provider custom",
            "hermes config set auxiliary.compression.base_url \(shellQuote(guestProxyURL + "/llm/v1"))",
            "hermes config set auxiliary.compression.api_key \(placeholderSecret)",
            "hermes config set auxiliary.compression.model \(shellQuote(config.model))",
            "hermes config set model.context_length \(context)",
            "hermes config set auxiliary.compression.context_length \(context)",
            "hermes config set compression.enabled true",
            "hermes config set compression.threshold 0.25",
            "hermes config set tools.tool_search.listing_max_tokens \(GuestScripts.toolListingTokens)",
            "hermes config set tools.tool_search.defer \(shellQuote("[" + deferredTools.joined(separator: ", ") + "]"))",
            "hermes config set tools.tool_search.threshold_pct \(GuestScripts.toolListingPercent)",
            "extra=\"\"; [ -f \(HarnessPlugins.computerUseMarker) ] && extra=\"$extra, computer_use\"; [ -f \(HarnessPlugins.browserToolMarker) ] && extra=\"$extra, browser\"; true",
            "hermes config set platform_toolsets.api_server \"[\(toolsets)$extra]\" || hermes config set platform_toolsets.api_server \(shellQuote("[" + toolsets + "]"))",
            "hermes config set delegation.max_concurrent_children \(GuestScripts.parallelAgents) || true",
        ]
        let thresholdCap = compressionThresholdTokens(contextLength: context)
        if runtime || thresholdCap != nil, let index = lines.firstIndex(of: "hermes config set compression.threshold 0.25") {
            lines.insert("hermes config set compression.threshold_tokens \(thresholdCap.map(String.init) ?? "null")", at: index + 1)
        }
        if runtime {
            lines.insert("if grep -q '/hermes-gateway.service' /proc/self/cgroup 2>/dev/null && [ ! -r \(GuestAgentAccess.gatewayUnitPath) ]; then echo \"gateway: host-only agent API access hasn't been installed\" | /usr/local/bin/harness-log; exit 1; fi", at: 2)
        }
        if OpenCodeGo.matches(URL(string: config.llmBaseURL)) {
            lines.append("hermes config set providers.dictator.base_url \(shellQuote(guestProxyURL + "/llm/v1"))")
            lines.append("hermes config set providers.dictator.session_affinity_header \(OpenCodeGo.sessionHeader)")
        }
        let routes: [String] = AgentLane.allCases.flatMap { lane -> [String] in [
            "hermes config set platforms.api_server.extra.model_routes.\(lane.route).model \(lane.route) || true",
            "hermes config set platforms.api_server.extra.model_routes.\(lane.route).provider custom || true",
            "hermes config set platforms.api_server.extra.model_routes.\(lane.route).base_url \(shellQuote(guestProxyURL + "/llm/v1")) || true",
            "hermes config unset platforms.api_server.extra.model_routes.\(lane.route).api_key || true",
            "hermes config set model_overrides.custom.\(lane.route).context_window \(context) || true"
        ] }
        lines.append(contentsOf: routes)
        lines.append(contentsOf: [
            "hermes config set skills.creation_nudge_interval \(GuestScripts.skillNudgeInterval) || true",
            "hermes config set agent.api_max_retries \(GuestScripts.apiRetries(config)) || true",
            "hermes config set agent.auto_recovery_cycles \(GuestScripts.recoveryCycles(config)) || true",
            "\"$HOME/.local/bin/hermes\" config set API_SERVER_KEY \(shellQuote(agentAPIKey)) >/dev/null",
            "hermes config set API_SERVER_HOST 127.0.0.1",
            "hermes config set API_SERVER_PORT \(agentPort)",
            "hermes config set approvals.mode \(config.autoApprove ? "off" : "manual")",
            "hermes config set memory.memory_enabled false",
            "hermes config set memory.user_profile_enabled false",
            "hermes tools disable memory || true",
            "mkdir -p \"$HOME/.harness\" \"$HOME/.config/opencode\" \"$HOME/work\"",
            "fetch() { curl -fsS --max-time 10 \(guestProxyURL)/harness/files/$1 -o \"$2.tmp\" && mv \"$2.tmp\" \"$2\"; }",
            "fetch repair_db.py \"$HOME/.harness/repair_db.py\" && (python3 \"$HOME/.harness/repair_db.py\" \"$HOME/.hermes\" 2>&1 | /usr/local/bin/harness-log) || true",
            "fetch repair_skills.py \"$HOME/.harness/repair_skills.py\" && (python3 \"$HOME/.harness/repair_skills.py\" \"$HOME/.hermes/skills\" 2>&1 | /usr/local/bin/harness-log) || true",
            "fetch harness_mcp.py \"$HOME/.harness/harness_mcp.py\"",
        ])
        lines.append(contentsOf: GuestSkills.bootstrapLines)
        let legacyWidgetStartup = "if [ -f \"$HOME/.harness/harness_widgets.py.new\" ] && cmp -s \"$HOME/.harness/harness_widgets.py.new\" \"$HOME/.harness/harness_widgets.py\" && pgrep -u \"$(id -u)\" -f harness_widgets.py >/dev/null; then rm -f \"$HOME/.harness/harness_widgets.py.new\"; else [ -f \"$HOME/.harness/harness_widgets.py.new\" ] && mv -f \"$HOME/.harness/harness_widgets.py.new\" \"$HOME/.harness/harness_widgets.py\"; pkill -u \"$(id -u)\" -f harness_widgets.py || true; setsid python3 \"$HOME/.harness/harness_widgets.py\" </dev/null >>\"$HOME/.harness/widgets.log\" 2>&1 & fi"
        lines.append(contentsOf: [
            "fetch SOUL.md \"$HOME/.hermes/SOUL.md\"",
            "fetch ASSISTANT.md \"$HOME/.harness/ASSISTANT.md\"",
            "if [ -f \(HarnessPlugins.desktopMarker) ]; then fetch DESKTOP.md \"$HOME/.harness/DESKTOP.md\" && echo 'Desktop installed: read ~/.harness/DESKTOP.md for desktop tasks.' >> \"$HOME/.hermes/SOUL.md\" || true; fi",
            runtime ? "for marker in \(HarnessPlugins.addonMarkers)/*; do [ -f \"$marker\" ] || continue; addon=${marker##*/}; fetch \"addon-$addon.md\" \"$HOME/.harness/addon-$addon.md\" && { echo; echo \"Installed add-on $addon (ready to use now; the same text is in ~/.harness/addon-$addon.md):\"; cat \"$HOME/.harness/addon-$addon.md\"; } >> \"$HOME/.hermes/SOUL.md\" || true; done" : "for marker in \(HarnessPlugins.addonMarkers)/*; do [ -f \"$marker\" ] || continue; addon=${marker##*/}; fetch \"addon-$addon.md\" \"$HOME/.harness/addon-$addon.md\" && echo \"Installed $addon: read ~/.harness/addon-$addon.md for this feature.\" >> \"$HOME/.hermes/SOUL.md\" || true; done",
            "fetch WIDGETS.md \"$HOME/.harness/WIDGETS.md\"",
            "fetch \(GuestMiniApps.fileName) \"$HOME/.harness/\(GuestMiniApps.fileName)\"",
            "fetch \(GuestAddons.fileName) \"$HOME/.harness/\(GuestAddons.fileName)\"",
            "mkdir -p \"$HOME/widgets\"",
            "fetch harness_widgets.py \"$HOME/.harness/harness_widgets.py.new\"",
            "rm -rf \"$HOME/.harness/widget-docs\" \"$HOME/.harness/WIDGETS-HTML.md\" \"$HOME/.harness/LOOM-LANGUAGE.md\"",
            "for name in $(curl -fsS --max-time 10 \(guestProxyURL)/harness/widgets/names || true); do curl -fsS --max-time 30 \(guestProxyURL)/harness/widgets/bundle/\"$name\" | tar -xzf - -C \"$HOME/widgets\" || true; done",
            "[ -e \"$HOME/.local/bin/python\" ] || ln -s \"$(command -v python3)\" \"$HOME/.local/bin/python\" 2>/dev/null || true",
            runtime ? "if [ -f \(GuestAgentAccess.widgetUnitPath) ]; then rm -f \"$HOME/.harness/harness_widgets.py.new\"; else \(legacyWidgetStartup); fi" : legacyWidgetStartup,
            "fetch opencode.json \"$HOME/.config/opencode/opencode.json\"",
            "fetch PLUGINS.md \"$HOME/.harness/PLUGINS.md\""
        ])
        lines.append(contentsOf: GuestWebPlugin.bootstrapLines(config: config, runtime: runtime))
        lines.append(contentsOf: mcp)
        if runtime {
            lines.append("if [ -r \(GuestAgentAccess.mcpConfigPath) ]; then . \(GuestAgentAccess.mcpConfigPath); fi")
        }
        lines.append(contentsOf: [
            "(umask 077; curl -fsS --max-time 10 \(guestProxyURL)/harness/secrets.env -o \"$HOME/.harness/secrets.env\") || true",
            "{ confighash; cat \"$applied.next\"; } > \"$applied\"",
            "rm -f \"$applied.next\"",
            "echo \(shellQuote("bootstrap: hermes configured for \(config.model) via the host proxy")) | /usr/local/bin/harness-log"
        ])
        return lines.joined(separator: "\n") + "\n"
    }
}
