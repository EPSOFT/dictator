#!/bin/bash
set -euo pipefail
for attempt in $(seq 1 90); do
  if curl -fsS --max-time 2 http://127.0.0.1:8888/health/ready >/dev/null; then
    runuser -u postgres -- psql -At -d hindsight -c "SELECT extname FROM pg_extension WHERE extname='vector'" | grep -qx vector
    exit 0
  fi
  sleep 2
done
exit 1
