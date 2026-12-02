set -euo pipefail
mkdir -p /run/systemd/network
printf '[Match]\nName=en* eth*\n[Network]\nDHCP=ipv4\n' > /run/systemd/network/05-golden.network
networkctl reload
for iface in /sys/class/net/*; do [ "${iface##*/}" = lo ] || networkctl reconfigure "${iface##*/}"; done
for attempt in $(seq 1 60); do getent hosts snapshot.debian.org >/dev/null && break; sleep 1; done
bash apt-snapshot
apt-get -o APT::Update::Error-Mode=any update
debs="$payload/var/cache/dictator/$layer"
mkdir -p "$debs/partial"
apt-get -o Dir::Cache::archives="$debs" --download-only --no-install-recommends install -y "$@"
rm -rf "$debs/partial" "$debs/lock"
