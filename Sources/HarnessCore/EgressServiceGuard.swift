import Foundation

extension EgressGuest {
    public static let guardedLoopbackPorts: [UInt32] = [HarnessPlugins.memoryPort, 5432]
    public static let networkedSystemUsers = ["hermes", "_apt", "systemd-network", "systemd-timesync", "systemd-resolve", "_chrony", "chrony", "ntp"]
    public static let serviceTable = "harness_services"
    public static let serviceRulesPath = "/opt/harness-service-guard/rules.nft"
    public static let serviceGuardPath = "/usr/local/bin/harness-service-guard"

    public static var serviceRules: String {
        let ports = guardedLoopbackPorts.map(String.init).joined(separator: ", ")
        return """
        table inet \(serviceTable) {
            chain protect_loopback {
                type filter hook output priority 0; policy accept;
                meta skuid "hermes" ip daddr 127.0.0.0/8 tcp dport { \(ports) } reject
                meta skuid "hermes" ip6 daddr ::1 tcp dport { \(ports) } reject
            }
            chain deny_direct {
                type filter hook output priority 0; policy accept;
            }
        }
        """
    }

    public static func denyDirectRules(userIDs: [Int]) -> [String] {
        guard !userIDs.isEmpty else {
            return []
        }
        let ids = userIDs.sorted().map(String.init).joined(separator: ", ")
        return [
            "meta skuid { \(ids) } ip daddr != 127.0.0.0/8 reject",
            "meta skuid { \(ids) } meta nfproto ipv6 ip6 daddr != ::1 reject"
        ]
    }

    public static var serviceGuardScript: String {
        let ports = guardedLoopbackPorts.map(String.init)
        let allowed = " " + networkedSystemUsers.joined(separator: " ") + " "
        return """
        #!/bin/bash
        denied=$(getent passwd | awk -F: -v allowed=\(GuestScripts.shellQuote(allowed)) '$3 > 0 && index(allowed, " " $1 " ") == 0 { print $3 }' | sort -un | paste -sd, -)
        say() { echo "egress: $1" | /usr/local/bin/harness-log; }
        if command -v nft >/dev/null 2>&1; then
        nft delete table inet \(serviceTable) >/dev/null 2>&1 || true
        if nft -f \(serviceRulesPath); then
        if [ -n "$denied" ]; then
        if nft add rule inet \(serviceTable) deny_direct meta skuid { $denied } ip daddr != 127.0.0.0/8 reject && nft add rule inet \(serviceTable) deny_direct meta skuid { $denied } meta nfproto ipv6 ip6 daddr != ::1 reject; then
        say "the VM's own services can't reach the internet directly, and the agent can't reach deep memory or its database"
        else
        say "the firewall rules for the VM's own services didn't load completely"
        fi
        else
        say "the agent can't reach deep memory or its database"
        fi
        exit 0
        fi
        fi
        if command -v iptables >/dev/null 2>&1; then
        iptables -C OUTPUT -m owner --uid-owner hermes -d 127.0.0.0/8 -p tcp -m multiport --dports \(ports.joined(separator: ",")) -j REJECT >/dev/null 2>&1 || iptables -I OUTPUT -m owner --uid-owner hermes -d 127.0.0.0/8 -p tcp -m multiport --dports \(ports.joined(separator: ",")) -j REJECT >/dev/null 2>&1 && { say "the agent can't reach deep memory or its database"; exit 0; }
        fi
        systemctl stop harness-hindsight.service harness-hindsight-listener.service >/dev/null 2>&1 || true
        say "no firewall is available, so deep memory is stopped"
        """
    }

    public static var serviceBootScript: String {
        return """
        mkdir -p /opt/harness-service-guard /etc/modprobe.d
        echo "install vsock_loopback /bin/false" > /etc/modprobe.d/harness-no-vsock-loopback.conf
        rmmod vsock_loopback >/dev/null 2>&1 || true
        cat > \(serviceRulesPath) <<'HARNESS_SERVICE_RULES'
        \(serviceRules)
        HARNESS_SERVICE_RULES
        cat > \(serviceGuardPath).new <<'HARNESS_SERVICE_GUARD'
        \(serviceGuardScript)
        HARNESS_SERVICE_GUARD
        chmod 755 \(serviceGuardPath).new
        mv -f \(serviceGuardPath).new \(serviceGuardPath)
        \(serviceGuardPath)

        """
    }
}
