#!/bin/bash
set -euo pipefail

readonly ROOT="$(cd "$(dirname "$0")" && pwd)"
readonly BUILT="$ROOT/build/NetFork.app"
readonly INSTALLED="/Applications/NetFork.app"
readonly LEGACY_INSTALLED="/Applications/MonoSplit.app"

if pgrep -u "$(id -u)" -x NetFork >/dev/null || pgrep -u "$(id -u)" -x MonoSplit >/dev/null; then
  echo "请先在菜单栏退出 NetFork / MonoSplit，再运行安装脚本。" >&2
  exit 1
fi

"$ROOT/build.sh"
# 使用本机临时签名，验证成功后再替换旧版。
/usr/bin/codesign --force --sign - --timestamp=none "$BUILT"
/usr/bin/codesign --verify --strict "$BUILT"
"$ROOT/enable-passwordless.sh" "$@"
rm -rf "$INSTALLED" "$LEGACY_INSTALLED"
mv "$BUILT" "$INSTALLED"
open "$INSTALLED"
echo "NetFork 已安装。"
