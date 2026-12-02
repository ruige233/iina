#!/bin/bash
#
# 跟随官方新版本，自动把本地补丁重打上去（Guardian，由 LaunchAgent 定期调用）。
#
# 为什么要它：补丁版是 ad-hoc 签名的自定义构建，不能也不该让 Sparkle 更新它 ——
# 官方更新一定会把补丁冲掉（2026-11-30 就这么丢过一次）。所以“跟随官方”搬到外面来做：
# 只要上游发了新 tag，就 rebase 补丁 → 重新构建 → 装回 /Applications。
#
# 幂等：没有新版本时什么都不做，直接退出。
# 安全：rebase 或构建失败会回滚到原来的分支状态，不动 /Applications 里能用的版本。
#
set -uo pipefail

STATE_DIR="$HOME/Library/Application Support/iina-patched"
LOG="$HOME/Library/Logs/iina-patched-update.log"
LOCK="$STATE_DIR/update.lock"
BASE_TAG_FILE="$STATE_DIR/base-tag"
REPO_FILE="$STATE_DIR/repo-path"

mkdir -p "$STATE_DIR" "$(dirname "$LOG")"

# 自解析仓库位置：优先读 state 里的记录，其次按脚本位置推断（在仓库里直接跑时）。
if [ -f "$REPO_FILE" ]; then
  REPO="$(cat "$REPO_FILE")"
else
  REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
fi

log() { printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG"; }
notify() {
  log "通知：$*"
  osascript -e "display notification \"$1\" with title \"IINA 补丁构建\"" 2>/dev/null || true
}
die() { log "中止：$*"; notify "$*"; exit 1; }

# 同一个时刻只允许一个实例跑（构建要十几分钟）。
if ! mkdir "$LOCK" 2>/dev/null; then
  log "已有另一次更新在进行，跳过"
  exit 0
fi
trap 'rmdir "$LOCK" 2>/dev/null' EXIT

cd "$REPO" || die "进不去仓库目录：$REPO"
git remote get-url upstream >/dev/null 2>&1 || git remote add upstream https://github.com/iina/iina.git

[ -f "$BASE_TAG_FILE" ] || die "缺少 ${BASE_TAG_FILE}，请先跑 setup-launchagent.sh"
BASE_TAG="$(cat "$BASE_TAG_FILE")"

# 上游最新的正式版本 tag（取语义版本最大者，忽略 beta/nightly）。
LATEST_TAG="$(git ls-remote --tags --refs upstream 'v*' 2>/dev/null \
  | awk -F/ '{print $NF}' \
  | grep -E '^v[0-9]+(\.[0-9]+){1,2}$' \
  | sort -V | tail -1)"

[ -n "$LATEST_TAG" ] || die "拿不到上游 tag（网络问题？）"
if [ "$LATEST_TAG" = "$BASE_TAG" ]; then
  log "已是最新基线 ${BASE_TAG}，无需操作"
  exit 0
fi
if [ "$(printf '%s\n%s\n' "$BASE_TAG" "$LATEST_TAG" | sort -V | tail -1)" = "$BASE_TAG" ]; then
  log "上游最新 $LATEST_TAG 不高于基线 ${BASE_TAG}，忽略"
  exit 0
fi

# 只在干净的工作树上动手，免得把用户没提交的改动搅进去。
if [ -n "$(git status --porcelain)" ]; then
  die "工作树有未提交改动，先处理好再自动更新"
fi
CURRENT_BRANCH="$(git rev-parse --abbrev-ref HEAD)"
[ "$CURRENT_BRANCH" = "develop" ] || die "当前不在 develop 分支（${CURRENT_BRANCH}），不自动更新"

log "发现上游新版本 ${LATEST_TAG}（当前基线 ${BASE_TAG}），开始重打补丁"
notify "上游发布 ${LATEST_TAG}，正在重打补丁并重新构建…"

PREV_TIP="$(git rev-parse HEAD)"
git fetch --no-tags upstream "refs/tags/$LATEST_TAG:refs/tags/$LATEST_TAG" || die "拉取 $LATEST_TAG 失败"

# 把补丁从旧基线搬到新基线上。
if ! git rebase --onto "$LATEST_TAG" "$BASE_TAG" develop >> "$LOG" 2>&1; then
  git rebase --abort 2>/dev/null
  git reset --hard "$PREV_TIP" >> "$LOG" 2>&1
  die "补丁在新版本 $LATEST_TAG 上冲突，已回滚，需要人工解决"
fi

# 构建失败也不要把新基线写进 state，直接回到原来能用的提交。
if ! "$REPO/other/patched-build/build.sh" >> "$LOG" 2>&1; then
  git reset --hard "$PREV_TIP" >> "$LOG" 2>&1
  die "补丁后的 $LATEST_TAG 构建失败，已回滚到原来的提交"
fi

if ! "$REPO/other/patched-build/install.sh" >> "$LOG" 2>&1; then
  die "构建成功但安装失败，请手动跑 other/patched-build/install.sh"
fi

echo "$LATEST_TAG" > "$BASE_TAG_FILE"
log "完成：已升级到 $LATEST_TAG 并装回 /Applications/IINA.app"
notify "已更新到 ${LATEST_TAG}，补丁已重新打上"
