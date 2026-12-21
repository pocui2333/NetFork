#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/app/helper.sh"
cd "$ROOT"
mkdir -p build
scratch="$(mktemp -d "$ROOT/build/.shell-tests.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT

expect_success() {
  "$@" || fail "FAIL: expected success: $*"
}
expect_failure() {
  if "$@"; then fail "FAIL: expected failure: $*"; fi
}
expect_equal() {
  [ "$1" = "$2" ] || fail "FAIL: expected [$2], got [$1]"
}

for address in 0.0.0.0 8.8.8.8 127.0.0.1 255.255.255.255; do expect_success is_ipv4 "$address"; done
for address in 01.2.3.4 1.02.3.4 256.1.2.3 1.2.3 1.2.3.4.5 +1.2.3.4; do expect_failure is_ipv4 "$address"; done
for cidr in 192.168.152.0/21 32.0.0.0/8 1.2.3.0/9 1.2.3.4/32; do expect_success is_cidr "$cidr"; done
for cidr in 10.0.0.0/99 32.0.0.0/7 32.0.0.0/08 0.0.0.0/0 127.0.0.0/8 169.254.0.0/16 198.18.0.0/15 \
            198.16.0.0/12 169.0.0.0/8 224.0.0.0/8; do expect_failure is_cidr "$cidr"; done
PROTECTED_NETWORKS=(192.168.12.9/24 10.2.3.1/32)
expect_failure route_range_allowed 192.168.12.1 32
expect_failure is_cidr 192.168.12.0/23
expect_failure is_cidr 10.0.0.0/8
expect_success route_range_allowed 192.168.13.1 32
PROTECTED_NETWORKS=()
for domain in example.com X.y.ZZ valid-1.EXAMPLE; do expect_success is_domain "$domain"; done
for domain in -bad.example bad-.example a..example a.éxample example.com. example.a; do expect_failure is_domain "$domain"; done
label="$(printf '%063d' 1)"
expect_success is_domain "$label.com"
expect_failure is_domain "x$label.com"
expect_equal "$(read_policy "")" 'wifi|usb'
expect_equal "$(read_policy $'primary_port = usb # comment\nproxy_port = wifi\nproxy_port=w ifi\r')" 'usb|wifi'
expect_equal "$(read_policy $'unknown=wifi\nprimary_port=usb\nprimary_port=garbage\nproxy_port=usb')" 'usb|usb'
expect_equal "$(read_proxy_dns_port $'dns_port=0\n')" '0'
expect_equal "$(read_proxy_dns_port $'dns_port=7874 # custom\n')" '7874'
expect_equal "$(read_proxy_dns_port $'dns_port=99999\n')" '1277'
expect_equal "$(read_route_list $' EXAMPLE.com # comment\n\n 1.2.3.4 ')" $'example.com\n1.2.3.4'
echo 'PASS helper validation and policy'

ports=$'Hardware Port: Wi-Fi\nDevice: en0\n\nHardware Port: Thunderbolt 1\nDevice: en1\n\nHardware Port: Thunderbolt Bridge\nDevice: bridge0\n\nHardware Port: ALK Mobile Boardband\nDevice: en5\n\nHardware Port: iPhone USB\nDevice: en6\n\nHardware Port: RNDIS/Ethernet Gadget\nDevice: en7\n\nHardware Port: Custom Cellular\nDevice: en8'
services=$'(*) Disabled Wi-Fi\n(Hardware Port: Wi-Fi, Device: en0)\n(2) Home Wi-Fi\n(Hardware Port: Wi-Fi, Device: en0)'
expect_equal "$(hardware_interface "$ports" Wi-Fi)" en0
expect_equal "$(hardware_interface "$ports" 'ALK Mobile Boardband')" en5
expect_equal "$(hardware_interface "$ports" 'iPhone USB')" en6
expect_equal "$(usb_candidate_interfaces "$ports" en0)" $'en5\nen6\nen7\nen8'
(
  ifconfig() { [ "$1" = en7 ]; }
  interface_ipv4() { [ "$1" = en7 ] && printf '192.168.42.10\n'; }
  interface_gateway() { [ "$1" = en7 ] && printf '192.168.42.1\n'; }
  expect_equal "$(discover_native_usb_interface "$ports" en0)" en7
)
expect_equal "$(service_for_interface "$services" en0)" 'Home Wi-Fi'
expect_equal "$(service_for_interface "$services" en1)" ''
(
  USB_IF="" USB_IP="" USB_GW=""
  interface_ipv4() { printf '192.168.0.5\n'; }
  interface_gateway() { printf '192.168.0.1\n'; }
  start_tether() { fail "native USB unexpectedly started TetherKit"; }
  ensure_usb_ready en5
  expect_equal "$USB_IF|$USB_IP|$USB_GW" 'en5|192.168.0.5|192.168.0.1'
  networksetup() { :; }
  start_tether() { return 1; }
  expect_failure ensure_usb_ready ''
  interface_ipv4() { :; }
  interface_gateway() { :; }
  wait_for_dhcp() { return 1; }
  expect_failure ensure_usb_ready en5
)
(
  dig_addresses() {
    case "$*" in
      *127.0.0.1*) printf 'alias.example.\n127.0.0.1\n198.18.1.1\n198.19.1.1\n' ;;
      *) printf 'alias.example.\n203.0.113.1\n203.0.113.2\n203.0.113.1\n' ;;
    esac
  }
  expect_equal "$(resolve_ipv4 example.com proxy)" $'203.0.113.1\n203.0.113.2'
)
echo 'PASS helper interface discovery, USB preparation and DNS'

