#!/bin/bash
set -euo pipefail
source "$(cd "$(dirname "$0")" && pwd)/lib/split-cli.sh"

snapshot="$(cli_status)"
[ "$(state_value health "$snapshot")" = idle ] || fail "双网分流已经开启"
append_usb_routes "$@"
snapshot="$(cli_action start)"
session="$(state_value session "$snapshot")"
[[ "$session" =~ ^[a-fA-F0-9-]{36}$ ]] || fail "未取得会话 ID"

cleanup() {
  cli_action stop-session "$session" || echo "无法停止 NetFork 会话 $session" >&2
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

printf '%s\n' "$snapshot"
echo "按 Ctrl+C 或关闭窗口停止本次分流。"
while sleep 2; do
  snapshot="$(cli_status)"
  [ "$(state_value session "$snapshot")" = "$session" ] || break
  if [[ "$(state_value primary_port "$snapshot")" = usb ||
        "$(state_value proxy_port "$snapshot")" = usb ]] &&
     [ "$(state_value usb_ready "$snapshot")" != 1 ]; then
    echo "检测到 USB 网络已断开。"
    break
  fi
done
