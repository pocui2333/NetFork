#!/bin/bash
# 代理不可用时，禁止直连名单中的目标。
set -euo pipefail
source "$(cd "$(dirname "$0")" && pwd)/lib/netguard.sh"

readonly HOST="${1:-}"
readonly PORT="${2:-22}"

if ! [[ "$HOST" =~ ^[a-zA-Z0-9_:][a-zA-Z0-9_.:%-]*$ && "$PORT" =~ ^[0-9]{1,5}$ ]] ||
   (( 10#$PORT < 1 || 10#$PORT > 65535 )); then
  echo "ssh-proxy-cmd.sh: 主机名或端口无效" >&2
  exit 2
fi

if ng_is_local_host "$HOST" && ! ng_is_proxy_only "$HOST"; then
  exec nc "$HOST" "$PORT"
fi

route="$(ng_route_for "$HOST")" || exit 1
if [ "$route" = proxy ]; then
  exec nc -X 5 -x "$NG_SOCKS_HOST:$NG_SOCKS_PORT" "$HOST" "$PORT"
fi
exec nc "$HOST" "$PORT"
