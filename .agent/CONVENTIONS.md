# 开发约束、交互规范与避坑清单

修改任何代码或 UI 时必须严格遵守以下约束，避免回退已解决的体验问题与 CI 故障。

## 1. UI 与文案红线

- **极简自解释文案**：按钮与标签保持 2–4 字，不堆叠说明性副标题、引导废话或营销套话，不向用户暴露技术细节（如「分片」「切片」「源站代号」「Isolate」「SQLite」等）。
- **严禁使用 `·` 分隔符**：`lib/ui/` 下禁止出现 `·`（改用双空格或独立胶囊），提交前用 `! grep -rn "·" lib/ui/` 校验。
- **配色与动效克制**：纯色 M3 风格、明确边界与留白；禁止滥用大面积渐变、霓虹发光、漂浮呼吸动画或整页慢速错峰渐入。动效仅用于明确交互反馈（`100–220ms`，`Curves.easeOutCubic`，复用 `lib/ui/widgets/tactile_widgets.dart` 中的 `TactilePress` / `SmoothCollapse`）。
- **全局提示统一走 `AppSnackBar`**：严禁直接调用 `ScaffoldMessenger.of(context).showSnackBar(...)`。必须使用 `AppSnackBar.show(...)` 或 `AppSnackBar.showWithMessenger(...)`，确保新提示立即覆盖旧提示、点击空白处立即关闭、短窗口去重以及 `messenger.mounted` 安全校验。
- **消除空态闪现**：所有异步加载视图在数据未就绪前必须展示 `LoadingProgressBar` + 骨架屏（`Skeleton*`），禁止首帧先闪「暂无数据」再刷出内容。
- **下载提示与卡片文案清洗**：展示单集/电影下载提示或单条下载卡片时，一律经 `DownloadManager.cleanDisplayEpisodeName` / `formatEnqueuedMessage` 过滤 `TC`、`HD中字`、`正片`、`抢先版` 等源站代号。
- **宽屏桌面端适配**：宽屏阈值以 `lib/core/ui/responsive.dart` 为准（`>= 840px` 侧边栏与限宽居中、`>= 920px` 播放器双栏分屏），禁止把手机端单栏或底部导航拉成 1400px 宽条。

## 2. 业务逻辑不变量

- **尊重用户手动选源**：用户点击某条来源线路后（`_userSelectedSourceKey != null`），后台流式采源或手动测速均不得擅自切走当前选中线路；未手动选源时才默认跟随最快/达标线路。
- **严格防错配**：榜单/想看查源必须经过 `MultiSourceSearchEngine.scoreChartCandidateMatch` 校验（豆瓣 ID / 年份 / 续集号 / 主创），无匹配时宁可提示「暂未找到可播片源」，绝不张冠李戴成同名老片。
- **禁止伪造数据**：所有榜单、片单、热搜、评论、弹幕均来自真实公开接口或真实快照 `assets/data/curated_charts.json`，不得手写编造或代码随机生成假片单。
- **手动入库原则**：搜索结果默认只存内存，不自动写入「已存」片库；需用户手动点击「加入片库」才将 `in_library` 置为 `1`。
- **同片锁定单源下载**：同一影片多集离线下载必须锁定同一 `sourceName`，避免跨源画质/集数不一致；切换源前须先删除旧下载。
- **通知去重**：追片自动下载通知必须经过「已存在过滤 + 归一化集数签名 + `NativeBridge` 10 分钟窗口」三层去重。

## 3. 测试与 CI 避坑（Linux `ubuntu-latest`）

1. **禁止依赖运行宿主 OS**：CI 在 `ubuntu-latest`（Linux）运行，而开发机可能是 macOS。涉及平台资产匹配的测试必须显式传入 `platformOverride`（如 `AppUpdateService(platformOverride: 'macos')`）。
2. **禁止在测试里写死当前版本号**：发版脚本会自动递增 `pubspec.yaml` 与 `kFallbackAppVersion`，断言更新弹窗版本文案时必须读取 `svc.currentVersion`（目标版本用 `v99.0.0` 等高位虚拟号）。
3. **Widget 测试中使用真实 `HttpServer`**：必须把 `HttpServer.bind`、`Dio` 请求和 `server.close(force: true)` 包在 `tester.runAsync(...)` + `HttpOverrides.runWithHttpOverrides(...)` 中，并在 `pumpWidget` 前关闭服务，防止 `FakeAsync` 挂起。
4. **`AppSnackBar` 测试必须隔离状态与时钟**：在 `setUp`/`tearDown` 中调用 `AppSnackBar.reset()` 并注入确定性 `AppSnackBar.clockMs`，避免跨测试残留已销毁的 `ScaffoldMessengerState` 或真实墙钟抖动。
5. **所有 `flutter` 命令加 `--no-version-check`**：避免离线或慢网下被版本检测阻塞。

## 4. 开源安全与 Git 规范

- 严禁在代码中硬编码任何个人账号密码、Token、Cookie、私钥或签名密码。
- 严禁提交 `.env`、`android/key.properties`、`*.jks`、`*.keystore`、`*.db`、`dist/`。
- **所有任务完成后直接提交、推送并自动发布热更新补丁**：无论功能、修复、测试、文档还是配置改动，验证完成后都必须直接 `git commit` 并 `git push origin main`，随后自动执行 `./scripts/release.sh --patch`（Windows 为 `./scripts/release.ps1 -Patch`）推送 `patch-*` tag，无需再询问用户确认；日常任务禁止修改 `pubspec.yaml` 版本号，禁止使用 `--force`。
- 功能/模块独立时拆分为清晰、可独立回退的 commit（中文 Conventional Commits，如 `feat(...)`、`fix(...)`、`chore(...)`）。
