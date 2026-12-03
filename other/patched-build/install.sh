#!/bin/bash
#
# 把构建好的补丁版装上 /Applications/IINA.app。
#
# 官方版备份在 ~/Library/Application Support/iina-patched/backups.noindex/IINA-official.app
# （首次安装时自动建立；放 .noindex 目录里是为了不被 Spotlight 索引），想还原就
#   rm -rf /Applications/IINA.app && mv "<备份路径>" /Applications/IINA.app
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
STATE_DIR="$HOME/Library/Application Support/iina-patched"
BACKUPS="$STATE_DIR/backups.noindex"
OFFICIAL="$BACKUPS/IINA-official.app"

# 老位置（/Applications/IINA.app.official）会让 Spotlight 里出现多余的 IINA，迁走。
LEGACY_OFFICIAL="/Applications/IINA.app.official"
if [ -d "$LEGACY_OFFICIAL" ]; then
  mkdir -p "$BACKUPS"
  [ -d "$OFFICIAL" ] || mv "$LEGACY_OFFICIAL" "$OFFICIAL"
  [ -d "$LEGACY_OFFICIAL" ] && rm -rf "$LEGACY_OFFICIAL"
fi

if [ "${1:-}" = "--rebuild" ] || [ ! -d "$SRC" ]; then
  "$HERE/build.sh"
fi

[ -d "$SRC" ] || { echo "错误：没有构建产物 $SRC" >&2; exit 1; }

# 备份官方版：只有当前装的是官方版（有 TeamIdentifier）才备份。
if [ ! -d "$OFFICIAL" ]; then
  team="$(codesign -dv "$DST" 2>&1 | awk -F= '/TeamIdentifier/ {print $2}')"
  if [ -n "$team" ] && [ "$team" != "not set" ]; then
    echo "备份官方版到 $OFFICIAL"
    mkdir -p "$BACKUPS"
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
