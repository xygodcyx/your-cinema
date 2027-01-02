# 构建、正式签名与 CI/CD 说明

## 1. 常用脚本

| 脚本 | 用途 |
|---|---|
| `scripts/release.sh` | macOS / Linux 发布脚本：`--patch` 推送三端热更新补丁；`--version X.Y.Z --publish` 仅在原生/插件改动时发布新底座包 |
| `scripts/release.ps1` | Windows 发布脚本：`-Patch` 推热更新补丁；`-Version X.Y.Z -Publish` 发整包底座 |
| `scripts/generate_release_notes.sh [tag]` | 生成「上一 `v*` Release Tag → 当前 Release」之间的全部非合并 commit 更新日志 |
| `scripts/setup_android_signing.sh` | 生成本地正式 Android 签名密钥（gitignored），支持 `--print-secrets`、`--copy-base64`、`--fingerprint` |
| `tools/fetch_curated_charts.py` | 重新拉取真实榜单快照写入 `assets/data/curated_charts.json` |

## 2. 版本号同步机制

运行 `./scripts/release.sh --version X.Y.Z` 时会自动完成：
1. 更新 `pubspec.yaml` 的 `version: X.Y.Z+<build+1>`；
2. 同步更新 `lib/core/app_version.dart` 中的 `kFallbackAppVersion = 'X.Y.Z'`；
3. 本地和 CI 打包均传入 `--dart-define=APP_VERSION=X.Y.Z`；运行时优先读原生包版本（Android `PackageManager` / macOS `Bundle.main`），其次读 `APP_VERSION`，最后兜底 `kFallbackAppVersion`。

## 3. Android 正式签名（防覆盖安装冲突与系统拦截）

- `android/app/build.gradle.kts` 优先读取 `android/key.properties`（或环境变量 `ANDROID_KEYSTORE_PATH`、`ANDROID_STORE_PASSWORD`、`ANDROID_KEY_ALIAS`、`ANDROID_KEY_PASSWORD`），启用 `v2 + v3` 正式签名；未配置时自动回退 `debug` 签名，确保开源 fork 用户零配置可编译。
- GitHub Actions 通过以下 4 个 Repository Secrets 还原固定密钥库，构建完成后在 `if: always()` 中清理临时文件：
  - `ANDROID_KEY_ALIAS`
  - `ANDROID_STORE_PASSWORD`
  - `ANDROID_KEY_PASSWORD`
  - `ANDROID_KEYSTORE_BASE64`

## 4. GitHub Actions 工作流（精简省额度设计）

### 日常 CI（`.github/workflows/android.yml`）
- 仅在 `main` 推送/PR 且非文档/脚本/`chore(release):` 提交时触发。
- 配置 `concurrency: cancel-in-progress: true`，只跑 `flutter pub get` + `flutter analyze` + `flutter test`（约 45 秒），不做全量 APK 编译。

### 多端底座发版（`.github/workflows/release.yml`）
- **仅在修改原生代码（`android/`、`macos/`、`windows/`）、新增原生插件或升级 Flutter 版本时使用**（推送 `v*` tag，或手动 `workflow_dispatch` 指定 `targets`）。
- 检测到 `SHOREBIRD_TOKEN` 与真实 `shorebird.yaml` 时自动通过 `shorebird release` 构建含热更新引擎的底座包：
  - **Android**：`shorebird release android --artifact apk`（产出 `android-universal.apk`）；无 Shorebird 时回退 split-per-abi APK。
  - **macOS**：同时产出 `.zip`（端内自动更新优先使用，免挂 DMG）与 `.dmg`（首次拖拽安装）。
  - **Windows**：产出 `windows-x64.zip`（支持 UTF-16LE `-EncodedCommand` + 就绪握手防闪退覆盖重启）。
- **Release 产物与日志**：`publish-release` 使用 `fetch-depth: 0` 调用 `scripts/generate_release_notes.sh` 生成两次 Release 间的完整 commit 日志作为 GitHub Release body，并附带 `SHA256SUMS.txt` 供端内更新器校验完整性。

### 三端热更新补丁（`.github/workflows/hotfix.yml`）
- **日常改动 Dart 代码（`lib/`）、UI 或片源逻辑时默认走此通道**，不要升 `pubspec.yaml` 版本号，也不要运行 `--publish`。
- 触发方式：提交代码后执行 `./scripts/release.sh --patch`（或 `.\scripts\release.ps1 -Patch`），推送 `patch-*` tag 触发三端热更新。
- **先校验后发布**：`hotfix.yml` 的 `verify` job 会先执行 `flutter pub get / analyze / test`，未通过时不会构建、上传或发布任何 Shorebird 补丁；`promote-stable` 也要求 `verify` 成功。
- **补丁全量累计**：Shorebird 每个补丁都是相对底座 release 的完整代码差异（不是相对上一个补丁），当前提交包含底座以来的全部提交；即使之前某次改动未成功发布，下一次补丁也会自动包含它。工作流使用全局并发组取消过期构建，`patch-key` 固定为当前 commit SHA，且 `promote-stable` 只发布本次提交的 staging 补丁，绝不回退发布旧补丁。
- **客户端生效保障**：应用冷启动、切回前台、应用内每 3 分钟轮询及失败指数退避重试都会检查热更新；已落盘待重启的补丁在启动时也会立即弹出重启提示，重启后由 Shorebird 引擎在下次进程启动时生效。
- **自动执行要求**：AI 助手每次完成任务后都必须自动提交、推送 `origin/main` 并执行 `--patch` 推送热更新补丁 tag，无需询问用户确认；纯文档或配置任务同样执行，日常改动不要升级 `pubspec.yaml` 版本号，也不要运行 `--publish`。如果本地/CI 校验失败，修复后再重新推送补丁 tag，未通过 `verify` 的 tag 不会发布到 Shorebird。
- 注意：Shorebird 补丁无法包含 `assets/` 资源变更（Windows 等桌面端的图标字体子集资源也不会随补丁更新），工作流虽使用 `--allow-asset-diffs` 允许携带 Dart 代码继续发布，但资源本身不会随补丁生效；若需要下发新的资源/字体/图标，请发布新的底座版本（`assets/` 变更会被视为需要发整包）。
- 注意：`--publish` 与 `--patch` 二选一，绝不要在刚推完 `vX.Y.Z` 底座包时连着推 `--patch`（底座包尚未构建完成且本身已包含最新代码）。
