# 代码架构与模块索引

## 1. 目录职责

| 路径 | 职责 |
|---|---|
| `lib/main.dart`, `lib/app.dart` | 应用入口、`Provider` 依赖装配、生命周期钩子（启动/切回前台触发同步、追片检查、更新检测）、全局 `AppSnackBar` 点击空白关闭监听 |
| `lib/core/app_version.dart` | 兜底版本号 `kFallbackAppVersion`（由 release 脚本同步）、`--dart-define=APP_VERSION` 与 GitHub 仓库常量 |
| `lib/core/platform/native_bridge.dart` | 跨端原生桥接（`com.xygodcyx.your_cinema/native`）：锁屏常亮、组播锁、系统音量/亮度、通知及去重、版本/ABI 读取、安装包安装与重启、macOS 全屏 |
| `lib/core/theme/` | Material 3 浅/深色主题与持久化切换 |
| `lib/core/ui/responsive.dart` | 响应式断点（`desktopWidth = 840`、`wideDesktopWidth = 1120`、`playerSplitWidth = 920`）、鼠标拖拽滚动 `DesktopScrollBehavior`、`ResponsiveCenter` |
| `lib/data/db/app_database.dart` | SQLite 单例（`your_cinema.db`，`_dbVersion = 6`，WAL 模式）与全部 CRUD |
| `lib/data/models/` | 纯数据模型：`video_models`、`source_models`、`chart_models`、`media_models`、`platform_models`、`community_models` |
| `lib/data/charts/chart_catalog.dart` | 33 个权威榜单与主题片单定义（对应 `assets/data/curated_charts.json`） |
| `lib/services/` | 核心业务服务（见下方模块映射） |
| `lib/ui/pages/` | 8 个页面：`home_shell`、`discover_page`、`library_page`、`sources_page`、`search_page`、`chart_detail_page`、`video_detail_page`、`player_page` |
| `lib/ui/widgets/` | 复用控件：`app_snack_bar`、`loading_progress_bar`、`skeleton`、`tactile_widgets`、`update_dialog`、`danmaku_overlay`、`danmaku_settings_panel`、`episode_picker_section`、`community_reviews_section`、`cast_sheet`、`video_meta_card`、`poster_image`、`player_gesture_math`、`about_disclaimer_sheet` |
| `android/app/src/main/` | `MainActivity.kt`、`AndroidManifest.xml`、`res/xml/file_paths.xml`（APK `FileProvider`） |
| `macos/Runner/` | `MainFlutterWindow.swift`（通知、版本、DMG 静默覆盖重启、全屏）、`AppDelegate.swift`、`*.entitlements`（已关闭 app-sandbox 以支持端内自更新） |
| `scripts/`, `tools/` | 跨端打包、提交日志生成、Android 正式签名、榜单离线抓取脚本 |

## 2. 核心服务与改动定位

### 2.1 搜索、流式采源与真实流测速
- `lib/services/search_engine.dart` (`MultiSourceSearchEngine`)
  - `search(...)`：本地 Isolate 索引（拼音/首字母/错字/跳字）→ 联想展开中文片名 → 多源并发检索 → 实时增量 `Stream<SearchProgressEvent>`，结果按「关键词相关度 + 热度为主，速度次要加权」排序。
  - `resolvePlayableForChartEntry(...)`：用于详情页/想看同步/追片待上线。每返回一条严格匹配源即触发 `onPartial` 实时展示；同时并发轻探测已返回线路，一旦命中达标快源（带宽 ≥ `800 KB/s` 且首包 ≤ `1500 ms`）立即置顶并在收齐备用源或短暂宽限后提前截断慢源。
  - `scoreChartCandidateMatch(...)`：严格核验豆瓣 ID、年份（±1 年）、续集编号、导演/主演交集，宁缺毋滥，严禁将无源新片错配成同名老片。
- `lib/services/stream_speed_tester.dart` (`StreamSpeedTester`)：对 HLS 首片 `.ts` 或直链前 256KB 实测 TTFB 与真实带宽，支持 `stopOnExpectedSpeed` 达标即停与同分保序。
- `lib/services/local_search_index.dart`：Isolate 构建与检索本地拼音/模糊索引。
- `lib/services/maccms_client.dart`：苹果 CMS JSON/XML 兼容解析，支持 `ids` 精确单条查询。

### 2.2 播放器、弹幕、去广告与评论
- `lib/ui/pages/player_page.dart`：移动竖屏/全屏 + 桌面（`>= 920px`）左侧影院区/右侧信息分栏；支持手势（左亮右系统音量、横滑快进、长按倍速、右侧居中锁定）、键盘快捷键（`Space`/`←`/`→`/`↑`/`↓`/`L`/`F`/`Esc`）与鼠标悬停显控。
- `lib/services/hls_ad_cleaner.dart` + `lib/services/local_media_server.dart`：自动识别并剔除 HLS 异源/不连续广告切片，通过本地回环虚拟 `.m3u8` 代理播放，并输出时间轴映射供弹幕校准。
- `lib/services/danmaku_service.dart` + `lib/ui/widgets/danmaku_overlay.dart` + `danmaku_settings_panel.dart`：聚合 B站/爱奇艺/腾讯/芒果公开弹幕，在线播放实时拉取不落盘，仅离线下载按需压缩保存于 SQLite，支持独立设置面板与时间偏移校准。
- `lib/services/community_comment_service.dart`：实时拉取公开短评、长评全文、影片简介与剧集单集标题（仅离线下载按需保留本地备份）。
- `lib/services/image_cache_service.dart`：仅管理静态图片资源（海报、头像）的磁盘与内存缓存统计与清理，不缓存动态业务数据。
- `lib/data/models/video_models.dart` (`HtmlCleaner.cleanSynopsis` / `pickBetterSynopsis`)：统一清洗简介中的 HTML 实体、不可见控制符、装饰符号、占位刷屏与重复词句。
- `lib/services/dlna_cast_service.dart`：纯 Dart SSDP 发现 + SOAP AVTransport 局域网投屏（兼容在线与本地离线文件）。

