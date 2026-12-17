#!/bin/bash
# 外部 Git SSH 连接必须经代理。
set -euo pipefail
source "$(cd "$(dirname "$0")" && pwd)/lib/netguard.sh"

target=""
expect_value=0
end_options=0
for argument in "$@"; do
  if (( expect_value )); then
    expect_value=0
    continue
  fi
  if (( ! end_options )) && [[ "$argument" == -- ]]; then
    end_options=1
  elif (( ! end_options )) && [[ "$argument" == -?* ]]; then
    options="${argument#-}"
    while [ -n "$options" ]; do
      option="${options:0:1}"
      options="${options:1}"
      case "$option" in
        Q|G|V) exec ssh "$@" ;;
        [BbcDEeFIiJLlmOopRSWw])
          [ -n "$options" ] || expect_value=1
          break ;;
      esac
    done
  else
    target="${argument##*@}"
    break
  fi
done
[ -n "$target" ] || { echo "git-ssh-proxy.sh: 缺少目标主机" >&2; exit 2; }

# 展开 SSH 别名后再判断是否允许直连。
if configuration="$(ssh -G "$@" 2>/dev/null)"; then
  effective_host="$(awk '$1 == "hostname" { print $2; exit }' <<< "$configuration")"
  if [ -n "$effective_host" ] && ng_is_local_host "$effective_host" && ! ng_is_proxy_only "$effective_host"; then
    exec ssh "$@"
  fi
fi

if ! ng_proxy_online; then
  echo "已拦截 Git 访问 $target 的请求。代理不可用（$NG_SOCKS_HOST:$NG_SOCKS_PORT）。" >&2
  exit 1
fi
exec ssh -o ProxyCommand="nc -X 5 -x $NG_SOCKS_HOST:$NG_SOCKS_PORT %h %p" -o ControlPath=none "$@"
