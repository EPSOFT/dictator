#!/bin/bash
set -euo pipefail
test "$(runuser -u hermes -- env OPENCODE_DISABLE_AUTOUPDATE=1 OPENCODE_DISABLE_MODELS_FETCH=1 /usr/local/bin/opencode --version)" = 1.19.6
