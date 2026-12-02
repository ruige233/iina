#!/bin/bash
#
# 把构建好的补丁版装上 /Applications/IINA.app。
#
# 官方版保留在 /Applications/IINA.app.official（首次安装时自动建立），想还原就
#   rmdir /Applications/IINA.app && mv /Applications/IINA.app.official /Applications/IINA.app
#
# 用法：
#   ./install.sh            构建（若产物已存在则跳过）后安装
#   ./install.sh --rebuild  强制重新构建
#
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
SRC="$ROOT/.build-dd/Build/Products/Release/IINA.app"
DST="/Applications/IINA.app"
OFFICIAL="/Applications/IINA.app.official"

if [ "${1:-}" = "--rebuild" ] || [ ! -d "$SRC" ]; then
  "$HERE/build.sh"
fi

[ -d "$SRC" ] || { echo "错误：没有构建产物 $SRC" >&2; exit 1; }

# 备份官方版：只有当前装的是官方版（有 TeamIdentifier）才备份。
if [ ! -d "$OFFICIAL" ]; then
  team="$(codesign -dv "$DST" 2>&1 | awk -F= '/TeamIdentifier/ {print $2}')"
  if [ -n "$team" ] && [ "$team" != "not set" ]; then
    echo "备份官方版到 $OFFICIAL"
    rm -rf "$OFFICIAL"
    ditto "$DST" "$OFFICIAL"
  fi
fi

echo "退出 IINA…"
osascript -e 'quit app "IINA"' 2>/dev/null || true
sleep 1

echo "安装到 $DST"
rm -rf "$DST"
ditto "$SRC" "$DST"

codesign --verify --deep --strict "$DST" && echo "签名校验通过"
open "$DST"
echo "已安装并启动：${DST}（$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$DST/Contents/Info.plist") $(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$DST/Contents/Info.plist")）"
