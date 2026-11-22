#!/bin/bash
# 生成 ClearGent 的拖拽安装 DMG。
#
#   ./make-dmg.sh            先构建（会安装并重启后台服务），再打包
#   ./make-dmg.sh --no-build 直接用现有的 ClearGent.app 打包
#
# 产物：build/ClearGent-<版本>.dmg
set -euo pipefail
cd "$(dirname "$0")"

APP="ClearGent.app"
if [ "${1:-}" != "--no-build" ]; then
    ./build.sh
fi

VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")"
mkdir -p build

STAGE="$(mktemp -d "${TMPDIR:-/tmp}/cleargent-dmg.XXXXXX")"
trap 'rm -rf "$STAGE" 2>/dev/null || true' EXIT

echo "==> 准备安装目录"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"

DMG="build/ClearGent-${VERSION}.dmg"
echo "==> 打包 DMG"
rm -f "$DMG" 2>/dev/null || true
hdiutil create -volname "ClearGent" \
               -srcfolder "$STAGE" \
               -ov -format UDZO \
               "$DMG" >/dev/null

echo "==> 完成: $(pwd)/$DMG ($(du -h "$DMG" | awk '{print $1}'))"