(
  route() {
    printf '%s\n' "$*" >> "$scratch/route-commands"
    local kind="${3#-}" target="${@: -2:1}" gateway="${@: -1}"
    printf '%s %s %s: gateway %s%s\n' "$2" "$kind" "$target" "$gateway" "${MOCK_ROUTE_ERROR:-}"
  }
  route_command add host 203.0.113.8 192.168.12.1 en5 scoped
  route_command add net 203.0.113.0/24 192.168.12.1 en5 global
  expect_equal "$(cat "$scratch/route-commands")" \
    $'-n add -host -ifscope en5 -static -proto2 203.0.113.8 192.168.12.1\n-n add -net -ifp en5 -static -proto2 203.0.113.0/24 192.168.12.1'
  MOCK_ROUTE_ERROR=': File exists'
  expect_failure route_command add host 203.0.113.8 192.168.12.1 en5 scoped 2>/dev/null
  unset MOCK_ROUTE_ERROR
  fixture_table=$'default 192.168.0.1 UGScIg en5\ndefault 192.168.12.1 UGScg en1\n203.0.113 192.168.12.1 UGS2 en5\n203.0.113.8 192.168.12.1 UGHSI2 en5\n203.0.113.9 192.168.12.1 UGHS en5'
  expect_equal "$(default_route "$fixture_table")" '192.168.12.1|en1'
  expect_success owned_route net 203.0.113.0/24 192.168.12.1 en5 global "$fixture_table"
  expect_success owned_route host 203.0.113.8 192.168.12.1 en5 scoped "$fixture_table"
  expect_failure owned_route host 203.0.113.8 192.168.12.1 en5 global "$fixture_table"
  expect_failure owned_route host 203.0.113.9 192.168.12.1 en5 global "$fixture_table"
  # 刷新失败时，仅撤销仍由本次操作管理的路由并恢复原路由。
  routing_table() {
    if [ -f "$scratch/restored" ]; then printf '%s\n' "$fixture_table" '203.0.113.7 192.168.12.1 UGHS2 en5'; else printf '%s\n' "$fixture_table"; fi
  }
  route_command() {
    printf '%s\n' "$*" >> "$scratch/rollback"
    if [[ "$*" == "add host 203.0.113.7 "* ]]; then touch "$scratch/restored"; fi
  }
  ADDED_ROUTES=('host|203.0.113.8|192.168.12.1|en5|scoped' 'host|203.0.113.9|192.168.12.1|en5|global')
  REMOVED_ROUTES=('host|203.0.113.7|192.168.12.1|en5|global')
  DEFAULT_CHANGED=0
  rollback_routes
  expect_equal "$(cat "$scratch/rollback")" \
    $'delete host 203.0.113.8 192.168.12.1 en5 scoped\nadd host 203.0.113.7 192.168.12.1 en5 global'
)
echo 'PASS helper route ownership and rollback'

