# 打了本地补丁的 IINA：构建、安装、自动跟随官方新版本

这个目录解决的问题只有一句话：**让"带本地修改的 IINA"既能用，又不会因为官方更新而丢掉修改，并且官方发新版本时能自动把补丁重打上去。**

本机已装好一套（`/Applications/IINA.app` = 打过补丁的 1.5.2，守护 LaunchAgent 已加载）。下面是它怎么工作、出问题怎么查。

---

## 为什么不能靠 Sparkle

补丁版是 ad-hoc 签名的自定义构建。Sparkle 对它只有两种可能：

- **能更新** → 装上的就是官方包，补丁当场消失（2026-11-30 已经这样丢过一次：`/Applications/IINA.app` 变成官方 1.5.2，`InitialWindowController` 的改动全没了）。
- **不能更新** → 等于没有自动更新，而且"检查更新…"会报一个看不懂的签名错误。

所以本补丁做了两件事：

1. **在 app 里关掉 Sparkle**（`AppDelegate.swift`）：`feedURLString` 指向不存在的域名，启动时把「自动检查更新」「自动下载」关掉，并把菜单里的「检查更新…」换成一句说明。
2. **把"跟随官方"搬到外面**：`iina-patch-update.sh` 定时检查上游 tag，有新版本就在终端里 rebase 补丁 → 重新构建 → 装回 `/Applications`。

---

## 日常用法

```bash
# 只构建，产物在 <repo>/.build-dd/Build/Products/Release/IINA.app
./other/patched-build/build.sh

# 构建 + 装到 /Applications/IINA.app（官方版自动备份到 ~/Library/Application Support/iina-patched/backups.noindex/IINA-official.app）
./other/patched-build/install.sh
./other/patched-build/install.sh --rebuild     # 强制重新构建

# 装一次守护（建克隆副本 + 加载 LaunchAgent，每天 11:30 与每次登录检查）
./other/patched-build/setup-launchagent.sh
./other/patched-build/setup-launchagent.sh --uninstall
```

改完代码想立刻看到效果：`install.sh` 即可（有产物时不会重建，改了源码记得 `--rebuild`）。

---

## 自动跟随是怎么实现的

```
LaunchAgent (com.ruige233.iina-patched-update, 每天 11:30 + 登录时)
  └─ iina-patch-update.sh（探测器，只做廉价判断）
       ├─ git ls-remote upstream 'v*'           取官方最新正式 tag（失败重试 2 次）
       ├─ 和 installed-tag 比                    一样 → 直接退出，什么都不做
       └─ open -a Terminal iina-patch-update-run.command
            └─ iina-patch-update-run.command（工人，在终端窗口里跑）
                 ├─ 拉 fork 与 <新tag>
                 ├─ 在 work/ 副本里
                 │    git checkout -B patched origin/develop      fork 上的补丁分支
                 │    git rebase --onto <新tag> <旧tag> patched    补丁搬到新基线上
                 ├─ work/other/patched-build/build.sh             xcodebuild
                 └─ install.sh                                    装回 /Applications
```

**为什么拆成两个？** `xcodebuild` 在 launchd 直接拉起的进程里必然失败：准备 script build phase 时报 `error: Operation not permitted (1)`（`iina` 的两条 Copy 脚本 + Sparkle 的一条，正好一个阶段一条）。换 `-derivedDataPath`、清环境变量、直接调 `/usr/bin/xcrun xcodebuild`、甚至让 launchd 自己跑 `sandbox-exec` 都试过，只有**由 Aqua 会话里的终端去跑**才正常。所以探测器只做 `git ls-remote`，真正的构建交给 `open -a Terminal` 打开的窗口跑 —— 顺带也让人看得见进度。

终端窗口在检查到新版本时才会出现（官方发正式版才发生，几个月一次），跑完保留输出，看一眼关掉即可。

- **`work/` 是独立克隆**（`~/Library/Application Support/iina-patched/work`，上游是 `origin/develop`）。必须这样：仓库本体在 `~/Documents` 下，而 TCC 不允许 launchd 后台进程读 `Documents`，直接操作仓库会得到 `fatal: Unable to read current working directory: Operation not permitted`。
- **rebase 失败或构建失败一律回滚**，`/Applications` 里能用的那一份不动，只发一条通知让你人工处理。
- 状态文件：`~/Library/Application Support/iina-patched/installed-tag`（记住已经装好的是哪个 tag）、`failed-tag`（刚失败的 tag，探测器 24 小时内不再弹终端）、`update.lock`（防并发，超过 3 小时视为残留）。
- 日志：`~/Library/Logs/iina-patched-update.log`（脚本）、`~/Library/Logs/iina-patched-update.launchd.log`（launchd 的 stdout/stderr）。

