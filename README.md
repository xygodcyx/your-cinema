<p>
  <img src="assets/icon/app_icon_rounded.png" width="64" height="64" alt="Your Cinema Icon" />
</p>

# Your Cinema

基于 Flutter Material 3 编写的开源多端（Android / macOS / Windows）本地影视聚合与播放客户端。

## 功能

- **权威榜单与主题片单**：内置豆瓣 Top 250（完整 250 部）、最近热门电影/剧集、海外口碑与美/英/日/韩高分榜，以及情侣必看、亲子必看、个人成长、高分纪录片、哲思、小众另类、恐怖、喜剧、悬疑反转、烧脑神作等 33 个真实榜单与片单；支持页内直接切换分类、下拉实时刷新与空闲后台静默预采。
- **高级本地搜索引擎与实时热搜**：独立搜索页自动弹起键盘并防遮挡；内置本地 Isolate 拼音/首字母/同音错字/跳字/编辑距离引擎与热度优先排序，拼音与错字自动联想展开为标准中文片名后再检索远端源站；支持可刷新的外部实时热搜与手动加入片库；支持对视频流真实测速并将最快、不易卡顿的来源排在最前。
- **多平台「想看」自动同步选优**：支持绑定 **豆瓣**、**Bangumi**、**TMDB**、**Trakt**、**Letterboxd**；在外部平台标记「想看」后，切回应用或定时自动爬取全源、测速并锁定最快片源入库。
- **自定义源站管理与采集**：内置 16 个已验证示例源，支持增删改查、测速、批量导入导出及按时间/关键词/页数并发采集。
- **播放、局域网投屏与离线下载**：内置 Android 原生播放器；纯 Dart 局域网投屏（支持在线流与离线文件）；支持 MP4 断点续传与 HLS `.m3u8` 6 线程并发离线下载。

## 环境与构建

支持 Android（`minSdk 24`）、macOS 与 Windows 桌面端；需要 Flutter SDK（Dart `^3.14.0`）。

```bash
flutter pub get
flutter analyze
flutter test
```

### 一键打包发布与三端热更新（Android / macOS / Windows）

```bash
# 本地打包（macOS 自动打 Android APK/AAB + macOS DMG/ZIP）
./scripts/release.sh

# 仅打 Android Release（arm64 APK / universal APK / AAB）
./scripts/release.sh --targets android

# 发布整包底座版本（推送 vX.Y.Z 触发 GitHub Actions 三端打包；配置 SHOREBIRD_TOKEN 后自动内置热更新引擎）
./scripts/release.sh --version 1.5.0 --publish

# 日常改动 Dart / UI 逻辑后，直接推送三端 Shorebird 增量热更新补丁（免重装，重启生效）
# 注意：Shorebird 补丁不包含 assets/ 资源变更，改动资源或图标时请发新的底座版本
./scripts/release.sh --patch
```

首次启用 Shorebird 三端热更新：

```bash
# 1. 安装并登录 Shorebird CLI
curl --proto '=https' --tlsv1.2 https://raw.githubusercontent.com/shorebirdtech/install/main/install.sh -sSf | bash
shorebird login

# 2. 在仓库根目录初始化真实 app_id（写入 shorebird.yaml 后提交）
shorebird init --force

# 3. 生成 CI Token 并写入 GitHub Repository Secrets -> SHOREBIRD_TOKEN
shorebird login:ci
```

Android 正式签名（确保跨版本覆盖安装与端内自动更新不断签名；未配置时自动回退 debug 签名）：

```bash
# 首次生成本地固定密钥（写入 gitignore 的 android/key.properties 与 upload-keystore.jks）
./scripts/setup_android_signing.sh
# 输出需写入 GitHub Actions Secrets 的 4 项配置值
./scripts/setup_android_signing.sh --print-secrets
```

Windows 本地打包：

```powershell
.\scripts\release.ps1 -Targets windows
```

如需重新拉取豆瓣公开接口更新内置榜单快照（`assets/data/curated_charts.json`）：

```bash
python3 tools/fetch_curated_charts.py
```

## 自定义片源导入格式

在应用内「源站 → 批量导入」粘贴如下数组即可批量导入：

```json
[
  {
    "name": "自定义源名称",
    "apiUrl": "https://example.com/api.php/provide/vod/",
    "format": "auto",
    "priority": 10,
    "enabled": true
  }
]
```

## 开源协议与免责声明

本项目基于 **MIT License** 开源（仓库：`https://github.com/xygodcyx/your-cinema`）。

1. 本软件仅为本地开源客户端工具，不内置、不托管、不分发任何音视频内容。
2. 榜单、热搜与「想看」元数据来自豆瓣、Bangumi、TMDB、Trakt、Letterboxd 等第三方公开接口，版权归原平台所有。
3. 第三方资源接口由用户自行配置与维护，请严格遵守所在地区法律法规及版权规定，仅限个人学习与合法用途，由此产生的一切法律责任由使用者自行承担。
