#!/bin/bash
set -euo pipefail

APP_PATH="${1:-/Applications/NeonBar.app}"

# Launch NeonBar with a completely scrubbed environment so it never inherits
# transient IDE/agent process-tree variables (e.g. ORCA_*, ANTIGRAVITY_*,
# AGY_CLI_DISABLE_AUTO_UPDATE) that could interfere with CLI updates or cause
# external session reapers to send SIGTERM to NeonBar later.
env -i \
    HOME="${HOME}" \
    USER="${USER:-$(id -un)}" \
    LOGNAME="${LOGNAME:-$(id -un)}" \
    PATH="/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    LANG="en_US.UTF-8" \
    TMPDIR="${TMPDIR:-/tmp}" \
    /usr/bin/open "${APP_PATH}"