(
  rndis_none() { echo '没有找到 RNDIS 设备。'; }
  rndis_device() { echo 'Bus 001 Device 012: 1234:5678'; }
  expect_failure rndis_available rndis_none
  expect_success rndis_available rndis_device
  mock_ports="$ports"
  networksetup() { printf '%s\n' "$mock_ports"; }
  ifconfig() { [ "$1" = en5 ]; }
  interface_ipv4() { echo 192.168.0.102; }
  interface_gateway() { echo 192.168.0.1; }
  start_tether() { fail 'should not start RNDIS after USB reappears'; }
  ensure_usb_ready ''
  expect_equal "$USB_IF" en5
)
echo 'PASS delayed native USB and Android driver detection'
(
  stale='203.0.113.8 192.168.0.1 UGHS2 en0'
  expect_equal "$(recorded_interface host 203.0.113.8 192.168.0.1 en5 global "$stale")" en0
  expect_failure recorded_interface host 203.0.113.8 192.168.0.1 en5 scoped "${stale/UGHS2/UGHSI2}"
  expect_failure recorded_interface host 203.0.113.8 192.168.0.1 en5 global "${stale/UGHS2/UGHS}"
  expect_failure recorded_interface host 203.0.113.8 192.168.0.1 en5 global "${stale/UGHS2/UGH2}"
  expect_failure recorded_interface host 203.0.113.8 192.168.0.2 en5 global "$stale"
  expect_failure recorded_interface host 203.0.113.8 192.168.0.1 en5 global "$stale"$'\n'"$stale"
  routing_table() { echo "$stale"; }
  route_command() { echo "$*" >> "$scratch/drift"; }
  REMOVED_ROUTES=()
  remove_previous_routes "route=host|203.0.113.8|192.168.0.1|en5|global"
  expect_equal "$(cat "$scratch/drift")" 'delete host 203.0.113.8 192.168.0.1 en0 global'
  expect_equal "${#REMOVED_ROUTES[@]}" 0
)
echo 'PASS global route drift and scoped route isolation'

# 公开版未设置节点时，不能将默认接口误报为代理出口。
(
  TARGET_UID=501
  read_state() {
    printf '%s\n' owner=501 primary_port=wifi proxy_port=usb primary_interface=en0 \
      primary_gateway=192.168.1.1 proxy_interface=en5 proxy_gateway=192.168.0.1 \
      wifi_interface=en0 usb_interface=en5 dns_port=0 unresolved_domains=0 \
      proxy_link_down=0 first_node_ip=
  }
  routing_table() { echo 'default 192.168.1.1 UGScg en0'; }
  interface_ipv4() { if [ "$1" = en0 ]; then echo 192.168.1.2; else echo 192.168.0.2; fi; }
  interface_gateway() { if [ "$1" = en0 ]; then echo 192.168.1.1; else echo 192.168.0.1; fi; }
  dns_online() { return 1; }
  report="$(cmd_status)"
  expect_equal "$(state_value health "$report")" ok
  expect_equal "$(state_value default_gateway "$report")" 192.168.1.1
  expect_equal "$(state_value node_interface "$report")" en5
)
echo 'PASS empty node list does not trigger route repair'

