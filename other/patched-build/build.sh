#!/bin/bash
#
# 构建带本地补丁的 IINA（需要 Xcode，本机 27.2 已验证）。
#
# 产物：<repo>/.build-dd/Build/Products/Release/IINA.app
# 只做构建，不碰 /Applications；安装见 install.sh。
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"

# 1. dylib 与 youtube-dl 不进仓库（100MB+），首次构建时从机器上已有的官方 app 复制。
#    官方下载源 https://iina.io/dylibs/* 已失效（403/404），只能用这个办法。
DYLIB_SRC=""
OFFICIAL_BACKUP="$HOME/Library/Application Support/iina-patched/backups.noindex/IINA-official.app"
for cand in "$OFFICIAL_BACKUP" /Applications/IINA.app.official /Applications/IINA.app; do
  if [ -d "$cand/Contents/Frameworks" ]; then
    DYLIB_SRC="$cand/Contents/Frameworks"
    break
  fi
done
if [ -z "$DYLIB_SRC" ]; then
  echo "错误：找不到可复制的 dylib 来源（$OFFICIAL_BACKUP、/Applications/IINA.app.official 或 /Applications/IINA.app）" >&2
  exit 1
fi

mkdir -p deps/lib deps/executable
# 直接把官方 app 的 Frameworks 里所有 dylib 都复制过来：pbxproj 里的文件名写法不一致
# （有的加引号、有的靠 -l 参数），逐个匹配容易漏（luajit 就这么漏过），全量更省事也更稳。
copied=0
for src in "$DYLIB_SRC"/*.dylib; do
  name="$(basename "$src")"
  if [ ! -f "deps/lib/$name" ]; then
    cp "$src" "deps/lib/$name"
    copied=$((copied + 1))
  fi
done
if [ ! -f deps/executable/youtube-dl ]; then
  cp "$(dirname "$DYLIB_SRC")/MacOS/youtube-dl" deps/executable/youtube-dl
  copied=$((copied + 1))
fi
chmod +x deps/executable/youtube-dl
[ "$copied" -gt 0 ] && echo "已从 $DYLIB_SRC 补齐 $copied 个构建依赖"

# 2. SwiftPM 要在 ~/Library/Caches 下写 manifest 诊断文件，目录不存在会直接失败（exit 74）。
mkdir -p "$HOME/Library/Caches/org.swift.swiftpm/manifests/ManifestLoading"

# 3. 构建。derivedData 与 SourcePackages 都放在仓库内，避免写 ~/Library/Developer。
xcodebuild -project iina.xcodeproj -scheme iina -configuration Release \
  -derivedDataPath "$ROOT/.build-dd" \
  -clonedSourcePackagesDirPath "$ROOT/.build-dd/SourcePackages" \
  -skipPackagePluginValidation -skipMacroValidation \
  build

APP="$ROOT/.build-dd/Build/Products/Release/IINA.app"
echo "构建完成：$APP"
echo "版本：$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist") ($(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist"))"