### 2.3 离线下载与追片自动下载
- `lib/services/download_manager.dart`：MP4 断点续传与 HLS 6 线程并发下载（自动剔除广告切片、预扫已缓存分片防止续传归零、下载时同步拉取离线弹幕/短评、失败自动重试）。同一影片多集自动合并并锁定单一 `sourceName`。
- `lib/services/series_auto_download_service.dart`：支持连载剧集与无片源「待上线」影片订阅；启动/切回前台/15 分钟后台轮询检测，发现上线或新集自动入列下载、同步更新「想看」状态，并通过三层签名去重发送本地与系统通知。

### 2.4 影视平台「想看」同步
- `lib/services/platforms/platform_adapters.dart`：`miniprogram`（自建「一日影单」小程序 `/api/watch/later`、`/api/auth/login`、`/api/auth/me`）、`douban`、`bangumi`、`tmdb`、`trakt`、`letterboxd`。
- `lib/services/platforms/platform_sync_service.dart`：启动/切回前台（60s 冷却）/15 分钟增量同步；小程序「想看」新增条目自动加入「追片」（有源锁最快源，无源挂起「待上线」），远端移出同步清理「想看」列表。

### 2.5 GitHub Release 端内热更新
- `lib/services/app_update_service.dart` + `lib/ui/widgets/update_dialog.dart`：自动检测 GitHub `/releases/latest`（6 小时冷却、支持「忽略此版」），直接展示 Release 日志（两次 Release 间全部 commit），按平台与 ABI 匹配资产、校验 `SHA256SUMS.txt` 后拉起原生安装（Android `FileProvider`、macOS 静默挂载 DMG 替换 `.app` 并重启、Windows 等待 PID 退出后解压覆盖并重启）。

## 3. SQLite 数据库表（`_dbVersion = 6`）

表定义均位于 `lib/data/db/app_database.dart`：
1. `videos`（影片主表，保存用户手动入库与离线/追片/历史关联元数据，不再做后台静默预采缓存）
2. `video_sources`（已入库或同步影片的线路记录；详情页实时获取最新线路）
3. `collect_sources`（自定义与预设苹果 CMS 源站）
4. `chart_items`（历史遗留表，启动时自动清理；榜单改为实时拉取，静态快照 `assets/data/curated_charts.json` 仅作离线兜底与拼音词库）
5. `watch_history`（播放进度，按 `video_id` 唯一）
6. `favorites`（收藏预留表）
7. `search_history`（最近搜索）
8. `downloads`（离线下载任务，按 `task_key` 唯一）
9. `platform_accounts`（已绑定外部影视平台账号/Token）
10. `platform_sync_items`（外部平台「想看」同步条目）
11. `video_comments`（仅保存离线下载影片的短评/长评备份，在线浏览实时拉取）
12. `danmaku_cache`（仅保存离线下载影片的 zlib 压缩弹幕备份，在线播放实时拉取）
13. `series_subscriptions`（追片自动下载订阅规则）

> 升级表结构必须递增 `_dbVersion` 并在 `_onUpgrade` 中使用幂等/增量 SQL，严禁破坏已有本地数据。

## 4. 原生 MethodChannel 清单（`com.xygodcyx.your_cinema/native`）

| 方法名 | Android (`MainActivity.kt`) | macOS (`MainFlutterWindow.swift`) | Windows (`native_bridge.dart`) |
|---|---|---|---|
| `acquireMulticastLock` / `releaseMulticastLock` | `WifiManager.MulticastLock` | 忽略 | 忽略 |
| `setKeepScreenOn` | `FLAG_KEEP_SCREEN_ON` | 忽略 | 忽略 |
| `getSystemVolume` / `setSystemVolume` | `AudioManager.STREAM_MUSIC` | 回退播放器音量 | 回退播放器音量 |
| `getScreenBrightness` / `setScreenBrightness` / `resetScreenBrightness` | `window.attributes.screenBrightness` | 暗层回退 | 暗层回退 |
| `requestNotificationPermission` / `showNotification` | `NotificationManager` + 13+ 权限 | `UNUserNotificationCenter` | 忽略 |
| `getAppInfo` | `PackageManager` + `SUPPORTED_ABIS` | `Bundle.main` + arch | `--dart-define=APP_VERSION` 兜底 |
| `installUpdatePackage` | `FileProvider` + 未知来源权限跳转 | 后台脚本挂载 DMG 替换 `.app` 重启 | PowerShell 等 PID 解压覆盖重启 |
| `setFullscreen` | `SystemChrome` | `NSWindow.toggleFullScreen` | 窗口内全屏 |
| `openUrl` | `Intent.ACTION_VIEW` | `NSWorkspace.shared.open` | `cmd /c start` |
