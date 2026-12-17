#!/bin/bash
set -euo pipefail
source "$(cd "$(dirname "$0")" && pwd)/lib/split-cli.sh"

snapshot="$(cli_status)"
[ "$(state_value active "$snapshot")" = 1 ] || fail "双网分流未开启"
append_usb_routes "$@"
cli_action reroute
