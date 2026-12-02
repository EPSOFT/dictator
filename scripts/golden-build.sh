#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
[ "$#" = 2 ] || { echo "usage: $0 DICTATOR_BUILD OUTPUT_DIRECTORY" >&2; exit 2; }
: "${AGENT_HARNESS_HOME:?Set a dedicated builder home}"
swift build -c debug --product agent-harness
bin=$(swift build -c debug --show-bin-path)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp "$bin/agent-harness" "$work/"
cp -R "$bin"/*.bundle "$work/"
codesign --force --sign - --entitlements AgentHarness.entitlements "$work/agent-harness"
python3 -B scripts/golden-layers.py "$1" "$2" "$work/agent-harness"
