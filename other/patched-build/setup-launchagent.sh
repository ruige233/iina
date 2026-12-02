#!/bin/bash
#
# 一次性安装：建立“自动跟随官方新版本”的守护。
#
#   1. 在 ~/Library/Application Support/iina-patched/work 建一份 fork 的克隆
#      （放这里是因为 TCC 不让后台进程读 ~/Documents）
#   2. 装 iina-patch-update.sh（探测器）与 iina-patch-update-run.command（工人），
#      加 LaunchAgent，每天 11:30 + 每次登录检查一次
#
# 卸载：bash setup-launchagent.sh --uninstall
#
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
STATE_DIR="$HOME/Library/Application Support/iina-patched"
WORK="$STATE_DIR/work"
LABEL="com.ruige233.iina-patched-update"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
UID_NUM="$(id -u)"

if [ "${1:-}" = "--uninstall" ]; then
  launchctl bootout "gui/$UID_NUM/$LABEL" 2>/dev/null || true
  rm -f "$PLIST"
  echo "已卸载 LaunchAgent（$STATE_DIR 里的副本与脚本保留）"
  exit 0
fi

mkdir -p "$STATE_DIR" "$HOME/Library/LaunchAgents"

# 1. 构建副本：fork 的独立克隆。
ORIGIN_URL="$(git -C "$ROOT" remote get-url origin)"
if [ ! -d "$WORK/.git" ]; then
  echo "克隆 $ORIGIN_URL 到 $WORK"
  git clone --branch develop "$ORIGIN_URL" "$WORK"
  git -C "$WORK" remote add upstream https://github.com/iina/iina.git
else
  git -C "$WORK" remote set-url origin "$ORIGIN_URL"
  git -C "$WORK" remote get-url upstream >/dev/null 2>&1 \
    || git -C "$WORK" remote add upstream https://github.com/iina/iina.git
  echo "复用已有副本 $WORK"
fi

# 1b. 把主仓库已经解析好的 SwiftPM 依赖缓存复制给副本：
#     首次构建就不用联网解析（本机走 127.0.0.1:1082 的代理，偶尔 503 会让解析失败）。
if [ ! -d "$WORK/.build-dd/SourcePackages" ] && [ -d "$ROOT/.build-dd/SourcePackages" ]; then
  mkdir -p "$WORK/.build-dd"
  ditto "$ROOT/.build-dd/SourcePackages" "$WORK/.build-dd/SourcePackages"
  echo "已把依赖包缓存复制给副本"
fi

# 2. 记录当前已安装的版本，避免下次白跑一次构建。
INSTALLED="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' /Applications/IINA.app/Contents/Info.plist 2>/dev/null || true)"
TAG=""
if [ -n "$INSTALLED" ] && git -C "$WORK" ls-remote --tags upstream "refs/tags/v${INSTALLED}" 2>/dev/null | grep -q .; then
  TAG="v${INSTALLED}"
fi
if [ -n "$TAG" ]; then
  echo "$TAG" > "$STATE_DIR/installed-tag"
  echo "当前已装 ${INSTALLED}，记为 ${TAG}"
else
  echo "警告：装着的版本 (${INSTALLED:-未知}) 对应不上任何 tag，下次运行会重建一次" >&2
  rm -f "$STATE_DIR/installed-tag"
fi

# 3. 铺脚本 + LaunchAgent。
#    探测器跑在 launchd 里（只做 git ls-remote）；真正的构建放在终端窗口里跑，
#    因为 xcodebuild 在 launchd 拉起的进程里会在 script build phase 报
#    `error: Operation not permitted (1)`，在终端里跑则正常。
cp "$HERE/iina-patch-update.sh" "$STATE_DIR/iina-patch-update.sh"
cp "$HERE/iina-patch-update-run.command" "$STATE_DIR/iina-patch-update-run.command"
chmod +x "$STATE_DIR/iina-patch-update.sh" "$STATE_DIR/iina-patch-update-run.command"

cat > "$PLIST" <<PLISTEOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/bash</string>
    <string>$STATE_DIR/iina-patch-update.sh</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>StartCalendarInterval</key>
  <dict>
    <key>Hour</key>
    <integer>11</integer>
    <key>Minute</key>
    <integer>30</integer>
  </dict>
  <key>StandardOutPath</key>
  <string>$HOME/Library/Logs/iina-patched-update.launchd.log</string>
  <key>StandardErrorPath</key>
  <string>$HOME/Library/Logs/iina-patched-update.launchd.log</string>
</dict>
</plist>
PLISTEOF

launchctl bootout "gui/$UID_NUM/$LABEL" 2>/dev/null || true
launchctl bootstrap "gui/$UID_NUM" "$PLIST"
echo "已安装并加载 ${LABEL}（每天 11:30 与每次登录检查）"
echo "日志：$HOME/Library/Logs/iina-patched-update.log"