# 使用隔离的运行目录，以普通用户身份测试锁竞争。
mkdir -p "$scratch/runtime/lock"
printf '%s\n' 999999999 > "$scratch/runtime/lock/pid"
printf '%s\n' "203.0.113.4" > "$scratch/runtime/lock/dns.0"
sed 's@^readonly RUN_DIR=.*@readonly RUN_DIR="$MOCK_RUNTIME"@' "$ROOT/app/helper.sh" > "$scratch/helper-lock.sh"
export MOCK_RUNTIME="$scratch/runtime"
export MOCK_HELPER="$scratch/helper-lock.sh"
# 在内存中模拟内核路由表，确保不触碰真实系统。
/bin/bash <<'CASE'
source "$MOCK_HELPER"
interface_ipv4() { echo 169.254.1.2; }
interface_gateway() { echo ""; }
wait_for_dhcp() { touch "$MOCK_RUNTIME/dhcp-reset"; return 1; }
if ensure_usb_ready en5; then exit 1; fi
[ ! -f "$MOCK_RUNTIME/dhcp-reset" ]
DEFAULT_CHANGED=0 global="" scoped="" operations=""
routing_table() { printf '%s\n' "$global" "$scoped"; }
route_command() {
  local flags=UGHS2 row
  if [ "$6" = scoped ]; then flags=UGHSI2; fi
  row="$3 $4 $flags $5"
  if [ "$1" = delete ]; then row=""; fi
  if [ "$6" = scoped ]; then scoped="$row"; else global="$row"; fi
  operations+=" $1-$6"
}
reset_plan() {
  ROUTE_KEYS="" DESIRED_ROUTES=() ADDED_ROUTES=() REMOVED_ROUTES=() operations=""
  add_destination host 203.0.113.8 "$1" en5
  add_destination host 203.0.113.8 "$1" en5
  [ "${#DESIRED_ROUTES[@]}" -eq 2 ]
}
reset_plan 192.168.0.1
previous="$(printf 'route=%s\n' "${DESIRED_ROUTES[@]}")"
global='203.0.113.8 192.168.0.1 UGHS2 en5'
scoped='203.0.113.8 192.168.0.1 UGHSI2 en5'
original="$(routing_table)"
reconcile_routes "$previous"
[ -z "$operations" ]
scoped=""
reconcile_routes "$previous"
[ "$operations" = " add-scoped" ]
[ "$(routing_table)" = "$original" ]
rollback_routes
[ "$operations" = " add-scoped delete-scoped" ]
scoped='203.0.113.8 192.168.0.1 UGHSI2 en5'
reset_plan 192.168.0.2
reconcile_routes "$previous"
[ "$operations" = " delete-global delete-scoped add-global add-scoped" ]
rollback_routes
[ "$(routing_table)" = "$original" ]
rm -f "$PENDING_FILE"
CASE
echo 'PASS incremental routing and native DHCP'
(
  /bin/bash -c '
    source "$MOCK_HELPER"
    route_command() { echo "$*" >> "$MOCK_RUNTIME/commands"; }
    routing_table() {
      echo "203.0.113.8 192.168.0.1 UGHS2 en0"
      echo "203.0.113.9 192.168.0.1 UGHS en0"
      echo "203.0.113.10 192.168.0.1 UGHS2 en0"
    }
    printf "%s\n" "host|203.0.113.8|192.168.0.1|en5|global" "host|203.0.113.9|192.168.0.1|en5|global" > "$PENDING_FILE"
    recover_pending_routes
    recover_pending_routes
    [ ! -e "$PENDING_FILE" ]
    [ "$(cat "$MOCK_RUNTIME/commands")" = "delete host 203.0.113.8 192.168.0.1 en0 global" ]
  '
)
echo 'PASS pending route recovery, idempotence and unrelated route preservation'
(
  /bin/bash -c '
    source "$MOCK_HELPER"
    COMMITTED=1
    acquire_lock
    /bin/bash -c '\''
      exec 9>&-
      exec 8>>"$MOCK_RUNTIME/lock.guard"
      /usr/bin/perl -MFcntl=:flock -e "exit(flock(STDIN, LOCK_EX | LOCK_NB) ? 0 : 1)" <&8
    '\'' && exit 1
    read -r owner < "$MOCK_RUNTIME/lock/pid"
    [ "$owner" = "$$" ]
  ' 2>"$scratch/lock.log"
)
expect_equal "$(cat "$scratch/lock.log")" 'Recovering stale NetFork lock (PID 999999999)'
[ ! -e "$MOCK_RUNTIME/lock" ] || fail "FAIL: lock was not cleaned up"
echo 'PASS helper lock exclusion and stale recovery'

