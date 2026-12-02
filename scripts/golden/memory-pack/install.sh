#!/bin/bash
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
tar -xJf payload.tar.xz -C /
flock /run/harness-apt.lock dpkg --skip-same-version --install /var/cache/dictator/memory-pack/*.deb
rm -rf /var/cache/dictator/memory-pack
id hindsight >/dev/null 2>&1 || useradd --system --home-dir /var/lib/harness-hindsight --shell /usr/sbin/nologin hindsight
install -d -m 755 -o hindsight -g hindsight /var/log/harness-hindsight /var/lib/harness-hindsight
systemctl enable --now postgresql
umask 077
secret=/etc/harness-hindsight/db-password
if [ ! -s "$secret" ]; then openssl rand -hex 24 > "$secret.new"; mv "$secret.new" "$secret"; fi
password=$(cat "$secret")
runuser -u postgres -- psql -v ON_ERROR_STOP=1 -q -v pw="$password" <<'SQL'
SELECT 'CREATE ROLE hindsight LOGIN' WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'hindsight') \gexec
ALTER ROLE hindsight PASSWORD :'pw';
SELECT 'CREATE DATABASE hindsight OWNER hindsight' WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = 'hindsight') \gexec
SQL
runuser -u postgres -- psql -v ON_ERROR_STOP=1 -d hindsight -c 'CREATE EXTENSION IF NOT EXISTS vector'
{ printf 'HINDSIGHT_API_DATABASE_URL=postgresql://hindsight:%s@127.0.0.1:5432/hindsight\n' "$password"; cat /etc/harness-hindsight/defaults; } > /etc/harness-hindsight/env.new
chown root:hindsight /etc/harness-hindsight/env.new
chmod 640 /etc/harness-hindsight/env.new
mv -f /etc/harness-hindsight/env.new /etc/harness-hindsight/env
systemctl daemon-reload
systemctl enable --now harness-hindsight.service harness-hindsight-listener.service
