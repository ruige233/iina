#!/bin/bash
#
# 探测器（由 LaunchAgent 每天/每次登录调用）：只判断「官方有没有发新版本」。
#
# 判断出有新版本时它自己**不**构建，而是交给终端去做：
#   open -a Terminal iina-patch-update-run.command
#
# 为什么必须绕这一圈：xcodebuild 在 launchd 直接拉起的进程里必然失败 ——
# 准备 script build phase 时报 `error: Operation not permitted (1)`
# （iina 的两条 Copy 脚本 + Sparkle 的一条，正好一个阶段一条），
# 换 DerivedData、清环境变量、直接调 xcrun 都一样；换由 Aqua 会话里的终端去跑就正常。
# 所以探测器只做廉价的 git ls-remote，真正的 rebase + 构建 + 安装都在终端窗口里跑。
#
# 幂等：已经装着最新 tag 就什么都不做。
#
set -uo pipefail

STATE_DIR="$HOME/Library/Application Support/iina-patched"
WORK="$STATE_DIR/work"
LOG="$HOME/Library/Logs/iina-patched-update.log"
LOCK="$STATE_DIR/update.lock"
INSTALLED_TAG_FILE="$STATE_DIR/installed-tag"
FAILED_TAG_FILE="$STATE_DIR/failed-tag"
WORKER="$STATE_DIR/iina-patch-update-run.command"

mkdir -p "$STATE_DIR" "$(dirname "$LOG")"

log() { printf '%s [探测] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG"; }

[ -d "$WORK" ] || { log "缺少构建副本 ${WORK}，请跑 other/patched-build/setup-launchagent.sh"; exit 0; }

# 上游最新正式版本 tag（忽略 beta/nightly）。本机走 127.0.0.1:1082 代理，偶尔 503，
# 重试两次即可 —— 失败就安静等下一个周期，网络抖动不该打扰用户。
LATEST_TAG=""
for attempt in 1 2; do
  LATEST_TAG="$(git -C "$WORK" ls-remote --tags --refs upstream 'v*' 2>>"$LOG" \
    | awk -F/ '{print $NF}' \
    | grep -E '^v[0-9]+(\.[0-9]+){1,2}$' \
    | sort -V | tail -1)"
  [ -n "$LATEST_TAG" ] && break
  log "第 ${attempt} 次取上游 tag 失败"
  sleep 15
done
[ -n "$LATEST_TAG" ] || { log "取不到上游 tag（代理/网络不通），本次跳过"; exit 0; }

INSTALLED_TAG="$(cat "$INSTALLED_TAG_FILE" 2>/dev/null || echo "")"
if [ "$INSTALLED_TAG" = "$LATEST_TAG" ]; then
  log "已装着 ${LATEST_TAG}，无需操作"
  exit 0
fi

# 同一版本刚失败过就别每小时重来一次（终端窗口会烦人），隔 24 小时再试。
if [ "$(cat "$FAILED_TAG_FILE" 2>/dev/null || echo "")" = "$LATEST_TAG" ]; then
  MTIME="$(stat -f %m "$FAILED_TAG_FILE" 2>/dev/null || echo 0)"
  if [ $(( $(date +%s) - MTIME )) -lt 86400 ]; then
    log "${LATEST_TAG} 上次更新失败，24 小时内不重试"
    exit 0
  fi
fi

# 终端里那个工人可能还在跑（构建要几分钟）。锁超过 3 小时视为残留。
if [ -d "$LOCK" ]; then
  MTIME="$(stat -f %m "$LOCK" 2>/dev/null || echo 0)"
  if [ $(( $(date +%s) - MTIME )) -lt 10800 ]; then
    log "更新进程仍在运行，本次跳过"
    exit 0
  fi
  rmdir "$LOCK" 2>/dev/null || true
fi

[ -x "$WORKER" ] || { log "缺少可执行的 ${WORKER}，请重跑 setup-launchagent.sh"; exit 0; }

log "发现新版本 ${LATEST_TAG}（当前 ${INSTALLED_TAG:-未知}），在终端里启动更新"
open -a Terminal "$WORKER"
