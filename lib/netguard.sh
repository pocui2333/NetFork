# Git 和 SSH 共用的代理规则。
NG_SOCKS_HOST="127.0.0.1"
NG_SOCKS_PORT=8119

ng_load_proxy_config() {
  local conf="" line key value octet valid
  if [ -r "$HOME/Library/Application Support/NetFork/proxy.conf" ]; then
    conf="$HOME/Library/Application Support/NetFork/proxy.conf"
  elif [ -r "$HOME/Library/Application Support/MonoSplit/proxy.conf" ]; then
    conf="$HOME/Library/Application Support/MonoSplit/proxy.conf"
  else
    return 0
  fi
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%%#*}"
    [[ "$line" == *=* ]] || continue
    key="${line%%=*}"
    value="${line#*=}"
    key="${key#"${key%%[![:space:]]*}"}"
    key="${key%"${key##*[![:space:]]}"}"
    value="${value#"${value%%[![:space:]]*}"}"
    value="${value%"${value##*[![:space:]]}"}"
    case "$key" in
      socks_host)
        if [ "$value" = "localhost" ]; then
          NG_SOCKS_HOST="$value"
        elif [[ "$value" =~ ^(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})$ ]]; then
          valid=1
          for octet in "${BASH_REMATCH[@]:1}"; do
            (( octet <= 255 )) || { valid=0; break; }
          done
          (( valid )) && NG_SOCKS_HOST="$value"
        fi
        ;;
      socks_port)
        if [[ "$value" =~ ^[0-9]+$ ]] && (( 10#$value >= 1 && 10#$value <= 65535 )); then
          NG_SOCKS_PORT="$((10#$value))"
        fi
        ;;
    esac
  done < "$conf"
}

ng_load_proxy_config
readonly NG_SOCKS_HOST
readonly NG_SOCKS_PORT
if [ -e "$HOME/.config/netfork/proxy-only.txt" ]; then
  readonly NG_PROXY_ONLY_FILE="$HOME/.config/netfork/proxy-only.txt"
elif [ -e "$HOME/.config/monosplit/proxy-only.txt" ]; then
  readonly NG_PROXY_ONLY_FILE="$HOME/.config/monosplit/proxy-only.txt"
else
  readonly NG_PROXY_ONLY_FILE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/proxy-only.txt"
fi

ng_normalize_host() {
  local host="${1%.}"
  printf '%s' "$host" | LC_ALL=C tr 'A-Z' 'a-z'
}

ng_is_local_host() {
  local host octet
  host="$(ng_normalize_host "$1")"
  case "$host" in
    localhost|*.local) return 0 ;;
  esac
  [[ "$host" =~ ^(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})$ ]] || return 1
  for octet in "${BASH_REMATCH[@]:1}"; do
    (( octet <= 255 )) || return 1
  done
  case "$host" in
    127.*|192.168.*|10.*|172.1[6-9].*|172.2[0-9].*|172.3[0-1].*) return 0 ;;
  esac
  return 1
}

ng_proxy_online() {
  nc -z -G 1 -w 1 "$NG_SOCKS_HOST" "$NG_SOCKS_PORT" >/dev/null 2>&1
}

ng_is_proxy_only() {
  local host pattern
  host="$(ng_normalize_host "$1")"
  [ -r "$NG_PROXY_ONLY_FILE" ] || return 0
  while IFS= read -r pattern || [ -n "$pattern" ]; do
    pattern="${pattern%%#*}"
    pattern="${pattern#"${pattern%%[![:space:]]*}"}"
    pattern="${pattern%"${pattern##*[![:space:]]}"}"
    pattern="$(ng_normalize_host "$pattern")"
    [[ "$pattern" =~ ^[a-z0-9.*-]+$ ]] || continue
    case "$host" in
      $pattern) return 0 ;;
    esac
  done < "$NG_PROXY_ONLY_FILE"
  return 1
}

ng_route_for() {
  local host="$1"
  if ng_proxy_online; then
    echo proxy
  elif ng_is_proxy_only "$host"; then
    echo "已拦截对 $host 的直连请求。代理不可用（$NG_SOCKS_HOST:$NG_SOCKS_PORT）。" >&2
    return 1
  else
    echo direct
  fi
}
