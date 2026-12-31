# 构建、正式签名与 CI/CD 说明

## 1. 常用脚本

| 脚本 | 用途 |
|---|---|
| `scripts/release.sh` | macOS / Linux 本地打包，或 `--version X.Y.Z --publish` 升版提交并推 tag 触发三端云端发版 |
| `scripts/release.ps1` | Windows 本地打包或 `-Version X.Y.Z -Publish` 发版 |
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

### 多端发版（`.github/workflows/release.yml`）
- 触发方式：推送 `v*` tag（三端全打），或手动 `workflow_dispatch` 指定 `targets`（`all` / `android` / `macos` / `windows`）按需单端发布以节省 macOS（10x）与 Windows（2x）额度。
- **Android**：启用 `gradle/actions/setup-gradle@v4` 缓存，单次构建 `--split-per-abi --target-platform android-arm64,android-arm`（产出 `arm64-v8a` + `armeabi-v7a`）。
- **macOS**：仅产出 `.dmg`（同时支持首次拖拽安装与端内静默挂载热更新）。
- **Windows**：产出 `windows-x64.zip`（同时支持便携运行与端内等待 PID 覆盖重启热更新）。
- **Release 产物与日志**：`publish-release` 使用 `fetch-depth: 0` 调用 `scripts/generate_release_notes.sh` 生成两次 Release 间的完整 commit 日志作为 GitHub Release body，并附带 `SHA256SUMS.txt` 供端内更新器校验完整性。