**注意 fork 本身不会自动更新**：守护只在本地副本里 rebase，不往 GitHub 推。所以 `ruige233/iina` 上的 `develop` 仍停留在最后一次手动推送的基线，这是有意的（推送需要你的凭据，后台任务不该碰）。想让远端跟上，手动 `git fetch upstream && git rebase --onto <新tag> <旧tag> develop && git push`。

---

## 构建需要的两样东西（都不进仓库）

| 东西 | 从哪来 |
|---|---|
| `deps/lib/*.dylib`（43 个，约 106MB） | `build.sh` 自动从 `~/Library/Application Support/iina-patched/backups.noindex/IINA-official.app`（或已装 app）复制。官方下载源 `https://iina.io/dylibs/*` 已失效（403/404） |
| `deps/executable/youtube-dl` | 同上，从 app 的 `Contents/MacOS/youtube-dl` 复制 |

两个路径都写进了 `.git/info/exclude`（本地忽略，不产生要 rebase 的 `.gitignore` 改动）。

---

## 踩过的坑

- **SwiftPM 缓存目录**：`xcodebuild` 解析依赖时要在 `~/Library/Caches/org.swift.swiftpm/manifests/ManifestLoading` 写 `.dia`，目录不存在直接 `exit 74`。`HOME=` 覆盖没用（Xcode 走 passwd 解析），只能 `mkdir -p`（`build.sh` 里已经做了）。同理 DerivedData 放在仓库内（`-derivedDataPath .build-dd`），不写 `~/Library/Developer`。
- **变量后面紧跟全角标点会报 unbound variable**：`set -u` 下 `$DST（已安装…）` 会被当成名为 `DST（` 的变量；一律写 `${DST}（…）`。守护脚本就被这条绊过一次：`say "构建中（几分钟，日志 $LOG）…"` 里的 `$LOG）` 让工人在构建前一刻以 `LOG\357\274\211: unbound variable` 静默退出，日志里看不出所以然（错误只在终端窗口里）。
- **`--deep` 签名会污染嵌套 bundle**：手工签名时代（`other/clt-build/`）踩过；现在 `xcodebuild` 按 `Deployment.xcconfig` 的 `CODE_SIGN_IDENTITY = -` 自己处理，不用手签。
- **`set -u` + bash 3.2**：没有 `mapfile`，循环读文件用 `while IFS= read -r`。

---

## 与 `other/clt-build/` 的关系

`clt-build/` 是**没有 Xcode 时**的手工构建链（自己跑 swiftc、手工展开 `@State`、手写 asset 符号、复用官方 app 的 dylib 与 nib）。本机现在有 Xcode 27.2，走 `xcodebuild` 更省事也更可靠，所以 `patched-build/` 是主路径：

- 有 Xcode → `patched-build/`（`xcodebuild`）
- 没有 Xcode → `clt-build/`（仍可用，只是慢且脆弱）

---

## 出问题怎么查

```bash
# 守护最近做了什么
tail -30 ~/Library/Logs/iina-patched-update.log

# LaunchAgent 状态
launchctl print "gui/$(id -u)/com.ruige233.iina-patched-update" | grep -E "state|last exit"

# 手动跑一次（在终端里，可看 stderr）——探测器只判断，动手的是下面那个
bash ~/Library/Application\ Support/iina-patched/iina-patch-update.sh
bash ~/Library/Application\ Support/iina-patched/iina-patch-update-run.command

# 现在装的是哪个版本、谁签的
plutil -p /Applications/IINA.app/Contents/Info.plist | grep -E "ShortVersion|CFBundleVersion"
codesign -dv /Applications/IINA.app 2>&1 | grep TeamIdentifier   # not set = 我们的 ad-hoc 构建

# 还原成官方版
rm -rf /Applications/IINA.app && mv "$HOME/Library/Application Support/iina-patched/backups.noindex/IINA-official.app" /Applications/IINA.app
```
