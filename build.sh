#!/bin/bash
set -euo pipefail

readonly ROOT="$(cd "$(dirname "$0")" && pwd)"
readonly APP="$ROOT/build/NetFork.app"
readonly MIN_MACOS="13.3"

(cd "$ROOT/bin" && /usr/bin/shasum -a 256 -c SHA256SUMS)
/usr/bin/file "$ROOT/bin/tetherkit-cli" "$ROOT/bin/libusb-1.0.0.dylib"
mkdir -p "$ROOT/build"
staged="$(mktemp -d "$ROOT/build/.app.XXXXXXXX")"
trap 'rm -rf "$staged"' EXIT
mkdir -p "$staged/Contents/MacOS" "$staged/Contents/Resources/bin"

swiftc -O -module-cache-path "$ROOT/build/module-cache" -target "$(uname -m)-apple-macos$MIN_MACOS" \
  -o "$staged/Contents/MacOS/NetFork" "$ROOT"/app/Sources/*.swift

cp "$ROOT/LICENSE" "$ROOT/bin/TETHERKIT-LICENSE.txt" "$ROOT/bin/LIBUSB-LICENSE.txt" "$staged/Contents/Resources/"
cp "$ROOT/app/Info.plist" "$staged/Contents/Info.plist"
cp "$ROOT/app/AppIcon.icns" "$staged/Contents/Resources/AppIcon.icns"
cp "$ROOT/proxy-only.txt" "$staged/Contents/Resources/proxy-only.txt"
install -m 0755 "$ROOT/bin/tetherkit-cli" "$ROOT/bin/libusb-1.0.0.dylib" "$staged/Contents/Resources/bin/"

rm -rf "$APP"
mv "$staged" "$APP"
echo "已生成 $APP"
