# Your Cinema

基于 Flutter Material 3 编写的开源 Android 本地影视聚合与播放客户端。

## 功能

- **权威榜单与多风格片单**：内置豆瓣 Top 250（完整 250 部）、最近热门电影/剧集、海外口碑与美/英/日/韩高分榜，以及情侣必看、亲子必看、个人成长、高分纪录片、哲思、小众另类、恐怖、喜剧、悬疑反转、烧脑神作、科幻穿越等 33 个真实豆瓣与公认片单，支持下拉实时刷新与本地 SQLite 缓存。
- **多线程搜索与流媒体真实测速**：并发检索自定义资源站并在 Isolate 中解析；不自动污染片库，支持一键手动「加入片库」；支持对 HLS 首片 `.ts` 与直链视频进行真实 TTFB / 吞吐测速，将最快、最不易卡顿的来源自动排在最前。
- **多平台「想看」自动同步选优**：支持绑定 **豆瓣**（Rexxar 官方接口 + RSS 降级）、**Bangumi**、**TMDB**、**Trakt**、**Letterboxd**；在外部平台标记「想看」后，切回应用或定时自动爬取全源、并发测速并锁定最快片源存入本地片库。
- **自定义资源库爬取**：支持 MacCMS v10 JSON/XML 源站增删改查、测速、JSON 批量导入/导出，以及按时间、关键词与页数并发采集入库。
- **播放、局域网投屏与离线下载**：内置 Android 原生 ExoPlayer 播放器；纯 Dart UPnP/DLNA 局域网投屏（含 Android `MulticastLock` 与本地 HTTP Range 媒体服务，支持在线流与离线文件投屏）；支持 MP4 断点续传与 HLS `.m3u8` 6 线程并发切片离线下载。

## 环境与构建

需要 Flutter SDK（Dart `^3.14.0`）、Android SDK（`minSdk 24`）及 JDK 17+。

```bash
flutter pub get
flutter analyze
flutter test
flutter build apk --release
```

如需重新拉取豆瓣公开接口更新内置榜单快照（`assets/data/curated_charts.json`）：

```bash
python3 tools/fetch_curated_charts.py
```

## 自定义资源站 JSON 格式

在应用内「源站 → 导入 JSON」粘贴如下数组即可批量导入 MacCMS v10 兼容源：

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
2. 榜单与「想看」元数据来自豆瓣、Bangumi、TMDB、Trakt、Letterboxd 等第三方公开接口，版权归原平台所有。
3. 第三方资源接口由用户自行配置与维护，请严格遵守所在地区法律法规及版权规定，仅限个人学习与合法用途，由此产生的一切法律责任由使用者自行承担。
