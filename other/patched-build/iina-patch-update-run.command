#!/bin/bash
#
# 工人（在终端窗口里跑）：跟随官方新版本，把本地补丁重打上去，重建并装回 /Applications。
#
# 它不是被 launchd 直接调用的 —— 而是由 iina-patch-update.sh 探测到新版本后
# 用 `open -a Terminal` 放进来跑。原因：xcodebuild 在 launchd 拉起的进程里必然在
# 准备 script build phase 时报 `error: Operation not permitted (1)`，在终端里跑则完全正常。
#
# 为什么要有这个机制：补丁版是打了本地修改的自定义构建，不能也不该让 Sparkle 更新它 ——
# Sparkle 一旦更新，装上的就是官方包，补丁随之消失（2026-11-30 就这么丢过一次）。
# 所以「跟随官方」搬到 app 外面来做：上游一发新 tag，就在这里 rebase 补丁 → 重建 → 装回。
#
# 为什么用副本而不是仓库本身：仓库在 ~/Documents 下，macOS 的 TCC 不允许 launchd
# 后台进程读 Documents —— 直接操作仓库会得到
#   fatal: Unable to read current working directory: Operation not permitted
# 所以这里维护一份 ~/Library/Application Support/iina-patched/work 的独立克隆，
# 它的 origin 是 GitHub 上的 fork（develop = 带补丁的分支）。
#
# 幂等：没有新版本时什么都不做。安全：rebase 或构建失败都回滚，不动能用的那份 app。
#
set -uo pipefail

STATE_DIR="$HOME/Library/Application Support/iina-patched"
WORK="$STATE_DIR/work"
LOG="$HOME/Library/Logs/iina-patched-update.log"
LOCK="$STATE_DIR/update.lock"
INSTALLED_TAG_FILE="$STATE_DIR/installed-tag"
FAILED_TAG_FILE="$STATE_DIR/failed-tag"

mkdir -p "$STATE_DIR" "$(dirname "$LOG")"

# 同时写日志和终端屏幕：终端窗口是给人看的，日志是事后查的。
log() { printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG"; }
say() { log "$*"; printf '%s\n' "$*"; }
notify() {
  log "通知：$*"
  osascript -e "display notification \"$1\" with title \"IINA 补丁构建\"" 2>/dev/null || true
}
die() {
  log "中止：$*"
  # 记下失败的版本，探测器 24 小时内不会再把终端窗口弹出来。
  [ -n "${LATEST_TAG:-}" ] && echo "$LATEST_TAG" > "$FAILED_TAG_FILE"
  notify "$*"
  echo
  echo "✗ $*"
  echo "  完整日志：$LOG"
  exit 1
}

# 锁：防止两个终端窗口同时重建。超过 3 小时的锁视为上一轮异常退出后残留。
if ! mkdir "$LOCK" 2>/dev/null; then
  MTIME="$(stat -f %m "$LOCK" 2>/dev/null || echo 0)"
  if [ $(( $(date +%s) - MTIME )) -lt 10800 ]; then
    say "已有另一次更新在进行，本次退出"
    exit 0
  fi
  rmdir "$LOCK" 2>/dev/null || true
  mkdir "$LOCK" 2>/dev/null || { say "拿不到锁 $LOCK"; exit 0; }
fi
trap 'rmdir "$LOCK" 2>/dev/null' EXIT

echo "IINA 补丁构建 · $(date '+%Y-%m-%d %H:%M:%S')"
echo

[ -d "$WORK" ] || die "缺少构建副本 ${WORK}，请跑 other/patched-build/setup-launchagent.sh"
cd "$WORK" || die "进不去 $WORK"

# 上游（官方）最新的正式版本 tag，忽略 beta/nightly。
# 本机 git 走 http://127.0.0.1:1082 的代理，它偶尔 503，所以重试几次。
LATEST_TAG=""
for attempt in 1 2 3 4; do
  LATEST_TAG="$(git ls-remote --tags --refs upstream 'v*' 2>>"$LOG" \
    | awk -F/ '{print $NF}' \
    | grep -E '^v[0-9]+(\.[0-9]+){1,2}$' \
    | sort -V | tail -1)"
  [ -n "$LATEST_TAG" ] && break
  say "第 ${attempt} 次取上游 tag 失败，20 秒后重试"
  sleep 20
done
[ -n "$LATEST_TAG" ] || die "取不到上游 tag（代理/网络不通），本次放弃"

INSTALLED_TAG="$(cat "$INSTALLED_TAG_FILE" 2>/dev/null || echo "")"
if [ "$INSTALLED_TAG" = "$LATEST_TAG" ]; then
  say "已经装着 ${LATEST_TAG}，无需操作"
  exit 0
fi
say "当前装着 ${INSTALLED_TAG:-未知}，上游最新 ${LATEST_TAG}"

# fork 上的补丁分支是基于哪个 tag（我们的提交直接压在它上面）。
say "拉取 fork 与 ${LATEST_TAG} …"
git fetch --no-tags origin develop >> "$LOG" 2>&1 || die "拉取 fork 失败"
git fetch --no-tags upstream "refs/tags/${LATEST_TAG}:refs/tags/${LATEST_TAG}" >> "$LOG" 2>&1 \
  || die "拉取 ${LATEST_TAG} 失败"
# -f：副本里可能有上一轮留下的改动（脚本也会被覆盖），强制对齐到 fork 的分支；
# 未跟踪的 deps/ 与 .build-dd/ 不受影响。
git checkout -f -B patched origin/develop >> "$LOG" 2>&1 || die "检出 patched 分支失败"
FORK_BASE="$(git describe --tags --abbrev=0 origin/develop 2>/dev/null || echo "")"
[ -n "$FORK_BASE" ] || die "无法确定 fork 的基线 tag"

if [ "$FORK_BASE" = "$LATEST_TAG" ]; then
  say "fork 已在 ${LATEST_TAG} 上，但还没装过该版本，重建一次"
else
  say "上游新版本 ${LATEST_TAG}（fork 基线 ${FORK_BASE}），重打补丁 …"
  notify "上游发布 ${LATEST_TAG}，正在重打补丁并重新构建…"
  PREV_TIP="$(git rev-parse HEAD)"
  if ! git rebase --onto "$LATEST_TAG" "$FORK_BASE" patched >> "$LOG" 2>&1; then
    git rebase --abort 2>/dev/null
    git reset --hard "$PREV_TIP" >> "$LOG" 2>&1
    die "补丁在 ${LATEST_TAG} 上冲突，已回滚，需要人工解决"
  fi
  say "补丁重打完成"
fi

say "构建中（几分钟，日志 ${LOG}）…"
if ! "$WORK/other/patched-build/build.sh" >> "$LOG" 2>&1; then
  die "${LATEST_TAG} 构建失败，仍在使用原来的 app（日志见 ${LOG}）"
fi

say "安装到 /Applications/IINA.app …"
if ! "$WORK/other/patched-build/install.sh" >> "$LOG" 2>&1; then
  die "构建成功但安装失败，请手动跑 $WORK/other/patched-build/install.sh"
fi

echo "$LATEST_TAG" > "$INSTALLED_TAG_FILE"
rm -f "$FAILED_TAG_FILE"
say "✓ 完成：已升级到 ${LATEST_TAG}，补丁已重新打上并装回 /Applications/IINA.app"
notify "已更新到 ${LATEST_TAG}，补丁已重新打上"
echo "这个窗口可以关掉了。"
