#!/bin/bash
set -euo pipefail
install -d -m 755 /opt/dictator
tar -xJOf payload.tar.xz home/hermes/.opencode/bin/opencode > /opt/dictator/opencode.new
chmod 755 /opt/dictator/opencode.new
mv -f /opt/dictator/opencode.new /opt/dictator/opencode
ln -sfnT /opt/dictator/opencode /usr/local/bin/opencode
runuser -u hermes -- mkdir -p /home/hermes/.opencode/bin
runuser -u hermes -- ln -sfnT /opt/dictator/opencode /home/hermes/.opencode/bin/opencode
