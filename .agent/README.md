# AI 协作入口（Your Cinema）

本目录存放面向 AI 编程助手的仓库上下文、架构索引与强约束规范。修改代码前建议按需查阅：

- [ARCHITECTURE.md](ARCHITECTURE.md)：目录结构、核心数据流、SQLite 表结构、原生 MethodChannel 清单与常见改动定位。
- [CONVENTIONS.md](CONVENTIONS.md)：UI 文案/动效/桌面适配规范、业务不变量、测试避坑与安全红线。
- [RELEASE_AND_CI.md](RELEASE_AND_CI.md)：版本号同步、Android 正式签名、GitHub Actions 流程与发版脚本说明。

## 项目概览

- **定位**：基于 Flutter Material 3 编写的开源多端（Android / macOS / Windows）本地影视聚合与播放客户端（MIT License，`https://github.com/xygodcyx/your-cinema`）。
- **技术栈**：Flutter + Dart `^3.14.0`、`provider` 状态管理、`sqflite` / `sqflite_common_ffi` 本地 SQLite（WAL 模式）、`dio` 网络、`video_player` + `video_player_win` 播放、`pinyin` 本地拼音检索。
- **核心原则**：数据本地优先、无后台依赖、不内置/托管任何音视频内容、所有排行榜与想看数据均为真实公开接口数据。

> 强制要求：以后所有任务（功能、修复、文档、配置等）完成后直接提交并推送到 `origin/main`，随后自动执行 `./scripts/release.sh --patch`（Windows 为 `./scripts/release.ps1 -Patch`）推送热更新补丁 tag，无需询问用户确认，禁止 `--force`。

## 提交前必跑检查

```bash
# 1. 静态分析与全量测试（必须全部通过）
flutter --no-version-check analyze
flutter --no-version-check test

# 2. UI 文案硬检查（lib/ui/ 下禁止出现中文间隔号 `·`）
! grep -rn "·" lib/ui/

# 3. 涉及原生或脚本改动时的额外校验
swiftc -parse macos/Runner/MainFlutterWindow.swift
bash -n scripts/*.sh
# Android 改动时（macOS 指向 Android Studio JBR）：
# JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home" ./android/gradlew -p android :app:compileDebugKotlin --no-daemon
```
