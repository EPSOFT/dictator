import Foundation

extension GoldenGuest {
    static var prepareToolDefaults: String {
        let commands = GuestScripts.bootstrap(config: .default, agentAPIKey: "").split(separator: "\n").filter {
            $0.hasPrefix("hermes config set mcp_servers.")
        }
        let services = ToolCatalog.services.map(\.id).joined(separator: " ")
        return """
        install -d -m 700 -o hermes -g hermes /run/golden-tools
        runuser -u hermes -- bash <<'TOOLS'
        set -eu
        cd "$HOME"
        hermes() {
          "$HOME/.local/bin/hermes" "$@" >/dev/null
          printf '%q ' "$@" >> /run/golden-tools/applied
          printf '\\n' >> /run/golden-tools/applied
        }
        \(commands.joined(separator: "\n"))
        TOOLS
        install -d /usr/share/dictator
        python3 - \(services) <<'PY'
        import sys, yaml
        with open('/home/hermes/.hermes/config.yaml') as file:
            servers = yaml.safe_load(file)['mcp_servers']
        fields = ('command', 'args', 'timeout', 'supports_parallel_tool_calls')
        builtins = {name: {key: servers[name][key] for key in fields} for name in sys.argv[1:]}
        with open('/usr/share/dictator/tools.yaml', 'w') as file:
            yaml.safe_dump({'mcp_servers': builtins}, file)
        PY
        { sha256sum /usr/share/dictator/tools.yaml | cut -c1-64
          cat /run/golden-tools/applied
        } > /usr/share/dictator/tools.applied
        """
    }

    static let installToolDefaults = """
    install -d -m 700 -o hermes -g hermes /home/hermes/.harness
    install -m 600 -o hermes -g hermes /usr/share/dictator/tools.yaml /home/hermes/.hermes/config.yaml
    install -m 600 -o hermes -g hermes /usr/share/dictator/tools.applied /home/hermes/.harness/configured
    """
}
