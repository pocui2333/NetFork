#!/bin/bash -p
set -euo pipefail
export PATH="/usr/bin:/bin:/usr/sbin:/sbin"
export LC_ALL=C
unset ENV BASH_ENV CDPATH PERL5OPT PERL5LIB PERLLIB
umask 022

readonly ROOT="$(cd "$(dirname "$0")" && pwd)"
readonly LIBEXEC="/usr/local/libexec"
readonly HELPER="$LIBEXEC/netfork-helper.sh"
readonly INSTALL_DIR="$LIBEXEC/netfork"
readonly SUDOERS_DIR="/private/etc/sudoers.d"
readonly SUDOERS="$SUDOERS_DIR/netfork"
readonly LEGACY_HELPER="$LIBEXEC/monosplit-helper.sh"
readonly LEGACY_INSTALL_DIR="$LIBEXEC/monosplit"
readonly LEGACY_SUDOERS="$SUDOERS_DIR/monosplit"

case "${1:-}" in
  ''|--disable|--require-password) [ "$#" -le 1 ] || exit 2 ;;
  *) echo "用法：$0 [--require-password|--disable]" >&2; exit 2 ;;
esac
if (( EUID != 0 )); then exec /usr/bin/sudo -- "$0" "$@"; fi

readonly TARGET_USER="${SUDO_USER:-}"
[[ "$TARGET_USER" =~ ^[a-zA-Z_][a-zA-Z0-9_-]{0,31}$ ]] ||
  { echo "请从普通用户账号运行此脚本" >&2; exit 1; }

root_directory() {
  local directory="$1" ownership listing
  [ -d "$directory" ] && [ ! -L "$directory" ] || return 1
  ownership="$(stat -f '%u %Lp' "$directory")"
  [[ "$ownership" =~ ^0\ ([0-7]{1,4})$ ]] && (( (8#${BASH_REMATCH[1]} & 022) == 0 )) || return 1
  listing="$(ls -lde "$directory")" || return 1
  if awk 'NR>1 && /allow/ { found=1 } END { exit !found }' <<< "$listing"; then return 1; fi
}

for dir in /usr /usr/local "$LIBEXEC" "$INSTALL_DIR" /private /private/etc; do
  if [ ! -e "$dir" ] && [ ! -L "$dir" ]; then install -d -o root -g wheel -m 0755 "$dir"; fi
  root_directory "$dir" || { echo "目录权限不安全：$dir" >&2; exit 1; }
done
if [ ! -e "$SUDOERS_DIR" ] && [ ! -L "$SUDOERS_DIR" ]; then
  install -d -o root -g wheel -m 0750 "$SUDOERS_DIR"
fi
root_directory "$SUDOERS_DIR" || { echo "目录权限不安全：$SUDOERS_DIR" >&2; exit 1; }

if [ "${1:-}" = --disable ]; then
  rm -f "$SUDOERS" "$LEGACY_SUDOERS"
  echo "已取消免密授权，特权助手仍可通过管理员密码使用"
  exit 0
fi

if [ -e /var/run/monosplit/active_iface ] || [ -f /var/run/monosplit/state ]; then
  if [ -x "$LEGACY_HELPER" ]; then
    "$LEGACY_HELPER" stop "$TARGET_USER" || true
  fi
  if [ -e /var/run/monosplit/active_iface ] || [ -f /var/run/monosplit/state ]; then
    echo "请先停止旧版 MonoSplit 的分流，再安装 NetFork。" >&2
    exit 1
  fi
fi

stage="$(mktemp -d /private/tmp/netfork-install.XXXXXXXX)"
sudoers_tmp=""
trap 'rm -rf "$stage"; if [ -n "$sudoers_tmp" ]; then rm -f "$sudoers_tmp"; fi' EXIT
cp "$ROOT/bin/SHA256SUMS" "$ROOT/bin/tetherkit-cli" "$ROOT/bin/libusb-1.0.0.dylib" "$stage/"
(cd "$stage" && /usr/bin/shasum -a 256 -c SHA256SUMS)
/usr/bin/file "$stage/tetherkit-cli" "$stage/libusb-1.0.0.dylib"

# 最后安装助手，确保依赖已就绪。
install -o root -g wheel -m 0755 -S "$stage/libusb-1.0.0.dylib" "$INSTALL_DIR/libusb-1.0.0.dylib"
install -o root -g wheel -m 0755 -S "$stage/tetherkit-cli" "$INSTALL_DIR/tetherkit-cli"
install -o root -g wheel -m 0755 -S "$ROOT/app/helper.sh" "$HELPER"
rm -f "$LEGACY_SUDOERS" "$LEGACY_HELPER"
rm -rf "$LEGACY_INSTALL_DIR" /var/run/monosplit /var/log/monosplit

if [ "${1:-}" = --require-password ]; then
  rm -f "$SUDOERS"
  echo "已安装特权助手，操作时需要管理员密码"
  exit 0
fi

sudoers_tmp="$(mktemp "$SUDOERS_DIR/.netfork.XXXXXXXX")"
cat > "$sudoers_tmp" <<RULE
$TARGET_USER ALL=(root) NOPASSWD:NOSETENV: $HELPER start $TARGET_USER, $HELPER reroute $TARGET_USER, $HELPER stop $TARGET_USER, $HELPER stop-session $TARGET_USER *, $HELPER clear-log $TARGET_USER
RULE
chown root:wheel "$sudoers_tmp"
chmod 0440 "$sudoers_tmp"
visudo -cf "$sudoers_tmp"
mv -f "$sudoers_tmp" "$SUDOERS"
echo "已安装特权助手并开启免密授权"
