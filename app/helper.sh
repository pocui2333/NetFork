#!/bin/bash -p
# 降权后读取用户配置。
set -euo pipefail
export PATH="/usr/bin:/bin:/usr/sbin:/sbin"
export LC_ALL=C
unset ENV BASH_ENV CDPATH PERL5OPT PERL5LIB PERLLIB
umask 022

readonly RUN_DIR="/var/run/netfork"
readonly LOG_DIR="/var/log/netfork"
readonly STATE_FILE="$RUN_DIR/state"
readonly PENDING_FILE="$RUN_DIR/pending-routes"
readonly PID_FILE="$RUN_DIR/tetherkit.pid"
readonly LOG_FILE="$LOG_DIR/tetherkit.log"
readonly PF_TOKEN_FILE="$RUN_DIR/pf.token"
readonly PF_ANCHOR="com.apple/netfork"
readonly SYSTEM_HELPER="/usr/local/libexec/netfork-helper.sh"
readonly INSTALL_DIR="/usr/local/libexec/netfork"
readonly WIFI_FALLBACK=en0
readonly TETHER_IFACE=feth0
PROXY_DNS_PORT=1277

fail() {
  printf '%s\n' "$*" >&2
  exit 1
}

trim() {
  local value="$1"
  value="${value#"${value%%[![:space:]]*}"}"
  printf '%s' "${value%"${value##*[![:space:]]}"}"
}

is_ipv4() {
  [[ "$1" =~ ^(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})$ ]] || return 1
  local part
  for part in "${BASH_REMATCH[@]:1}"; do
    (( part <= 255 )) || return 1
  done
}

ipv4_number() {
  local a b c d
  IFS=. read -r a b c d <<< "$1"
  printf -v "$2" '%u' "$(( (a << 24) | (b << 16) | (c << 8) | d ))"
}

ipv4_string() {
  local n="$1"
  printf '%d.%d.%d.%d\n' "$((n >> 24))" "$((n >> 16 & 255))" "$((n >> 8 & 255))" "$((n & 255))"
}

