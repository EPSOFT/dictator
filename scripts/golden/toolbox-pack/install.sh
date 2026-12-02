#!/bin/bash
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
tar -xJf payload.tar.xz -C /
flock /run/harness-apt.lock dpkg --skip-same-version --install /var/cache/dictator/toolbox-pack/*.deb
rm -rf /var/cache/dictator/toolbox-pack
printf '[global]\nbreak-system-packages = true\n' > /etc/pip.conf
for tool in /opt/dictator/hermes-tools/*; do
  runuser -u hermes -- ln -sfnT "$tool" "/home/hermes/.hermes/tools/${tool##*/}"
done
