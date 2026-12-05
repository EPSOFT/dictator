import Foundation

extension EgressGuest {
    public static let guardedLoopbackPorts: [UInt32] = [HarnessPlugins.memoryPort, 5432]
    public static let networkedSystemUsers = ["hermes", "_apt", "systemd-network", "systemd-timesync", "systemd-resolve", "_chrony", "chrony", "ntp"]
    public static let memoryServiceUsers = ["hindsight", "postgres"]
    public static let memoryServiceUnits = ["harness-hindsight-listener.service", "harness-hindsight.service", "postgresql.service", "postgresql@*.service"]
    public static let serviceTable = "harness_services"
    public static let serviceGuardPath = "/usr/local/bin/harness-service-guard"
    public static let serviceGuardUnit = "harness-service-guard.service"
    public static let serviceGuardWorkFolder = "/run/harness-service-guard"
    public static let serviceGuardedUnits = ["harness-hindsight.service", "postgresql.service", "postgresql@.service"]
    public static let serviceGuardDropIn = "harness-service-guard.conf"
    public static let iptablesLoopbackChain = "HARNESS_SVC_LOOPBACK"
    public static let iptablesDirectChain = "HARNESS_SVC_DIRECT"
    public static let serviceApplyCommand = "systemctl start \(serviceGuardUnit)"

    public static var serviceGuardUnitText: String {
        return """
        [Unit]
        Description=Dictator firewall for the VM's own services
        DefaultDependencies=no
        After=local-fs.target
        Wants=network-pre.target
        Before=network-pre.target shutdown.target
        Conflicts=shutdown.target

        [Service]
        Type=oneshot
        ExecStart=\(serviceGuardPath)

        [Install]
        WantedBy=multi-user.target
        """
    }

    public static var serviceGuardDropInText: String {
        return """
        [Unit]
        Requires=\(serviceGuardUnit)
        After=\(serviceGuardUnit)
        """
    }