# 保护当前网关、本机地址和直连网段。
route_range_allowed() {
  local address="$1" bits="$2" network start end other_size other_start
  ipv4_number "$address" start
  start=$(( start >> (32 - bits) << (32 - bits) ))
  end=$(( start + (1 << (32 - bits)) - 1 ))
  for network in 0.0.0.0/8 127.0.0.0/8 169.254.0.0/16 198.18.0.0/15 224.0.0.0/3 ${PROTECTED_NETWORKS[@]+"${PROTECTED_NETWORKS[@]}"}; do
    other_size=$(( 1 << (32 - ${network#*/}) ))
    ipv4_number "${network%/*}" other_start
    other_start=$(( other_start / other_size * other_size ))
    if (( start < other_start + other_size && other_start <= end )); then
      return 1
    fi
  done
}

is_cidr() {
  [[ "$1" =~ ^([0-9.]+)/(8|9|[12][0-9]|3[0-2])$ ]] || return 1
  local address="${BASH_REMATCH[1]}" bits="${BASH_REMATCH[2]}"
  is_ipv4 "$address" && route_range_allowed "$address" "$bits"
}

is_domain() {
  (( ${#1} <= 253 )) || return 1
  [[ "$1" =~ ^([a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)+[a-zA-Z]{2,63}$ ]]
}

is_interface() {
  [[ "$1" =~ ^[a-z]+[0-9]+$ ]]
}

# 拒绝符号链接及可被非授权用户替换的路径。
is_root_only() {
  local path="$1" ownership parent listing
  while [ "$path" != "/" ]; do
    [ -e "$path" ] && [ ! -L "$path" ] || return 1
    ownership="$(stat -f '%u %Lp' "$path")" || return 1
    [[ "$ownership" =~ ^0\ ([0-7]{1,4})$ ]] || return 1
    (( (8#${BASH_REMATCH[1]} & 022) == 0 )) || return 1
    listing="$(ls -lde "$path")" || return 1
    if awk 'NR > 1 && /allow/ { found=1 } END { exit !found }' <<< "$listing"; then
      return 1
    fi
    parent="${path%/*}"
    path="${parent:-/}"
  done
}

require_user() {
  [[ "$TARGET_USER" =~ ^[a-zA-Z_][a-zA-Z0-9_-]{0,31}$ ]] || fail "用户名不合法"
  [ -z "${SUDO_USER:-}" ] || [ "$TARGET_USER" = "$SUDO_USER" ] || fail "目标用户必须与 sudo 调用者一致"
  TARGET_UID="$(id -u "$TARGET_USER")" || fail "用户不存在"
  [ "$TARGET_UID" != 0 ] || fail "不能以 root 作为目标用户"
  if (( EUID != 0 )) && [ "$TARGET_UID" != "$EUID" ]; then
    fail "只能查询当前用户状态"
  fi
}

user_home() {
  dscl . -read "/Users/$TARGET_USER" NFSHomeDirectory | sed -n '1s/^NFSHomeDirectory: //p'
}

# 仅读取指定名称的普通文件，限制为 64 KiB、3 秒。
read_user_config() {
  local name="$1"
  sudo -n -u "$TARGET_USER" /usr/bin/env -i PATH="$PATH" /usr/bin/perl - "$USER_DIR" "$name" <<'PERL'
use strict;
use warnings;
use Fcntl qw(O_RDONLY O_NONBLOCK O_NOFOLLOW);
use Errno qw(ENOENT);
use File::Temp qw(tempfile);
alarm 3;
my ($dir, $name) = @ARGV;
my $path = "$dir/$name";
sub read_config {
    my ($path) = @_;
    if (!sysopen(my $file, $path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW)) {
        return undef if $! == ENOENT;
        die "Cannot open $path: $!\n";
    } else {
        die "Invalid configuration file: $path\n" unless -f $file && -s $file <= 65536;
        my $data = '';
        while (1) {
            my $count = sysread($file, my $chunk, 8192);
            die "Cannot read $path: $!\n" unless defined $count;
            last if !$count;
            $data .= $chunk;
            die "Configuration file is too large: $path\n" if length($data) > 65536;
        }
        return $data;
    }
}
my $data = read_config($path);
if (!defined($data) && $name eq 'usb-routes.txt') {
    $data = read_config("$dir/extra-ips.txt");
    if (defined $data) {
        my ($temp, $filename) = tempfile('.usb-routes.XXXXXXXX', DIR => $dir, UNLINK => 1);
        print {$temp} $data or die "Cannot write $filename: $!\n";
        close $temp or die "Cannot close $filename: $!\n";
        unless (link($filename, $path)) {
            $data = read_config($path);
            die "Cannot migrate legacy USB routes\n" unless defined $data;
        }
    }
}
print $data if defined $data;
PERL
}

read_policy() {
  local primary=wifi proxy=usb line key value
  while IFS= read -r line; do
    line="${line%%#*}"
    [[ "$line" == *=* ]] || continue
    key="$(trim "${line%%=*}")"
    value="$(trim "${line#*=}")"
    [[ "$value" = wifi || "$value" = usb ]] || continue
    case "$key" in
      primary_port) primary="$value" ;;
      proxy_port) proxy="$value" ;;
    esac
  done <<< "$1"
  printf '%s|%s\n' "$primary" "$proxy"
}

read_proxy_dns_port() {
  local port=1277 line key value
  while IFS= read -r line; do
    line="${line%%#*}"
    [[ "$line" == *=* ]] || continue
    key="$(trim "${line%%=*}")"
    value="$(trim "${line#*=}")"
    if [ "$key" = dns_port ] && [[ "$value" =~ ^[0-9]+$ ]] && (( 10#$value >= 0 && 10#$value <= 65535 )); then
      port="$((10#$value))"
    fi
  done <<< "$1"
  printf '%s\n' "$port"
}

read_route_list() {
  local line
  while IFS= read -r line; do
    line="$(trim "${line%%#*}")"
    if [ -n "$line" ]; then
      printf '%s\n' "$line" | tr 'A-Z' 'a-z'
    fi
  done <<< "$1"
}

prepare_runtime() {
  # 使用 /var 的真实路径，允许系统 daemon 组写入运行目录。
  [ ! -L "$RUN_DIR" ] && [ ! -L "$LOG_DIR" ] || fail "运行目录不安全"
  mkdir -m 0755 "$RUN_DIR" "$LOG_DIR" 2>/dev/null || true
  local path listing
  for path in "$RUN_DIR" "$LOG_DIR"; do
    [ -d "$path" ] && [ "$(stat -f '%u %Lp' "$path")" = "0 755" ] || fail "运行目录权限不正确: $path"
    listing="$(ls -lde "$path")" || fail "无法读取运行目录权限: $path"
    if awk 'NR > 1 && /allow/ { found=1 } END { exit !found }' <<< "$listing"; then
      fail "运行目录 ACL 不安全: $path"
    fi
  done
  for path in "$STATE_FILE" "$PENDING_FILE" "$PID_FILE" "$LOG_FILE" "$PF_TOKEN_FILE" "$RUN_DIR/lock.guard"; do
    [ ! -L "$path" ] && { [ ! -e "$path" ] || [ -f "$path" ]; } || fail "运行文件不安全: $path"
  done
}

acquire_lock() {
  # 父进程通过 fd 9 串行恢复目录锁，覆盖写入 PID 前异常退出的情况。
  exec 9>>"$RUN_DIR/lock.guard"
  /usr/bin/perl -MFcntl=:flock -e '
    alarm 15;
    flock(STDIN, LOCK_EX) or die "Cannot lock NetFork: $!\n";
  ' <&9 || fail "另一个分流操作正在执行"
  local path="$RUN_DIR/lock"
  if ! mkdir "$path" 2>/dev/null; then
    local pid=""
    [ ! -f "$path/pid" ] || read -r pid < "$path/pid" || true
    printf 'Recovering stale NetFork lock (PID %s)\n' "${pid:-unknown}" >&2
    # 清理中断时遗留的 DNS 结果和临时状态。
    rm -rf "$path"
    mkdir "$path"
  fi
  trap 'finish_command "$?"' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  trap 'exit 129' HUP
  printf '%s\n' "$$" > "$path/pid"
}

state_value() {
  local key="$1" snapshot="$2"
  awk -v key="$key=" 'index($0,key)==1 { print substr($0,length(key)+1); exit }' <<< "$snapshot"
}

read_state() {
  [ ! -f "$STATE_FILE" ] || cat "$STATE_FILE"
}

# 按硬件端口匹配设备，优先选择已启用的网络服务。
hardware_interface() {
  local ports="$1" name="$2"
  awk -v target="$name" '
    /^Hardware Port: / { port=substr($0,16) }
    /^Device: / && port==target { print $2; exit }
  ' <<< "$ports"
}

usb_candidate_interfaces() {
  local ports="$1" wifi_if="${2:-}"
  awk -v wifi="$wifi_if" '
    /^Hardware Port: / { port=substr($0,16); next }
    /^Device: / {
      dev=$2
      if (port != "" && dev ~ /^en[0-9]+$/ && dev != wifi && !seen[dev]) {
        lower=tolower(port)
        if (lower !~ /(^wi-fi$|^airport$|thunderbolt|bluetooth|firewire|bridge)/) {
          seen[dev]=1
          if (lower ~ /(alk|iphone|usb|rndis|cdc|ncm|ecm|modem|mobile|hotspot|tether|gadget|broadband|boardband|lan|ethernet)/) {
            p1[++n1]=dev
          } else {
            p2[++n2]=dev
          }
        }
      }
      port=""
    }
    /^$/ { port="" }
    END {
      for (i=1; i<=n1; i++) print p1[i]
      for (i=1; i<=n2; i++) print p2[i]
    }
  ' <<< "$ports"
}

discover_native_usb_interface() {
  local hardware="$1" wifi_if="${2:-}" candidate fallback=""
  while IFS= read -r candidate; do
    [ -n "$candidate" ] || continue
    if is_interface "$candidate" && ifconfig "$candidate" >/dev/null 2>&1; then
      if usable_link "$(interface_ipv4 "$candidate")" "$(interface_gateway "$candidate")"; then
        printf '%s\n' "$candidate"
        return 0
      fi
      [ -n "$fallback" ] || fallback="$candidate"
    fi
  done < <(usb_candidate_interfaces "$hardware" "$wifi_if")
  [ -n "$fallback" ] && printf '%s\n' "$fallback"
}

service_for_interface() {
  local services="$1" iface="$2"
  awk -v device="$iface" '
    /^\([0-9*]+\) / { enabled=($0 !~ /^\(\*\)/); service=substr($0,index($0,") ")+2) }
    enabled && $0 ~ ("Device: " device "\\)$") { print service; exit }
  ' <<< "$services"
}

interface_ipv4() {
  local address
  address="$(ipconfig getifaddr "$1" 2>/dev/null || true)"
  if [ -n "$address" ]; then printf '%s\n' "$address"
  else ifconfig "$1" inet 2>/dev/null | awk '$1=="inet" {print $2; exit}' || true; fi
}

interface_gateway() {
  local gateway
  gateway="$(ipconfig getoption "$1" router 2>/dev/null | awk 'NR==1 {print $1}' || true)"
  if is_ipv4 "$gateway"; then printf '%s\n' "$gateway"
  else routing_table | awk -v iface="$1" '$1=="default" && $4==iface {print $2; exit}' || true; fi
}

usable_link() {
  is_ipv4 "$1" && is_ipv4 "$2" && [[ "$1" != 169.254.* && "$1" != 0.* && "$2" != 0.* ]] && [ "$1" != "$2" ]
}

wait_for_dhcp() {
  local iface="$1" ip gw attempt
  ipconfig set "$iface" DHCP || return 1
  for (( attempt=0; attempt<15; attempt++ )); do
    ip="$(interface_ipv4 "$iface")"
    gw="$(interface_gateway "$iface")"
    if usable_link "$ip" "$gw"; then
      printf '%s|%s\n' "$ip" "$gw"
      return
    fi
    sleep 1
  done
  echo "$iface 获取 DHCP 地址超时" >&2
  return 1
}

# 同时核对用户、程序和启动时间，避免误停复用同一 PID 的进程。
tether_pid() {
  local pid started current
  [ -f "$PID_FILE" ] || return 1
  IFS='|' read -r pid started < "$PID_FILE" || return 1
  [[ "$pid" =~ ^[1-9][0-9]*$ ]] && [ -n "$started" ] || return 1
  [ "$(ps -ww -o uid= -p "$pid" | tr -d ' ')" = 0 ] || return 1
  if (( EUID == 0 )); then
    [ "$(ps -ww -o comm= -p "$pid")" = "$INSTALL_DIR/tetherkit-cli" ] || return 1
  else
    # 普通用户可能无法读取其他进程的参数。
    [ "$(trim "$(ps -o ucomm= -p "$pid")")" = tetherkit-cli ] || return 1
  fi
  current="$(ps -o lstart= -p "$pid")" || return 1
  [ "$started" = "$current" ] || return 1
  printf '%s\n' "$pid"
}

stop_tether() {
  local pid current attempt
  if pid="$(tether_pid)"; then
    kill -INT "$pid" 2>/dev/null || true
    for (( attempt=0; attempt<10; attempt++ )); do
      current="$(tether_pid)" || break
      [ "$current" = "$pid" ] || break
      sleep 0.25
    done
    if [ "$(tether_pid || true)" = "$pid" ]; then
      kill -KILL "$pid" 2>/dev/null || [ "$(tether_pid || true)" != "$pid" ] || return 1
    fi
  fi
  rm -f "$PID_FILE"
}

rndis_available() {
  local devices
  devices="$("$1" --list --lang zh 2>&1)" || return 1
  [[ "$devices" =~ Bus[[:space:]]+[0-9]+[[:space:]]+Device[[:space:]]+[0-9]+: ]]
}

start_tether() {
  local bin="$INSTALL_DIR/tetherkit-cli" pid started attempt
  is_root_only "$bin" && is_root_only "$INSTALL_DIR/libusb-1.0.0.dylib" || return 1
  if ! pid="$(tether_pid)"; then
    # 原生 USB 网卡断开时不启动安卓驱动，也不覆盖历史日志。
    rndis_available "$bin" || return 1
    : > "$LOG_FILE" || return 1
    "$bin" --lang zh </dev/null >>"$LOG_FILE" 2>&1 9>&- &
    pid=$!
    if ! started="$(ps -o lstart= -p "$pid")" || [ -z "$started" ]; then
      kill -TERM "$pid" 2>/dev/null || true
      return 1
    fi
    if ! printf '%s|%s\n' "$pid" "$started" > "$PID_FILE"; then
      kill -TERM "$pid" 2>/dev/null || true
      return 1
    fi
    STARTED_TETHER=1
    disown "$pid" 2>/dev/null || true
  fi
  for (( attempt=0; attempt<20; attempt++ )); do
    kill -0 "$pid" 2>/dev/null || break
    if tether_pid >/dev/null && ifconfig "$TETHER_IFACE" >/dev/null 2>&1; then return 0; fi
    sleep 0.5
  done
  printf '%s\n' "tetherkit-cli 未能创建 $TETHER_IFACE" >&2
  return 1
}

ensure_usb_ready() {
  local iface="$1" dhcp
  if [ -z "$iface" ]; then
    # 设备枚举可能晚于系统的网络变化通知。再读取一次硬件端口。
    local ports
    ports="$(networksetup -listallhardwareports 2>/dev/null || true)"
    iface="$(discover_native_usb_interface "$ports" "${WIFI_IF:-$WIFI_FALLBACK}" || true)"
    if [ -z "$iface" ]; then
      start_tether || return 1
      iface="$TETHER_IFACE"
    fi
  fi
  USB_IF="$iface"
  USB_IP="$(interface_ipv4 "$iface")"
  USB_GW="$(interface_gateway "$iface")"
  if ! usable_link "$USB_IP" "$USB_GW"; then
    # 原生网卡由 macOS 管理，切网期间不要重置 DHCP 或阻塞等待租约。
    [ "$iface" = "$TETHER_IFACE" ] || return 1
    dhcp="$(wait_for_dhcp "$iface")" || return 1
    USB_IP="${dhcp%%|*}"
    USB_GW="${dhcp#*|}"
  fi
  usable_link "$USB_IP" "$USB_GW"
}

collect_protected_networks() {
  local ip mask number bits
  while IFS=' ' read -r ip mask; do
    is_ipv4 "$ip" || continue
    PROTECTED_NETWORKS+=("$ip/32")
    if [[ "$mask" =~ ^0x[0-9a-fA-F]{8}$ ]]; then
      number=$((16#${mask#0x}))
      bits=0
      while (( number & 0x80000000 )); do
        bits=$((bits + 1))
        number=$(( (number << 1) & 0xffffffff ))
      done
      if (( bits > 0 && number == 0 )); then
        PROTECTED_NETWORKS+=("$ip/$bits")
      fi
    fi
  done < <(ifconfig -a | awk '$1 == "inet" { print $2, $4 }')
  for ip in "$WIFI_GW" "$USB_GW"; do
    if is_ipv4 "$ip"; then PROTECTED_NETWORKS+=("$ip/32"); fi
  done
}

routing_table() {
  netstat -rnW -f inet
}

default_route() {
  awk '$1=="default" && $3 !~ /I/ { print $2 "|" $4; exit }' <<< "$1"
}

# 仅删除带有 proto2 标记且各字段均匹配的路由。
route_inventory() {
  awk '
    $3 ~ /2/ && $3 ~ /S/ {
      scope=($3 ~ /I/ ? "scoped" : "global")
      if ($3 ~ /H/) {
        print "host|" $1 "|" $2 "|" $4 "|" scope
      } else if ($1 != "default") {
        split($1, dst, "/")
        n=split(dst[1], ip, ".")
        bits=dst[2] == "" ? n*8 : dst[2]
        normalized=ip[1]
        for (i=2; i<=4; i++) normalized=normalized "." (i<=n ? ip[i] : 0)
        print "net|" normalized "/" bits "|" $2 "|" $4 "|" scope
      }
    }
  ' <<< "$1"
}

owned_route() {
  local record="$1|$2|$3|$4|$5" inventory
  inventory="$(route_inventory "$6")"
  [[ $'\n'$inventory$'\n' == *$'\n'"$record"$'\n'* ]]
}

# macOS 可能在拔出网卡后把全局静态路由改挂到另一网卡。
# 仅接受助手已记录的类型、目标、网关、作用域和静态 proto2 标记。
# scoped 路由按网卡区分，绝不跨接口匹配。
recorded_interface() {
  local kind="$1" target="$2" gateway="$3" iface="$4" scope="$5" table="$6"
  local matched
  matched="$(route_inventory "$table" | awk -F'|' -v k="$kind" -v t="$target" -v g="$gateway" -v i="$iface" -v s="$scope" '
    $1==k && $2==t && $3==g && $5==s && ($4==i || s=="global") { found=$4; n++ }
    END { if (n==1) print found }
  ')" || return 1
  is_interface "$matched" || return 1
  printf '%s\n' "$matched"
}

# 上一次进程在提交状态前被中断时，只清理该进程成功添加的记录。
recover_pending_routes() {
  [ -f "$PENDING_FILE" ] || return 0
  local kind target gateway iface scope table actual record
  while IFS='|' read -r kind target gateway iface scope; do
    [[ "$kind" = host || "$kind" = net ]] && [[ "$scope" = global || "$scope" = scoped ]] &&
      is_ipv4 "$gateway" && is_interface "$iface" || fail "未完成的路由记录无效"
    # 状态已原子提交、但进程还未来得及删除日志时，交给正常的停止或刷新流程。
    record="route=$kind|$target|$gateway|$iface|$scope"
    if [[ $'\n'${PREVIOUS_STATE:-}$'\n' == *$'\n'"$record"$'\n'* ]]; then continue; fi
    table="$(routing_table)" || fail "无法读取路由"
    if actual="$(recorded_interface "$kind" "$target" "$gateway" "$iface" "$scope" "$table")"; then
      route_command delete "$kind" "$target" "$gateway" "$actual" "$scope" ||
        fail "无法清理上次中断的路由 $target"
    fi
  done < "$PENDING_FILE"
  rm -f "$PENDING_FILE"
}

routes_intact() {
  local snapshot="$1" inventory="$2" line
  while IFS= read -r line; do
    if [[ "$line" == route=* ]] &&
       [[ $'\n'$inventory$'\n' != *$'\n'"${line#route=}"$'\n'* ]]; then
      return 1
    fi
  done <<< "$snapshot"
}

route_mutate() {
  local operation="$1" target="$2" gateway="$3" output
  shift 3
  # macOS 的 route 可能报错后仍返回成功。
  if ! output="$(route -n "$operation" "$@" "$target" "$gateway" 2>&1)" ||
     [[ "$output" != "$operation host $target: gateway $gateway" &&
        "$output" != "$operation net $target: gateway $gateway" ]]; then
    printf '%s\n' "$output" >&2
    return 1
  fi
}

route_command() {
  local operation="$1" kind="$2" target="$3" gateway="$4" iface="$5" scope="$6"
  local binding=(-ifp "$iface")
  if [ "$scope" = scoped ]; then binding=(-ifscope "$iface"); fi
  if [ "$operation" = add ]; then
    route_mutate add "$target" "$gateway" "-$kind" "${binding[@]}" -static -proto2
  else
    route_mutate delete "$target" "$gateway" "-$kind" "${binding[@]}"
  fi
}

# 先构造目标集合，域名解析期间保留旧路由。普通路由按目标去重，
# 接口限定路由还需区分网卡。先加入的代理节点优先。
add_destination() {
  local kind="$1" target="$2" gateway="$3" iface="$4" scope key
  for scope in global scoped; do
    key="$kind|$target|$scope"
    if [ "$scope" = scoped ]; then key="$key|$iface"; fi
    if [[ "${ROUTE_KEYS:-}" == *$'\n'"$key"$'\n'* ]]; then continue; fi
    ROUTE_KEYS+=$'\n'"$key"$'\n'
    DESIRED_ROUTES+=("$kind|$target|$gateway|$iface|$scope")
  done
}

reconcile_routes() {
  local previous="$1" table inventory desired record kind target gateway iface scope
  desired="$(printf '%s\n' ${DESIRED_ROUTES[@]+"${DESIRED_ROUTES[@]}"})"
  remove_previous_routes "$previous" "$desired"
  table="$(routing_table)"
  inventory="$(route_inventory "$table")"
  for record in ${DESIRED_ROUTES[@]+"${DESIRED_ROUTES[@]}"}; do
    # 必须同时存在于上次已提交的状态和内核表，避免接管其他程序的路由。
    if [[ $'\n'$previous$'\n' == *$'\n'"route=$record"$'\n'* &&
          $'\n'$inventory$'\n' == *$'\n'"$record"$'\n'* ]]; then
      continue
    fi
    IFS='|' read -r kind target gateway iface scope <<< "$record"
    route_command add "$kind" "$target" "$gateway" "$iface" "$scope" ||
      fail "无法添加路由 $target ($iface, $scope)"
    ADDED_ROUTES+=("$record")
    printf '%s\n' "$record" >> "$PENDING_FILE" || fail "无法记录新增路由"
  done
  table="$(routing_table)"
  inventory="$(route_inventory "$table")"
  for record in ${DESIRED_ROUTES[@]+"${DESIRED_ROUTES[@]}"}; do
    [[ $'\n'$inventory$'\n' == *$'\n'"$record"$'\n'* ]] ||
      fail "路由验证失败，网络可能已变化：$record"
  done
}

remove_previous_routes() {
  local snapshot="$1" desired="${2:-}" kind target gateway iface scope table actual inventory record
  table="$(routing_table)"
  inventory="$(route_inventory "$table")"
  while IFS='|' read -r kind target gateway iface scope; do
    record="$kind|$target|$gateway|$iface|$scope"
    if [[ $'\n'$desired$'\n' == *$'\n'"$record"$'\n'* &&
          $'\n'$inventory$'\n' == *$'\n'"$record"$'\n'* ]]; then continue; fi
    if actual="$(recorded_interface "$kind" "$target" "$gateway" "$iface" "$scope" "$table")"; then
      route_command delete "$kind" "$target" "$gateway" "$actual" "$scope" ||
        fail "无法移除路由 $target ($actual, $scope)"
      # 已漂移的路由失效，回滚时也不应重新添加。
      [ "$actual" = "$iface" ] || continue
      REMOVED_ROUTES+=("$kind|$target|$gateway|$iface|$scope")
    fi
  done < <(sed -n 's/^route=//p' <<< "$snapshot")
}

set_default() {
  local desired="$1" current="$2" gateway iface operation
  if [ "$desired" = "$current" ]; then return 0; fi
  if [ -z "$desired" ]; then
    IFS='|' read -r gateway iface <<< "$current"
    route_mutate delete default "$gateway" -inet
    return
  fi
  IFS='|' read -r gateway iface <<< "$desired"
  is_ipv4 "$gateway" && is_interface "$iface" || return 1
  operation=change
  [ -n "$current" ] || operation=add
  route_mutate "$operation" default "$gateway" -inet -ifp "$iface"
}

apply_default() {
  local desired="$1" table
  table="$(routing_table)"
  DEFAULT_BEFORE="$(default_route "$table")"
  if [ "$desired" = "$DEFAULT_BEFORE" ]; then return 0; fi
  if [ -n "$DEFAULT_BEFORE" ] &&
     { ! is_ipv4 "${DEFAULT_BEFORE%|*}" || ! is_interface "${DEFAULT_BEFORE#*|}"; }; then
    fail "当前默认路由无法安全恢复: $DEFAULT_BEFORE"
  fi
  set_default "$desired" "$DEFAULT_BEFORE" || fail "无法更新 IPv4 默认路由"
  DEFAULT_AFTER="$desired"
  DEFAULT_CHANGED=1
  table="$(routing_table)"
  [ "$(default_route "$table")" = "$desired" ] || fail "IPv4 默认路由校验失败"
}

rollback_routes() {
  local record kind target gateway iface scope table current actual failed=0
  table="$(routing_table)" || return 1
  for record in ${ADDED_ROUTES[@]+"${ADDED_ROUTES[@]}"}; do
    IFS='|' read -r kind target gateway iface scope <<< "$record"
    if actual="$(recorded_interface "$kind" "$target" "$gateway" "$iface" "$scope" "$table")"; then
      route_command delete "$kind" "$target" "$gateway" "$actual" "$scope" || failed=1
    fi
  done
  if (( DEFAULT_CHANGED )); then
    table="$(routing_table)" || return 1
    current="$(default_route "$table")"
    if [ "$current" != "$DEFAULT_BEFORE" ]; then
      if [ "${current%|*}" = "${DEFAULT_AFTER%|*}" ]; then
        set_default "$DEFAULT_BEFORE" "$current" || failed=1
        table="$(routing_table)" || return 1
        [ "$(default_route "$table")" = "$DEFAULT_BEFORE" ] || failed=1
      else
        failed=1
      fi
    fi
  fi
  for record in ${REMOVED_ROUTES[@]+"${REMOVED_ROUTES[@]}"}; do
    IFS='|' read -r kind target gateway iface scope <<< "$record"
    route_command add "$kind" "$target" "$gateway" "$iface" "$scope" || failed=1
  done
  table="$(routing_table)" || return 1
  for record in ${REMOVED_ROUTES[@]+"${REMOVED_ROUTES[@]}"}; do
    IFS='|' read -r kind target gateway iface scope <<< "$record"
    owned_route "$kind" "$target" "$gateway" "$iface" "$scope" "$table" || failed=1
  done
  (( ! failed ))
}

finish_command() {
  local status="$1"
  trap - EXIT
  trap '' INT TERM HUP
  set +e
  if (( ! COMMITTED )); then
    if (( PF_TOUCHED )); then
      pf_restore_previous "$PREVIOUS_STATE" || pf_clear
    fi
    if (( ROUTES_TOUCHED )); then
      if rollback_routes; then
        rm -f "$PENDING_FILE"
      else
        echo "无法完整回滚路由，已保留待恢复记录" >&2
      fi
    fi
    if (( STARTED_TETHER )); then stop_tether; fi
  fi
  rm -rf "$RUN_DIR/lock"
  exit "$status"
}

pf_clear() {
  pfctl -a "$PF_ANCHOR" -F all >/dev/null 2>&1 || true
  if [ -f "$PF_TOKEN_FILE" ]; then
    local token=""
    IFS= read -r token < "$PF_TOKEN_FILE" || true
    if [[ "$token" =~ ^[0-9]+$ ]]; then
      pfctl -X "$token" >/dev/null 2>&1 || true
    fi
    rm -f "$PF_TOKEN_FILE"
  fi
}

pf_ensure_token() {
  local token="" output
  if [ -f "$PF_TOKEN_FILE" ]; then
    IFS= read -r token < "$PF_TOKEN_FILE" || true
    if [[ "$token" =~ ^[0-9]+$ ]]; then return 0; fi
    rm -f "$PF_TOKEN_FILE"
  fi
  output="$(pfctl -E 2>&1 || true)"
  token="$(awk '/Token[[:space:]]*:/ { print $NF; exit }' <<< "$output")"
  if [[ "$token" =~ ^[0-9]+$ ]]; then
    printf '%s\n' "$token" > "$PF_TOKEN_FILE"
  fi
}

# 仅允许代理出口连接节点，出口断开时阻断所有接口。
pf_apply() {
  local mode="$1" non_proxy_if="$2"
  shift 2
  local joined="" target valid_targets=()
  for target in "$@"; do
    if is_ipv4 "$target" || is_cidr "$target"; then
      valid_targets+=("$target")
    fi
  done
  if [ "$mode" = off ] || [ "${#valid_targets[@]}" -eq 0 ]; then
    pf_clear
    return 0
  fi
  pf_ensure_token
  joined="$(printf '%s, ' "${valid_targets[@]}")"
  joined="${joined%, }"
  if [ "$mode" = block_all ]; then
    pfctl -a "$PF_ANCHOR" -f - >/dev/null 2>&1 <<PF || return 1
table <netfork_nodes> persist { $joined }
block drop out quick inet from any to <netfork_nodes>
PF
  elif [ "$mode" = guard_iface ] && is_interface "$non_proxy_if"; then
    pfctl -a "$PF_ANCHOR" -f - >/dev/null 2>&1 <<PF || return 1
table <netfork_nodes> persist { $joined }
block drop out quick on $non_proxy_if inet from any to <netfork_nodes>
PF
  else
    return 1
  fi
}

pf_restore_previous() {
  local previous="$1" mode iface targets_csv target targets=()
  if [ -z "$previous" ]; then
    pf_clear
    return 0
  fi
  mode="$(state_value pf_mode "$previous")"
  iface="$(state_value pf_guard_interface "$previous")"
  targets_csv="$(state_value node_pf_targets "$previous")"
  if [ -z "$mode" ] || [ "$mode" = off ] || [ -z "$targets_csv" ]; then
    pf_clear
    return 0
  fi
  IFS=',' read -r -a targets <<< "$targets_csv"
  pf_apply "$mode" "$iface" "${targets[@]}"
}

dns_online() {
  (( PROXY_DNS_PORT > 0 )) || return 1
  if nc -z -G 1 -w 1 127.0.0.1 "$PROXY_DNS_PORT" >/dev/null 2>&1; then return 0; fi
  # 部分代理仅支持 IPv4 UDP 查询。
  env -i PATH="$PATH" LC_ALL=C HOME=/var/empty DIGRC=/dev/null dig +time=1 +tries=1 \
    +noall +comments @127.0.0.1 -p "$PROXY_DNS_PORT" . SOA 2>/dev/null |
    awk '/status:/{found=1} END {exit !found}'
}

dig_addresses() {
  local host="$1"
  shift
  # 部分系统的 dig 不支持 -r，使用 root 持有的空 HOME。
  env -i PATH="$PATH" LC_ALL=C HOME=/var/empty DIGRC=/dev/null dig +short +time=1 +tries=1 "$@" "$host." A 2>/dev/null
}

filter_dns_addresses() {
  local ip
  while IFS= read -r ip; do
    if is_ipv4 "$ip" && route_range_allowed "$ip" 32; then
      printf '%s\n' "$ip"
    fi
  done | sort -u
}

resolve_ipv4() {
  local host="$1" mode="$2" addresses=""
  if [ "$mode" = proxy ]; then
    addresses="$(dig_addresses "$host" @127.0.0.1 -p "$PROXY_DNS_PORT" | filter_dns_addresses)" || true
  fi
  if [ -z "$addresses" ]; then
    addresses="$(dig_addresses "$host" | filter_dns_addresses)" || true
  fi
  if [ -n "$addresses" ]; then printf '%s\n' "$addresses"; fi
}

resolve_routes() {
  local gateway="$1" iface="$2" mode="$3" host index=0 job ip
  shift 3
  LAST_RESOLVED_IPS=()
  local jobs=() prefix="$RUN_DIR/lock/dns"
  # 分批并发解析，按输入顺序应用结果。
  for host in "$@"; do
    resolve_ipv4 "$host" "$mode" > "$prefix.$index" &
    jobs+=("$!")
    index=$((index + 1))
    if (( index % 12 == 0 )); then
      for job in "${jobs[@]}"; do wait "$job"; done
      jobs=()
    fi
  done
  for job in ${jobs[@]+"${jobs[@]}"}; do wait "$job"; done
  for (( index=0; index<$#; index++ )); do
    if [ ! -s "$prefix.$index" ]; then UNRESOLVED=$((UNRESOLVED + 1)); fi
    while IFS= read -r ip; do
      add_destination host "$ip" "$gateway" "$iface"
      LAST_RESOLVED_IPS+=("$ip")
    done < "$prefix.$index"
    rm -f "$prefix.$index"
  done
}

add_target_rule() {
  local target="$1" gw="$2" iface="$3" bits n
  if is_ipv4 "$target" && route_range_allowed "$target" 32; then
    [ -z "$gw" ] || add_destination host "$target" "$gw" "$iface"
    ADDED_TARGET_KIND=ip
    ADDED_TARGET_VALUE="$target"
  elif is_cidr "$target"; then
    bits="${target#*/}"
    ipv4_number "${target%/*}" n
    n=$(( n >> (32 - bits) << (32 - bits) ))
    ADDED_TARGET_VALUE="$(ipv4_string "$n")/$bits"
    ADDED_TARGET_KIND=cidr
    if [ -n "$gw" ]; then
      if [ "$bits" = 32 ]; then
        ADDED_TARGET_VALUE="$(ipv4_string "$n")"
        ADDED_TARGET_KIND=ip
        add_destination host "$ADDED_TARGET_VALUE" "$gw" "$iface"
      else
        add_destination net "$ADDED_TARGET_VALUE" "$gw" "$iface"
      fi
    fi
  else
    return 1
  fi
}

cmd_apply() {
  local action="$1" previous="$2" session="$3"
  local policy primary proxy proxy_conf node_text hardware services native_if wifi_service usb_service
  local primary_if primary_gw proxy_if proxy_gw list_name list_text list_if list_gw
  local baseline managed table ip target domain dns_mode=system route_count=0 node_count=0
  local proxy_link_down=0 pf_mode=off pf_guard_if="" pf_targets_csv="" first_node_ip="" cached_csv=""
  local domains=() node_domains=() pf_targets=() item
  if [ "$action" = start ]; then
    [ -z "$previous" ] || fail "双网分流已经开启，请使用 reroute"
    [ ! -e /var/run/monosplit/active_iface ] && [ ! -f /var/run/monosplit/state ] || fail "检测到旧版 MonoSplit 状态，请先停止旧版分流"
  else
    [ -n "$previous" ] || fail "双网分流未开启"
    session="$(state_value session "$previous")"
  fi

  local home
  home="$(user_home)" || fail "无法读取用户主目录"
  [[ "$home" == /* ]] || fail "无法读取用户主目录"
  if [ -d "$home/Library/Application Support/NetFork" ] || [ ! -d "$home/Library/Application Support/MonoSplit" ]; then
    USER_DIR="$home/Library/Application Support/NetFork"
  else
    USER_DIR="$home/Library/Application Support/MonoSplit"
  fi
  policy="$(read_user_config policy.conf)" || fail "无法读取 policy.conf"
  policy="$(read_policy "$policy")"
  primary="${policy%|*}"
  proxy="${policy#*|}"
  proxy_conf="$(read_user_config proxy.conf)" || fail "无法读取 proxy.conf"
  PROXY_DNS_PORT="$(read_proxy_dns_port "$proxy_conf")"
  node_text="$(read_user_config node-routes.txt)" || fail "无法读取 node-routes.txt"

  hardware="$(networksetup -listallhardwareports 2>/dev/null || true)"
  services="$(networksetup -listnetworkserviceorder 2>/dev/null || true)"
  WIFI_IF="$(hardware_interface "$hardware" Wi-Fi)"
  is_interface "$WIFI_IF" || WIFI_IF="$WIFI_FALLBACK"
  wifi_service="$(service_for_interface "$services" "$WIFI_IF")"
  WIFI_IP="$(interface_ipv4 "$WIFI_IF")"
  WIFI_GW="$(interface_gateway "$WIFI_IF")"
  native_if="$(discover_native_usb_interface "$hardware" "$WIFI_IF" || true)"

  if [ "$primary" = wifi ]; then
    usable_link "$WIFI_IP" "$WIFI_GW" || fail "$WIFI_IF 没有可用的 IPv4 地址和网关"
  elif [ "$proxy" = wifi ]; then
    if ! usable_link "$WIFI_IP" "$WIFI_GW"; then
      [ "$action" = reroute ] || fail "$WIFI_IF 没有可用的 IPv4 地址和网关"
      proxy_link_down=1
    fi
  fi

  if [ "$primary" = usb ]; then
    ensure_usb_ready "$native_if" || fail "USB 网络未就绪，请检查随身 WiFi、iPhone 个人热点或小米 USB 共享"
  elif [ "$proxy" = usb ]; then
    if ! ensure_usb_ready "$native_if"; then
      [ "$action" = reroute ] || fail "USB 网络未就绪，请检查随身 WiFi、iPhone 个人热点或小米 USB 共享"
      proxy_link_down=1
    fi
  elif [ -n "$native_if" ]; then
    USB_IF="$native_if"
    USB_IP="$(interface_ipv4 "$native_if")"
    USB_GW="$(interface_gateway "$native_if")"
    if ! usable_link "$USB_IP" "$USB_GW"; then USB_GW=""; fi
  fi
  usb_service="$(service_for_interface "$services" "$USB_IF")"

  if [ "$primary" = wifi ]; then
    primary_if="$WIFI_IF"; primary_gw="$WIFI_GW"
    list_name=usb-routes.txt; list_if="$USB_IF"; list_gw="$USB_GW"
  else
    primary_if="$USB_IF"; primary_gw="$USB_GW"
    list_name=wifi-routes.txt; list_if="$WIFI_IF"; list_gw="$WIFI_GW"
  fi
  if [ "$proxy" = wifi ]; then proxy_if="$WIFI_IF"; proxy_gw="$WIFI_GW"
  else proxy_if="$USB_IF"; proxy_gw="$USB_GW"; fi
  if (( proxy_link_down )); then
    proxy_gw=""
    list_gw=""
  fi
  list_text="$(read_user_config "$list_name")" || fail "无法读取 $list_name"

  collect_protected_networks
  table="$(routing_table)"
  baseline="$(state_value original_default "$previous")"
  managed="$(state_value managed_default "$previous")"
  if [ "$action" = start ]; then baseline="$(default_route "$table")"; fi

  DESIRED_ROUTES=()
  ROUTE_KEYS=""

  if [ "$primary" != "$proxy" ]; then
    while IFS= read -r target; do
      node_count=$((node_count + 1))
      (( node_count <= 256 )) || fail "node-routes.txt 最多支持 256 条规则"
      if add_target_rule "$target" "$proxy_gw" "$proxy_if"; then
        pf_targets+=("$ADDED_TARGET_VALUE")
        if (( ! proxy_link_down )) && [ "$ADDED_TARGET_KIND" = ip ] && [ -z "$first_node_ip" ]; then
          first_node_ip="$ADDED_TARGET_VALUE"
        fi
      elif domain="${target%.}" && is_domain "$domain"; then
        node_domains+=("$domain")
        (( ${#node_domains[@]} <= 64 )) || fail "node-routes.txt 最多支持 64 个域名"
      else
        fail "node-routes.txt 包含无效或受保护的目标: $target"
      fi
    done < <(read_route_list "$node_text")
  fi

  while IFS= read -r target; do
    route_count=$((route_count + 1))
    (( route_count <= 256 )) || fail "$list_name 最多支持 256 条规则"
    if add_target_rule "$target" "$list_gw" "$list_if"; then
      :
    elif domain="${target%.}" && is_domain "$domain"; then
      domains+=("$domain")
      (( ${#domains[@]} <= 64 )) || fail "$list_name 最多支持 64 个域名"
    else
      fail "无效或受保护的路由目标: $target"
    fi
  done < <(read_route_list "$list_text")

  if dns_online; then dns_mode=proxy; fi
  if (( ! proxy_link_down )) && [ "$primary" != "$proxy" ] && [ "${#node_domains[@]}" -gt 0 ]; then
    resolve_routes "$proxy_gw" "$proxy_if" "$dns_mode" "${node_domains[@]}"
    for ip in ${LAST_RESOLVED_IPS[@]+"${LAST_RESOLVED_IPS[@]}"}; do
      pf_targets+=("$ip")
      if [ -z "$first_node_ip" ]; then first_node_ip="$ip"; fi
    done
  fi
  if [ -n "$list_gw" ] && [ "${#domains[@]}" -gt 0 ]; then
    resolve_routes "$list_gw" "$list_if" "$dns_mode" "${domains[@]}"
  fi

  # 解析期间又发生切网时放弃过期样本，不提交混用两个网关的状态。
  [ "$(interface_gateway "$primary_if")" = "$primary_gw" ] &&
    usable_link "$(interface_ipv4 "$primary_if")" "$primary_gw" ||
    fail "默认网络正在切换，等待地址稳定"
  if (( ! proxy_link_down )) && [ "$proxy_if" != "$primary_if" ]; then
    [ "$(interface_gateway "$proxy_if")" = "$proxy_gw" ] &&
      usable_link "$(interface_ipv4 "$proxy_if")" "$proxy_gw" ||
      fail "代理网络正在切换，等待地址稳定"
  elif (( proxy_link_down )) && [ -n "$proxy_if" ] &&
       usable_link "$(interface_ipv4 "$proxy_if")" "$(interface_gateway "$proxy_if")"; then
    fail "代理网络已恢复，等待重新确认"
  fi
  ROUTES_TOUCHED=1
  apply_default "$primary_gw|$primary_if"
  if (( DEFAULT_CHANGED )); then managed="$DEFAULT_AFTER"; fi
  reconcile_routes "$previous"

  if [ "$primary" != "$proxy" ]; then
    if (( proxy_link_down )); then
      cached_csv="$(state_value node_pf_targets "$previous")"
      if [ -n "$cached_csv" ]; then
        IFS=',' read -r -a cached_items <<< "$cached_csv"
        for item in ${cached_items[@]+"${cached_items[@]}"}; do
          if is_ipv4 "$item" || is_cidr "$item"; then pf_targets+=("$item"); fi
        done
      fi
      pf_mode=block_all
      pf_guard_if=""
    else
      pf_mode=guard_iface
      pf_guard_if="$primary_if"
    fi
    PF_TOUCHED=1
    pf_apply "$pf_mode" "$pf_guard_if" ${pf_targets[@]+"${pf_targets[@]}"} || fail "无法更新防泄漏防火墙规则"
    if [ "${#pf_targets[@]}" -gt 0 ]; then
      pf_targets_csv="$(printf '%s\n' "${pf_targets[@]}" | sort -u | paste -sd ',' -)"
    fi
  else
    PF_TOUCHED=1
    pf_clear
  fi

  {
    printf '%s\n' "version=2" "owner=$TARGET_UID" "session=$session" \
      "primary_port=$primary" "proxy_port=$proxy" \
      "wifi_interface=$WIFI_IF" "wifi_service=${wifi_service:-Wi-Fi}" "wifi_gateway=$WIFI_GW" \
      "usb_interface=$USB_IF" "usb_service=$usb_service" "usb_gateway=$USB_GW" \
      "primary_interface=$primary_if" "primary_gateway=$primary_gw" \
      "proxy_interface=$proxy_if" "proxy_gateway=$proxy_gw" \
      "original_default=$baseline" "managed_default=$managed" \
      "dns_port=$PROXY_DNS_PORT" "dns_mode=$dns_mode" "proxy_link_down=$proxy_link_down" \
      "first_node_ip=$first_node_ip" "pf_mode=$pf_mode" "pf_guard_interface=$pf_guard_if" \
      "node_pf_targets=$pf_targets_csv" "unresolved_domains=$UNRESOLVED"
    for target in ${DESIRED_ROUTES[@]+"${DESIRED_ROUTES[@]}"}; do printf 'route=%s\n' "$target"; done
  } > "$RUN_DIR/lock/state"
  trap '' INT TERM HUP
  mv -f "$RUN_DIR/lock/state" "$STATE_FILE"
  COMMITTED=1
  rm -f "$PENDING_FILE"
  if [[ "$primary" != usb && "$proxy" != usb ]] || [ "$USB_IF" != "$TETHER_IFACE" ]; then
    stop_tether || echo "无法停止 NetFork 手机驱动" >&2
  fi
  cmd_status
}

cmd_stop() {
  local previous="$1" session="$2" table baseline managed original_if live_gateway
  if [ -z "$previous" ]; then
    pf_clear
    if [ -z "$session" ]; then stop_tether; fi
    COMMITTED=1
    return
  fi
  if [ -n "$session" ] && [ "$session" != "$(state_value session "$previous")" ]; then
    COMMITTED=1
    return
  fi
  baseline="$(state_value original_default "$previous")"
  managed="$(state_value managed_default "$previous")"
  ROUTES_TOUCHED=1
  remove_previous_routes "$previous"
  table="$(routing_table)"
  if [ -n "$managed" ] && [ "$(default_route "$table")" = "$managed" ] && [ -n "$baseline" ]; then
    original_if="${baseline#*|}"
    live_gateway="$(interface_gateway "$original_if")"
    if usable_link "$(interface_ipv4 "$original_if")" "$live_gateway"; then
      if set_default "$live_gateway|$original_if" "$managed"; then
        DEFAULT_BEFORE="$managed"
        DEFAULT_AFTER="$live_gateway|$original_if"
        DEFAULT_CHANGED=1
      else
        echo "无法恢复原默认路由 ($original_if)" >&2
      fi
    fi
  fi
  pf_clear
  stop_tether || fail "无法停止 NetFork 手机驱动"
  trap '' INT TERM HUP
  rm -f "$STATE_FILE"
  COMMITTED=1
}

cmd_status() {
  local snapshot table current node wifi usb wifi_ip usb_ip usb_ready=0 expected_default expected_node health=idle
  local first_node_ip="" state_dns_port="" proxy_down=0 dns_ready=0 home="" conf_path=""
  snapshot="$(read_state)"
  table="$(routing_table || true)"
  current="$(default_route "$table")"
  if [ -n "$snapshot" ] && [ "$(state_value owner "$snapshot")" = "$TARGET_UID" ]; then
    state_dns_port="$(state_value dns_port "$snapshot")"
    if [[ "$state_dns_port" =~ ^[0-9]+$ ]]; then PROXY_DNS_PORT="$state_dns_port"; fi
    first_node_ip="$(state_value first_node_ip "$snapshot")"
    proxy_down="$(state_value proxy_link_down "$snapshot")"
  else
    home="$(user_home 2>/dev/null || true)"
    conf_path="$home/Library/Application Support/NetFork/proxy.conf"
    [ -r "$conf_path" ] || conf_path="$home/Library/Application Support/MonoSplit/proxy.conf"
    if [ -n "$home" ] && [ -r "$conf_path" ]; then
      PROXY_DNS_PORT="$(read_proxy_dns_port "$(cat "$conf_path" 2>/dev/null || true)")"
    fi
  fi
  if dns_online; then dns_ready=1; fi
  if [ -n "$first_node_ip" ]; then
    node="$(awk -v ip="$first_node_ip" '$1==ip && $3 ~ /H/ && $3 !~ /I/ {print $4; exit}' <<< "$table")"
  fi
  printf 'version=2\ndefault_gateway=%s\n' "${current%|*}"
  if [ -n "$snapshot" ] && [ "$(state_value owner "$snapshot")" = "$TARGET_UID" ]; then
    expected_default="$(state_value primary_interface "$snapshot")"
    expected_node="$(state_value proxy_interface "$snapshot")"
    wifi="$(state_value wifi_interface "$snapshot")"
    usb="$(state_value usb_interface "$snapshot")"
    health=ok
    if [ "$expected_default" = "$expected_node" ] || [ -z "$first_node_ip" ]; then
      node="${node:-$expected_node}"
    fi
    if [[ "$current" != "$(state_value primary_gateway "$snapshot")|$expected_default" ||
          "$proxy_down" = 1 ||
          "$node" != "$expected_node" ||
          "$(state_value unresolved_domains "$snapshot")" != 0 ]]; then health=warning; fi
    if (( PROXY_DNS_PORT > 0 && ! dns_ready )); then health=warning; fi
    if ! routes_intact "$snapshot" "$(route_inventory "$table")"; then
      health=warning
      printf 'routes_missing=1\n'
    fi
    wifi_ip="$(interface_ipv4 "$wifi")"
    if [[ "$(state_value primary_port "$snapshot")" = wifi ||
          "$(state_value proxy_port "$snapshot")" = wifi ]] &&
       ! usable_link "$wifi_ip" "$(interface_gateway "$wifi")"; then health=warning; fi
    usb_ip=""
    if [ -n "$usb" ]; then
      usb_ip="$(interface_ipv4 "$usb")"
      if usable_link "$usb_ip" "$(interface_gateway "$usb")" &&
         { [ "$usb" != "$TETHER_IFACE" ] || tether_pid >/dev/null; }; then usb_ready=1; fi
    fi
    if [[ "$(state_value primary_port "$snapshot")" = usb ||
          "$(state_value proxy_port "$snapshot")" = usb ]] && (( ! usb_ready )); then health=warning; fi
    printf 'active=1\nwifi_ip=%s\nusb_ip=%s\nusb_ready=%s\n' "$wifi_ip" "$usb_ip" "$usb_ready"
    awk '/^(session|primary_port|proxy_port|wifi_interface|wifi_service|wifi_gateway|usb_interface|usb_service|usb_gateway|primary_interface|primary_gateway|proxy_interface|proxy_gateway|dns_port|dns_mode|proxy_link_down|unresolved_domains)=/' <<< "$snapshot"
  else
    printf 'active=0\n'
    if [ -n "$snapshot" ]; then health=occupied; fi
  fi
  printf 'proxy_dns_ready=%s\ndefault_interface=%s\nnode_interface=%s\nhealth=%s\n' \
    "$dns_ready" "${current#*|}" "${node:-${current#*|}}" "$health"
}

main() {
  local action="${1:-}" session="${3:-}" previous
  TARGET_USER="${2:-}"
  case "$action" in
    stop-session) [ "$#" = 3 ] && [[ "$session" =~ ^[a-fA-F0-9-]{36}$ ]] || fail "会话 ID 不合法" ;;
    start|reroute|stop|status|clear-log) [ "$#" = 2 ] || fail "参数数量不正确" ;;
    *) fail "用法: $0 {start|reroute|stop|status|clear-log} <用户名>" ;;
  esac
  require_user
  if [ "$action" = status ]; then cmd_status; return; fi

  (( EUID == 0 )) || fail "此操作需要管理员权限"
  [ "$0" = "$SYSTEM_HELPER" ] && is_root_only "$SYSTEM_HELPER" ||
    fail "请先安装 root 专属的 NetFork 助手"
  prepare_runtime
  ADDED_ROUTES=() REMOVED_ROUTES=() PROTECTED_NETWORKS=() LAST_RESOLVED_IPS=()
  COMMITTED=0 STARTED_TETHER=0 DEFAULT_CHANGED=0 ROUTES_TOUCHED=0 PF_TOUCHED=0 UNRESOLVED=0
  PREVIOUS_STATE=""
  USB_IF="" USB_IP="" USB_GW=""
  acquire_lock
  previous="$(read_state)"
  PREVIOUS_STATE="$previous"
  case "$action" in
    start|reroute|stop) recover_pending_routes ;;
  esac
  case "$action" in
    start)
      session="$(uuidgen)" || fail "无法生成会话 ID"
      [[ "$session" =~ ^[a-fA-F0-9-]{36}$ ]] || fail "无法生成会话 ID"
      cmd_apply start "$previous" "$session" ;;
    reroute) cmd_apply reroute "$previous" "" ;;
    stop|stop-session) cmd_stop "$previous" "$session" ;;
    clear-log) : > "$LOG_FILE"; COMMITTED=1 ;;
  esac
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
