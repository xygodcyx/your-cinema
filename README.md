# Your Cinema

基于 Flutter Material 3 编写的开源 Android 本地优先影视聚合与播放客户端。

## 功能

- **权威榜单与多风格片单**：内置豆瓣 Top 250（完整 250 部）、最近热门电影/剧集、海外口碑与美/英/日/韩高分榜，以及情侣必看、亲子必看、个人成长、高分纪录片、哲思、小众另类、恐怖、喜剧、悬疑反转、烧脑、科幻穿越、犯罪黑帮、动画神作等 33 个真实豆瓣/公认片单，支持下拉实时刷新与本地 SQLite 缓存。
- **多线程极速搜索与即搜即存**：先返回本地 SQLite 命中，再并发检索全部已启用自定义资源站；Isolate 后台解析，流式展示结果、来源站名与响应耗时，并自动批量写入本地数据库。
- **自定义资源库爬取**：支持 MacCMS v10 JSON/XML 协议资源站增删改查、测速、JSON 导入/导出，以及按时间范围、关键词和页数并发采集入库。
- **播放、局域网投屏与离线下载**：内置 Android 原生 ExoPlayer 播放器（选集、切源、倍速、进度续播、横屏全屏）；纯 Dart UPnP/DLNA 局域网投屏（含 Android `MulticastLock` 与本地 HTTP 媒体服务，支持在线流与离线文件投屏）；支持 MP4 断点续传与 HLS `.m3u8` 6 线程并发切片离线下载。

## 环境与构建

需要 Flutter SDK（Dart `^3.14.0`）、Android SDK（`minSdk 24`）及 JDK 17+。

```bash
flutter pub get
flutter analyze
flutter test
flutter build apk --release
```

如需更新内置真实榜单快照（从豆瓣公开接口重新生成 `assets/data/curated_charts.json`）：

```bash
python3 tools/fetch_curated_charts.py
```

## 自定义资源站 JSON 格式

在应用内「源站 → 导入 JSON」粘贴如下结构即可批量导入 MacCMS v10 兼容源：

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

## 协议与说明

MIT License。本项目仅作为开源客户端工具，不托管任何音视频内容；用户自行配置第三方接口并承担相应合规责任。
