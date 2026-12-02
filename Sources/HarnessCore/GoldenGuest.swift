import Foundation

enum GoldenGuest {
    static let complete = "GOLDEN_OK"

    static func task(_ body: String) -> String {
        """
        #!/bin/bash
        set -Eeuo pipefail
        report() { printf '%s\\n' "$*" | /usr/local/bin/harness-log; }
        trap 'report "GOLDEN_FAILED at line $LINENO"; sync; systemctl --no-block poweroff; exit 1' ERR
        \(body)
        sync
        report "\(complete)"
        systemctl --no-block poweroff
        """
    }

    static var seal: String {
        task("""
        test "$(git -C /home/hermes/.hermes/hermes-agent -c safe.directory=/home/hermes/.hermes/hermes-agent rev-parse HEAD)" = \(GoldenBuilder.commit)
        test -x /usr/local/bin/uv
        test ! -e /home/hermes/.opencode/bin/opencode
        checkout=/home/hermes/.hermes/hermes-agent
        runuser -u hermes -- git -C "$checkout" config uploadpack.allowFilter true
        runuser -u hermes -- git clone --quiet --depth 1 --filter=blob:none --branch v0.23.6 --no-checkout "file://$checkout" /tmp/golden-source
        cp -p "$checkout/.git/index" /tmp/golden-source/.git/index
        rm -rf "$checkout/.git"
        mv /tmp/golden-source/.git "$checkout/.git"
        runuser -u hermes -- git -C "$checkout" remote set-url origin https://github.com/NousResearch/hermes-agent.git
        runuser -u hermes -- git -C "$checkout" config remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*'
        find "$checkout" -name node_modules -type d -prune -exec rm -rf -- {} +
        find /home/hermes -type d -name __pycache__ -prune -exec rm -rf -- {} +
        \(prepareToolDefaults)
        rm -rf /home/hermes/.hermes/tools/{ffmpeg,node,npm,pnpm,ripgrep}-*-linux-arm64
        test -x /home/hermes/.hermes/tools/python-*/bin/python3
        runuser -u hermes -- /home/hermes/.local/bin/hermes --version
        systemctl disable hermes-gateway harness-agent-listener harness-journal
        mv -f /etc/apt/sources.list.d/debian.sources.original /etc/apt/sources.list.d/debian.sources
        rm -f /etc/ssh/ssh_host_* /etc/ssl/private/ssl-cert-snakeoil.key /etc/ssl/certs/ssl-cert-snakeoil.pem
        rm -rf /root/.{cache,config,ssh,local} /home/hermes/.{config,harness,ssh} /home/hermes/.local/{state,share/opencode}
        find /home/hermes/.hermes -mindepth 1 -maxdepth 1 ! -name hermes-agent ! -name installs ! -name tools -exec rm -rf -- {} +
        rm -rf /root/.git-credentials /home/hermes/.git-credentials
        rm -f /usr/local/bin/harness-provision
        rm -rf /home/hermes/.hermes/hermes-agent/.git/logs
        find /root /home -name '*_history' -delete
        find /root /home -name authorized_keys -delete
        rm -rf /home/hermes/.cache/{uv,pip} /tmp/* /var/tmp/*
        apt-get clean
        rm -rf /var/lib/apt/lists/* /var/cache/apt/*.bin /var/lib/systemd/timesync/clock /var/lib/dhcp/*
        mkdir -p /run/systemd/journald.conf.d
        printf '[Journal]\\nStorage=volatile\\n' > /run/systemd/journald.conf.d/golden.conf
        systemctl restart systemd-journald
        cloud-init clean --logs --seed --machine-id
        rm -rf /var/lib/cloud /var/log/journal/* /var/lib/systemd/credential.secret
        find /var/log -type f -exec truncate -s 0 {} +
        rm -f /var/log/wtmp
        systemctl stop systemd-random-seed.service
        rm -f /var/lib/systemd/random-seed
        test -x /home/hermes/.local/bin/hermes
        python3 - <<'PY'
        import errno, os
        path = '/.dictator-zero'
        try:
            with open(path, 'xb', buffering=0) as disk:
                block = bytes(8 << 20)
                while True:
                    disk.write(block)
        except OSError as error:
            if error.errno != errno.ENOSPC:
                raise
        finally:
            if os.path.exists(path):
                os.unlink(path)
        PY
        sync
        fstrim / || true
        """)
    }

    static func personalize(base: String) -> String {
        task("""
        printf '%s\\n' \(GuestScripts.shellQuote(base)) > /usr/share/dictator/golden-base
        hostnamectl set-hostname dictator-$(cut -c1-12 /etc/machine-id)
        ssh-keygen -A
        \(installToolDefaults)
        systemctl enable hermes-gateway harness-agent-listener harness-journal
        """)
    }
}