(
  mkdir -p "$scratch/stop-rt"
  sed 's@^readonly RUN_DIR=.*@readonly RUN_DIR="'"$scratch/stop-rt"'"@' "$ROOT/app/helper.sh" > "$scratch/helper-stop.sh"
  export STOP_HELPER="$scratch/helper-stop.sh" STOP_RT="$scratch/stop-rt" STOP_SCRATCH="$scratch"
  /bin/bash -c '
    set -euo pipefail
    source "$STOP_HELPER"
    expect_equal() { [ "$1" = "$2" ] || { printf "FAIL: expected [%s], got [%s]\n" "$2" "$1" >&2; exit 1; }; }
    stop_tether() { :; }
    remove_previous_routes() { :; }
    set_default() { printf "set_default:%s|%s\n" "$1" "$2" >> "$STOP_SCRATCH/stop-calls"; }
    snapshot=$'\''original_default=192.168.152.1|en0\nmanaged_default=192.168.0.1|en5\nsession='\''
    routing_table() { printf "default 192.168.0.1 UGScg en5\n"; }
    # 原接口不可用时保留当前默认路由。
    interface_gateway() { :; }
    interface_ipv4() { :; }
    : > "$STOP_SCRATCH/stop-calls"
    touch "$STOP_RT/state"
    cmd_stop "$snapshot" ""
    [ ! -e "$STOP_RT/state" ] || { echo "FAIL: state file remained when original_if had no link" >&2; exit 1; }
    [ ! -s "$STOP_SCRATCH/stop-calls" ] || { echo "FAIL: cmd_stop touched default route with dead original_if" >&2; exit 1; }
    # 原 USB 接口断开时保留 Wi-Fi 默认路由。
    snapshot_unplugged=$'\''original_default=192.168.0.1|en5\nmanaged_default=192.168.152.1|en0\nsession='\''
    routing_table() { printf "default 192.168.152.1 UGScg en0\n"; }
    : > "$STOP_SCRATCH/stop-calls"
    touch "$STOP_RT/state"
    cmd_stop "$snapshot_unplugged" ""
    [ ! -e "$STOP_RT/state" ] || { echo "FAIL: state file remained when original_if disappeared" >&2; exit 1; }
    [ ! -s "$STOP_SCRATCH/stop-calls" ] || { echo "FAIL: cmd_stop deleted working default route" >&2; exit 1; }
    # 原接口和网关恢复后还原默认路由。
    routing_table() { printf "default 192.168.0.1 UGScg en5\n"; }
    interface_ipv4() { printf "192.168.155.5\n"; }
    interface_gateway() { printf "192.168.152.1\n"; }
    : > "$STOP_SCRATCH/stop-calls"
    touch "$STOP_RT/state"
    cmd_stop "$snapshot" ""
    [ ! -e "$STOP_RT/state" ] || { echo "FAIL: state file remained after healthy stop" >&2; exit 1; }
    expect_equal "$(cat "$STOP_SCRATCH/stop-calls")" "set_default:192.168.152.1|en0|192.168.0.1|en5"
  '
)
echo 'PASS helper cmd_stop default preservation and restore'

(
  mkdir -p "$scratch/pf-rt"
  sed 's@^readonly RUN_DIR=.*@readonly RUN_DIR="'"$scratch/pf-rt"'"@' "$ROOT/app/helper.sh" > "$scratch/helper-pf.sh"
  export PF_HELPER="$scratch/helper-pf.sh" PF_RT="$scratch/pf-rt" PF_SCRATCH="$scratch"
  /bin/bash -c '
    set -euo pipefail
    source "$PF_HELPER"
    pfctl() {
      printf "pfctl:%s\n" "$*" >> "$PF_SCRATCH/pf-calls"
      if [ "${1:-}" = "-E" ]; then
        printf "Token : 987654\n" >&2
      elif [[ "$*" == *" -f -"* ]]; then
        cat >> "$PF_SCRATCH/pf-rules"
      fi
    }
    : > "$PF_SCRATCH/pf-calls"
    : > "$PF_SCRATCH/pf-rules"
    pf_apply guard_iface en0 14.23.28.153 203.0.113.0/24
    [ "$(cat "$PF_RT/pf.token")" = "987654" ] || exit 1
    grep -q "block drop out quick on en0 inet from any to <netfork_nodes>" "$PF_SCRATCH/pf-rules" || exit 1
    pf_apply block_all "" 14.23.28.153
    grep -q "block drop out quick inet from any to <netfork_nodes>" "$PF_SCRATCH/pf-rules" || exit 1
    pf_clear
    [ ! -e "$PF_RT/pf.token" ] || exit 1
    grep -q "pfctl:-X 987654" "$PF_SCRATCH/pf-calls" || exit 1
  '
)
echo 'PASS helper pf_apply leak guard and cleanup'

export HOME="$scratch/home"
mkdir -p "$HOME/.config/netfork" "$scratch/mock-bin"
printf '%s\n' '# fixture' 'GitHub.com.' '*.Example.NET' '10.example.com' 'api.internal.local' > "$HOME/.config/netfork/proxy-only.txt"
source "$ROOT/lib/netguard.sh"
for host in LOCALHOST. service.LOCAL. 10.1.2.3. 172.16.0.1 172.31.255.255 192.168.1.2 127.0.0.1; do
  expect_success ng_is_local_host "$host"
done
for host in 10.example.com 127.example.com 10.1.2.256 172.32.0.1 192.168.1.example.org 10.01.1.1; do
  expect_failure ng_is_local_host "$host"
done
expect_success ng_is_proxy_only GITHUB.COM.
expect_success ng_is_proxy_only API.Example.NET.
expect_failure ng_is_proxy_only example.net
expect_failure ng_is_proxy_only open.example.org
echo 'PASS netguard hostname and proxy-only matching'

