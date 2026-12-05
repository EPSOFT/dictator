enum GuestAgentAccess {
    static let directory = "/opt/harness-agent-access"
    static let mcpPath = directory + "/harness_mcp.py"
    static let mcpConfigPath = directory + "/configure-mcp"
    static let widgetPath = directory + "/harness_widgets.py"
    static let handlerPath = directory + "/run-handler"
    static let widgetUnitPath = "/etc/systemd/system/harness-widgets.service"
    static let gatewayUnitPath = "/etc/systemd/system/hermes-gateway.service.d/harness-agent-access.conf"
    static let protectionLibrary = directory + "/gateway-protection.so"
    static let widgetUnitDirectory = widgetUnitPath + ".d"
    static let desktopDropIn = "/etc/systemd/system/hermes-gateway.service.d/50-harness-desktop.conf"
    static let mirrorDesktop = """
    if [ -f \(desktopDropIn) ]; then
        install -D -m 644 \(desktopDropIn) \(widgetUnitDirectory)/50-harness-desktop.conf
    else
        rm -f \(widgetUnitDirectory)/50-harness-desktop.conf
    fi
    """

    static var mcpConfiguration: String {
        return ToolCatalog.services.flatMap { service in
            let arguments = ["-I", mcpPath, service.id] + service.serverArguments
            let list = "[" + arguments.map { "\"\($0)\"" }.joined(separator: ", ") + "]"
            return [
                "hermes config set mcp_servers.\(service.id).args \(GuestScripts.shellQuote(list))",
                "hermes config set mcp_servers.\(service.id).env.LD_PRELOAD \(protectionLibrary)",
                "hermes config set mcp_servers.\(service.id).env.HARNESS_MCP_STDIO protected"
            ]
        }.joined(separator: "\n")
    }

    static let listener = #"""
import socket
import socketserver
import threading

PORT = \#(GuestScripts.agentPort)
HOST_CID = 2

\#(CallerBridge.socketRelay)


class HostRequest(socketserver.BaseRequestHandler):
    def handle(self):
        with socket.create_connection(("127.0.0.1", PORT), timeout=5) as upstream:
            upstream.settimeout(None)
            relay(self.request, upstream)


class HostListener(socketserver.ThreadingTCPServer):
    address_family = getattr(socket, "AF_VSOCK", None)
    daemon_threads = True

    def verify_request(self, request, peer):
        return peer[0] == HOST_CID


if __name__ == "__main__":
    with HostListener((socket.VMADDR_CID_ANY, PORT), HostRequest) as listener:
        listener.serve_forever()
"""#

    static let firewall = """
    add table inet harness_agent_api
    flush table inet harness_agent_api
    table inet harness_agent_api {
        chain local_clients {
            type filter hook output priority 0; policy accept;
            oifname "lo" tcp dport \(GuestScripts.agentPort) meta skuid 0 accept
            oifname "lo" tcp dport \(GuestScripts.agentPort) reject with tcp reset
        }
        chain external_clients {
            type filter hook input priority 0; policy accept;
            iifname != "lo" tcp dport \(GuestScripts.agentPort) reject with tcp reset
        }
    }
    """

    static let gatewayProtection = #"""
#include <stdio.h>
#include <stdlib.h>
#include <sys/prctl.h>
#include <unistd.h>

__attribute__((constructor)) static void protect_process(void) {
    const char *gateway_pid = getenv("HARNESS_GATEWAY_PID");
    int is_gateway = gateway_pid && strtol(gateway_pid, NULL, 10) == getpid();
    if (is_gateway || !gateway_pid || getenv("HARNESS_MCP_STDIO")) {
        if (prctl(PR_SET_DUMPABLE, 0L, 0L, 0L, 0L) != 0)
            perror("PR_SET_DUMPABLE");
    }
    if (!is_gateway) {
        unsetenv("LD_PRELOAD");
        unsetenv("HARNESS_GATEWAY_PID");
        unsetenv("HARNESS_MCP_STDIO");
    }
}
"""#

    static let bootScript = """
    install_agent_access() {
        systemctl disable --now ssh.service ssh.socket >/dev/null 2>&1 || true
        systemctl mask --now ssh.service ssh.socket >/dev/null || return 1
        install -d -m 755 \(directory) /etc/systemd/system/harness-agent-listener.service.d /etc/systemd/system/hermes-gateway.service.d || return 1
        cat > \(directory)/gateway-protection.c <<'HARNESS_GATEWAY_PROTECTION' || return 1
    \(gatewayProtection)
    HARNESS_GATEWAY_PROTECTION
        cc -shared -fPIC -o \(protectionLibrary).new \(directory)/gateway-protection.c && mv -f \(protectionLibrary).new \(protectionLibrary) || return 1
        cat > \(directory)/gateway <<'HARNESS_GATEWAY_LAUNCHER' || return 1
    #!/bin/sh
    export HARNESS_GATEWAY_PID=$$
    export LD_PRELOAD=\(protectionLibrary)
    exec /home/hermes/.local/bin/hermes gateway run --replace
    HARNESS_GATEWAY_LAUNCHER
        chmod 755 \(directory)/gateway || return 1
        cat > \(directory)/api.nft <<'HARNESS_AGENT_FIREWALL' || return 1
    \(firewall)
    HARNESS_AGENT_FIREWALL
        cat > \(directory)/listener.py <<'HARNESS_AGENT_LISTENER' || return 1
    \(listener)
    HARNESS_AGENT_LISTENER
        cat > \(mcpPath) <<'HARNESS_MCP_HELPER' || return 1
    \(GuestFiles.harnessMCP)
    HARNESS_MCP_HELPER
        cat > \(mcpConfigPath) <<'HARNESS_MCP_CONFIG' || return 1
    \(mcpConfiguration)
    HARNESS_MCP_CONFIG
        cat > \(widgetPath) <<'HARNESS_WIDGET_HELPER' || return 1
    \(GuestWidgets.server)
    HARNESS_WIDGET_HELPER
        cat > \(handlerPath) <<'HARNESS_WIDGET_HANDLER' || return 1
    \(GuestWidgets.handlerWrapper)
    HARNESS_WIDGET_HANDLER
        chown root:root \(handlerPath) && chmod 644 \(handlerPath) || return 1
        cat > /etc/systemd/system/harness-agent-listener.service.d/host-only.conf <<'HARNESS_AGENT_LISTENER_UNIT' || return 1
    [Service]
    ExecStart=
    ExecStart=/usr/bin/python3 -I -S \(directory)/listener.py
    HARNESS_AGENT_LISTENER_UNIT
        cat > \(widgetUnitPath) <<'HARNESS_WIDGET_UNIT' || return 1
    [Unit]
    Description=Dictator widget worker
    [Service]
    User=hermes
    \(GuestScripts.gatewayEnvironment.joined(separator: "\n"))
    WorkingDirectory=/home/hermes
    ExecStart=/usr/bin/python3 -I \(widgetPath)
    Restart=always
    RestartSec=2
    HARNESS_WIDGET_UNIT
        \(mirrorDesktop) || return 1
        pkill -u hermes -f '^python3 /home/hermes/\\.harness/harness_widgets\\.py$' || true
        /usr/sbin/nft -f \(directory)/api.nft && systemctl daemon-reload && systemctl try-restart harness-widgets.service && systemctl restart --no-block harness-agent-listener.service
    }
    mkdir -p /etc/systemd/system/hermes-gateway.service.d
    cat > \(gatewayUnitPath) <<'HARNESS_GATEWAY_UNIT'
    [Service]
    ExecStartPre=+/usr/sbin/nft -f \(directory)/api.nft
    ExecStartPre=+/usr/bin/systemctl start --no-block harness-widgets.service
    ExecStart=
    ExecStart=\(directory)/gateway
    HARNESS_GATEWAY_UNIT
    if ! install_agent_access; then
        echo "gateway: couldn't install host-only agent API access" | /usr/local/bin/harness-log
        systemctl daemon-reload
        systemctl stop --no-block hermes-gateway.service
        exit 1
    fi

    """
}
