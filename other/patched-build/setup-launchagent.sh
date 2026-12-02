#!/bin/bash
#
# 一次性安装：把守护脚本放到 ~/Library/Application Support/iina-patched/，
# 并加载 LaunchAgent 让它每天检查一次官方新版本。
#
# 卸载：bash setup-launchagent.sh --uninstall
#
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
STATE_DIR="$HOME/Library/Application Support/iina-patched"
LABEL="com.ruige233.iina-patched-update"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
UID_NUM="$(id -u)"

if [ "${1:-}" = "--uninstall" ]; then
  launchctl bootout "gui/$UID_NUM/$LABEL" 2>/dev/null || true
  rm -f "$PLIST"
  echo "已卸载 LaunchAgent（$STATE_DIR 里的脚本与状态保留）"
  exit 0
fi

mkdir -p "$STATE_DIR" "$HOME/Library/LaunchAgents"

# 当前基线 = 补丁现在压在上面的那个官方 tag。
BASE_TAG="$(git -C "$ROOT" describe --tags --abbrev=0 HEAD 2>/dev/null || true)"
if [ -z "$BASE_TAG" ]; then
  echo "警告：HEAD 上没有 tag，无法确定基线；请手动写入 $STATE_DIR/base-tag" >&2
else
  echo "$BASE_TAG" > "$STATE_DIR/base-tag"
fi
echo "$ROOT" > "$STATE_DIR/repo-path"
cp "$HERE/iina-patch-update.sh" "$STATE_DIR/iina-patch-update.sh"
chmod +x "$STATE_DIR/iina-patch-update.sh"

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
echo "已安装并加载 ${LABEL}（每天 11:30 检查一次，登录时也检查）"
echo "基线 ${BASE_TAG}，仓库 $ROOT"
echo "日志：$HOME/Library/Logs/iina-patched-update.log"