cat > "$scratch/mock-bin/ssh" <<'MOCK'
#!/bin/bash
if [ "${1:-}" = "-G" ]; then
  printf 'hostname %s\n' "${MOCK_HOST:?}"
else
  printf 'ssh\n'
  printf '<%s>\n' "$@"
fi
MOCK
cat > "$scratch/mock-bin/nc" <<'MOCK'
#!/bin/bash
if [ "${1:-}" = "-z" ]; then
  [ "${MOCK_ONLINE:-0}" = 1 ]
else
  printf '<%s>\n' "$@"
fi
MOCK
chmod +x "$scratch/mock-bin/"*
export PATH="$scratch/mock-bin:$PATH"
export MOCK_HOST=10.1.2.3 MOCK_ONLINE=0
result="$("$ROOT/git-ssh-proxy.sh" -o SendEnv=GIT_PROTOCOL -p 2222 user@office git-upload-pack repo)"
expect_equal "$result" $'ssh\n<-o>\n<SendEnv=GIT_PROTOCOL>\n<-p>\n<2222>\n<user@office>\n<git-upload-pack>\n<repo>'
expect_success "$ROOT/git-ssh-proxy.sh" -vp2222 -oSendEnv=GIT_PROTOCOL -- user@office >/dev/null
export MOCK_HOST=external.example.org
for option in B b c D E e F I i J L l m O o p R S W w; do
  if result="$("$ROOT/git-ssh-proxy.sh" "-$option" option-argument user@actual.example 2>&1)"; then
    fail "FAIL: external SSH was allowed without proxy (-$option)"
  fi
  [[ "$result" == *'Git 访问 actual.example '* ]] || fail "FAIL: wrong host after -$option: $result"
done
expect_success "$ROOT/git-ssh-proxy.sh" -Q key >/dev/null
if result="$("$ROOT/git-ssh-proxy.sh" 10.1.2.3 2>&1)"; then fail 'FAIL: HostName alias escaped SOCKS'; fi
[[ "$result" == *'Git 访问 10.1.2.3 '* ]] || fail "FAIL: alias output: $result"
export MOCK_ONLINE=1
result="$("$ROOT/git-ssh-proxy.sh" -p2222 user@external.example.org)"
[[ "$result" == *'<ProxyCommand=nc -X 5 -x 127.0.0.1:8119 %h %p>'* ]] || fail "FAIL: SOCKS option missing"
[[ "$result" == *'<-p2222>'* ]] || fail 'FAIL: attached SSH port was lost'
echo 'PASS Git SSH option parsing and effective host'

export MOCK_ONLINE=0
expect_equal "$("$ROOT/ssh-proxy-cmd.sh" 10.1.2.3. 22)" $'<10.1.2.3.>\n<22>'
expect_equal "$("$ROOT/ssh-proxy-cmd.sh" unlisted.example.org 2200)" $'<unlisted.example.org>\n<2200>'
expect_failure "$ROOT/ssh-proxy-cmd.sh" GITHUB.COM. 22 2>/dev/null
expect_failure "$ROOT/ssh-proxy-cmd.sh" api.internal.local 22 2>/dev/null
expect_failure "$ROOT/ssh-proxy-cmd.sh" example.org -1 2>/dev/null
export MOCK_ONLINE=1
expect_equal "$("$ROOT/ssh-proxy-cmd.sh" GITHUB.COM. 22)" $'<-X>\n<5>\n<-x>\n<127.0.0.1:8119>\n<GITHUB.COM.>\n<22>'
echo 'PASS SSH ProxyCommand direct, SOCKS and block paths'

mkdir -p "$HOME/Library/Application Support/NetFork"
printf '%s\n' 'socks_host=127.0.0.1' 'socks_port=7897' > "$HOME/Library/Application Support/NetFork/proxy.conf"
expect_equal "$("$ROOT/ssh-proxy-cmd.sh" GITHUB.COM. 22)" $'<-X>\n<5>\n<-x>\n<127.0.0.1:7897>\n<GITHUB.COM.>\n<22>'
printf '%s\n' 'socks_host=bad host' 'socks_port=99999' > "$HOME/Library/Application Support/NetFork/proxy.conf"
expect_equal "$("$ROOT/ssh-proxy-cmd.sh" GITHUB.COM. 22)" $'<-X>\n<5>\n<-x>\n<127.0.0.1:8119>\n<GITHUB.COM.>\n<22>'
echo 'PASS netguard custom SOCKS proxy.conf and validation'

echo 'Shell tests passed (15 suites).'