    public static var serviceGuardScript: String {
        let ports = guardedLoopbackPorts.map(String.init)
        let portSet = ports.joined(separator: ", ")
        let portList = ports.joined(separator: ",")
        let networked = networkedSystemUsers.joined(separator: " ")
        let memoryUsers = memoryServiceUsers.joined(separator: " ")
        let memoryUnits = memoryServiceUnits.map { GuestScripts.shellQuote($0) }.joined(separator: " ")
        let loopbackChain = iptablesLoopbackChain
        let directChain = iptablesDirectChain
        return """
        #!/bin/bash
        say() { echo "egress: $1" | /usr/local/bin/harness-log; }
        collect() { { echo 0; for name in "$@"; do id -u "$name" 2>/dev/null; done; } | sort -un | paste -sd, -; }
        stop_memory() { systemctl --no-block stop \(memoryUnits) >/dev/null 2>&1 || true; }
        allowed=$(collect \(networked))
        protected=""
        for name in \(memoryUsers); do
        if id -u "$name" >/dev/null 2>&1; then protected=$(collect \(memoryUsers)); fi
        done
        work=$(mktemp -d \(serviceGuardWorkFolder).XXXXXX) || { stop_memory; say "the firewall rules for the VM's own services couldn't be prepared, so deep memory is stopped"; exit 1; }
        trap 'rm -rf "$work"' EXIT
        load_nft() {
        command -v nft >/dev/null 2>&1 || return 1
        {
        cat <<HARNESS_RULES_HEAD
        table inet \(serviceTable)
        delete table inet \(serviceTable)
        table inet \(serviceTable) {
        chain protect_loopback {
        type filter hook output priority 0; policy accept;
        HARNESS_RULES_HEAD
        if [ -n "$protected" ]; then
        cat <<HARNESS_RULES_LOOPBACK
        meta skuid != { $protected } ip daddr 127.0.0.0/8 tcp dport { \(portSet) } reject
        meta skuid != { $protected } ip6 daddr ::1 tcp dport { \(portSet) } reject
        meta skuid != { $protected } tcp sport { \(portSet) } reject
        HARNESS_RULES_LOOPBACK
        fi
        cat <<HARNESS_RULES_TAIL
        }
        chain deny_direct {
        type filter hook output priority 0; policy accept;
        meta skuid != { $allowed } ip daddr != 127.0.0.0/8 reject
        meta skuid != { $allowed } meta nfproto ipv6 ip6 daddr != ::1 reject
        }
        }
        HARNESS_RULES_TAIL
        } > "$work/rules.nft" || return 1
        nft -f "$work/rules.nft"
        }
        load_iptables() {
        command -v iptables-restore >/dev/null 2>&1 && command -v ip6tables-restore >/dev/null 2>&1 && command -v iptables >/dev/null 2>&1 && command -v ip6tables >/dev/null 2>&1 || return 1
        {
        echo '*filter'
        echo ':\(loopbackChain) - [0:0]'
        echo ':\(directChain) - [0:0]'
        if [ -n "$protected" ]; then
        for uid in ${protected//,/ }; do echo "-A \(loopbackChain) -m owner --uid-owner $uid -j RETURN"; done
        echo '-A \(loopbackChain) -d 127.0.0.0/8 -p tcp -m multiport --dports \(portList) -m owner --socket-exists -j REJECT'
        echo '-A \(loopbackChain) -p tcp -m multiport --sports \(portList) -m owner --socket-exists -j REJECT'
        fi
        echo '-A \(directChain) -d 127.0.0.0/8 -j RETURN'
        for uid in ${allowed//,/ }; do echo "-A \(directChain) -m owner --uid-owner $uid -j RETURN"; done
        echo '-A \(directChain) -m owner --socket-exists -j REJECT'
        echo COMMIT
        } > "$work/rules.v4" || return 1
        sed 's#127.0.0.0/8#::1#' "$work/rules.v4" > "$work/rules.v6" || return 1
        iptables-restore --noflush < "$work/rules.v4" || return 1
        ip6tables-restore --noflush < "$work/rules.v6" || return 1
        for chain in \(loopbackChain) \(directChain); do
        iptables -C OUTPUT -j "$chain" >/dev/null 2>&1 || iptables -I OUTPUT 1 -j "$chain" || return 1
        ip6tables -C OUTPUT -j "$chain" >/dev/null 2>&1 || ip6tables -I OUTPUT 1 -j "$chain" || return 1
        done
        }
        if load_nft; then
        say "the VM's own services can't reach the internet directly, and the agent can't reach deep memory or its database"
        elif load_iptables; then
        say "the VM's own services can't reach the internet directly, and the agent can't reach deep memory or its database (iptables)"
        else
        stop_memory
        say "the firewall rules for the VM's own services didn't load, so deep memory is stopped"
        exit 1
        fi
        exit 0
        """
    }

    public static var serviceInstallScript: String {
        let dropIns = serviceGuardedUnits.map { "/etc/systemd/system/\($0).d" }
        return """
        mkdir -p /etc/modprobe.d \(dropIns.joined(separator: " "))
        echo "install vsock_loopback /bin/false" > /etc/modprobe.d/harness-no-vsock-loopback.conf
        rmmod vsock_loopback >/dev/null 2>&1 || true
        cat > \(serviceGuardPath).new <<'HARNESS_SERVICE_GUARD'
        \(serviceGuardScript)
        HARNESS_SERVICE_GUARD
        chmod 755 \(serviceGuardPath).new
        mv -f \(serviceGuardPath).new \(serviceGuardPath)
        cat > /etc/systemd/system/\(serviceGuardUnit) <<'HARNESS_SERVICE_GUARD_UNIT'
        \(serviceGuardUnitText)
        HARNESS_SERVICE_GUARD_UNIT
        for dropin in \(dropIns.joined(separator: " ")); do
        cat > "$dropin/\(serviceGuardDropIn)" <<'HARNESS_SERVICE_GUARD_DROPIN'
        \(serviceGuardDropInText)
        HARNESS_SERVICE_GUARD_DROPIN
        done
        systemctl daemon-reload
        systemctl enable \(serviceGuardUnit) >/dev/null 2>&1 || true

        """
    }

    public static var serviceBootScript: String {
        return serviceInstallScript + "\(serviceApplyCommand) >/dev/null 2>&1 || true\n"
    }
}
