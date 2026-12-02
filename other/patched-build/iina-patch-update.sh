#!/bin/bash
#
# 跟随官方新版本，自动把本地补丁重打上去（由 LaunchAgent 定时调用）。
#
# 为什么要有它：补丁版是打了本地修改的自定义构建，不能也不该让 Sparkle 更新它 ——
# Sparkle 一旦更新，装上的就是官方包，补丁随之消失（2026-11-30 就这么丢过一次）。
# 所以“跟随官方”搬到外面来做：上游一发新 tag，就在这里的副本里 rebase 补丁 → 重建 → 装回。
#
# 为什么用副本而不是仓库本身：仓库在 ~/Documents 下，而 macOS 的文件保护（TCC）不允许
# launchd 后台进程读 Documents —— 直接操作仓库会得到
#   fatal: Unable to read current working directory: Operation not permitted
# 所以这里维护一份 ~/Library/Application Support/iina-patched/work 的独立克隆，
# 它的上游是 GitHub 上的 fork（develop = 带补丁的分支）。
#
# 幂等：没有新版本时什么都不做。安全：rebase 或构建失败都回滚，不动能用的那份 app。
#
set -uo pipefail

STATE_DIR="$HOME/Library/Application Support/iina-patched"
WORK="$STATE_DIR/work"
LOG="$HOME/Library/Logs/iina-patched-update.log"
LOCK="$STATE_DIR/update.lock"
INSTALLED_TAG_FILE="$STATE_DIR/installed-tag"

mkdir -p "$STATE_DIR" "$(dirname "$LOG")"

log() { printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG"; }
notify() {
  log "通知：$*"
  osascript -e "display notification \"$1\" with title \"IINA 补丁构建\"" 2>/dev/null || true
}
die() { log "中止：$*"; notify "$*"; exit 1; }

if ! mkdir "$LOCK" 2>/dev/null; then
  log "已有另一次更新在进行，跳过"
  exit 0
fi
trap 'rmdir "$LOCK" 2>/dev/null' EXIT

[ -d "$WORK" ] || die "缺少构建副本 $WORK，请跑 other/patched-build/setup-launchagent.sh"
cd "$WORK" || die "进不去 $WORK"

# 上游（官方）最新的正式版本 tag，忽略 beta/nightly。
# 本机走 http://127.0.0.1:1082 的代理，它偶尔会 503，所以重试几次；都失败就安静跳过，
# 下一个周期再来 —— 网络抖动不该弹通知骚扰用户。
LATEST_TAG=""
for attempt in 1 2 3 4; do
  LATEST_TAG="$(git ls-remote --tags --refs upstream 'v*' 2>>"$LOG" \
    | awk -F/ '{print $NF}' \
    | grep -E '^v[0-9]+(\.[0-9]+){1,2}$' \
    | sort -V | tail -1)"
  [ -n "$LATEST_TAG" ] && break
  log "第 ${attempt} 次取上游 tag 失败，20 秒后重试"
  sleep 20
done
if [ -z "$LATEST_TAG" ]; then
  log "取不到上游 tag（代理/网络不通），本次跳过"
  exit 0
fi

INSTALLED_TAG="$(cat "$INSTALLED_TAG_FILE" 2>/dev/null || echo "")"
if [ "$INSTALLED_TAG" = "$LATEST_TAG" ]; then
  log "已经装着 ${LATEST_TAG}，无需操作"
  exit 0
fi

# fork 上的补丁分支是基于哪个 tag（我们的提交直接压在它上面）。
git fetch --no-tags origin develop >> "$LOG" 2>&1 || die "拉取 fork 失败"
git fetch --no-tags upstream "refs/tags/${LATEST_TAG}:refs/tags/${LATEST_TAG}" >> "$LOG" 2>&1 \
  || die "拉取 ${LATEST_TAG} 失败"
# -f：副本里可能有上一轮留下的改动（脚本也会被覆盖），强制对齐到 fork 的分支；
# 未跟踪的 deps/ 与 .build-dd/ 不受影响。
git checkout -f -B patched origin/develop >> "$LOG" 2>&1 || die "检出 patched 分支失败"
FORK_BASE="$(git describe --tags --abbrev=0 origin/develop 2>/dev/null || echo "")"
[ -n "$FORK_BASE" ] || die "无法确定 fork 的基线 tag"

if [ "$FORK_BASE" = "$LATEST_TAG" ]; then
  log "fork 已在 ${LATEST_TAG} 上，但还没装过该版本，重建一次"
else
  log "上游新版本 ${LATEST_TAG}（fork 基线 ${FORK_BASE}），重打补丁"
  notify "上游发布 ${LATEST_TAG}，正在重打补丁并重新构建…"
  PREV_TIP="$(git rev-parse HEAD)"
  if ! git rebase --onto "$LATEST_TAG" "$FORK_BASE" patched >> "$LOG" 2>&1; then
    git rebase --abort 2>/dev/null
    git reset --hard "$PREV_TIP" >> "$LOG" 2>&1
    die "补丁在 ${LATEST_TAG} 上冲突，已回滚，需要人工解决"
  fi
fi

if ! "$WORK/other/patched-build/build.sh" >> "$LOG" 2>&1; then
  die "${LATEST_TAG} 构建失败，仍在使用原来的 app（日志见 $LOG）"
fi
if ! "$WORK/other/patched-build/install.sh" >> "$LOG" 2>&1; then
  die "构建成功但安装失败，请手动跑 other/patched-build/install.sh"
fi

echo "$LATEST_TAG" > "$INSTALLED_TAG_FILE"
log "完成：已升级到 ${LATEST_TAG} 并装回 /Applications/IINA.app"
notify "已更新到 ${LATEST_TAG}，补丁已重新打上"
