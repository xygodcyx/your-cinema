import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'core/theme/app_theme.dart';
import 'core/theme/theme_controller.dart';
import 'core/ui/responsive.dart';
import 'data/db/app_database.dart';
import 'services/app_update_service.dart';
import 'services/background_chart_collector.dart';
import 'services/community_comment_service.dart';
import 'services/crawler_service.dart';
import 'services/danmaku_service.dart';
import 'services/dlna_cast_service.dart';
import 'services/douban_chart_service.dart';
import 'services/download_manager.dart';
import 'services/platforms/platform_sync_service.dart';
import 'services/search_engine.dart';
import 'services/series_auto_download_service.dart';
import 'ui/pages/home_shell.dart';
import 'ui/pages/library_page.dart';
import 'ui/widgets/app_snack_bar.dart';
import 'ui/widgets/update_dialog.dart';

class YourCinemaApp extends StatefulWidget {
  const YourCinemaApp({super.key, this.bootstrap = true});

  final bool bootstrap;

  @override
  State<YourCinemaApp> createState() => _YourCinemaAppState();
}

class _YourCinemaAppState extends State<YourCinemaApp>
    with WidgetsBindingObserver {
  final GlobalKey<ScaffoldMessengerState> _messengerKey =
      GlobalKey<ScaffoldMessengerState>();
  late final ThemeController _themeController;
  late final DoubanChartService _chartService;
  late final MultiSourceSearchEngine _searchEngine;
  late final SourceCrawlerService _crawlerService;
  late final DlnaCastService _castService;
  late final DownloadManager _downloadManager;
  late final SeriesAutoDownloadService _seriesAutoDownloadService;
  late final PlatformSyncService _platformSyncService;
  late final BackgroundChartCollector _backgroundCollector;
  late final CommunityCommentService _commentService;
  late final DanmakuService _danmakuService;
  late final AppUpdateService _updateService;
  StreamSubscription<SeriesUpdateNotice>? _noticeSub;
  StreamSubscription<AppReleaseInfo>? _updateSub;
  StreamSubscription<int?>? _hotPatchSub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _themeController = ThemeController();
    _chartService = DoubanChartService();
    _searchEngine = MultiSourceSearchEngine();
    _crawlerService = SourceCrawlerService();
    _castService = DlnaCastService();
    _commentService = CommunityCommentService();
    _danmakuService = DanmakuService();
    _downloadManager = DownloadManager(
      danmakuService: _danmakuService,
      commentService: _commentService,
    );
    _seriesAutoDownloadService = SeriesAutoDownloadService(
      downloadManager: _downloadManager,
      searchEngine: _searchEngine,
    );
    _noticeSub = _seriesAutoDownloadService.notices.listen((notice) {
      AppSnackBar.showWithMessenger(
        _messengerKey.currentState,
        notice.message,
        actionLabel: '去查看',
        onAction: () => HomeShell.jumpToLibrary(LibrarySection.downloads),
      );
    });
    _platformSyncService = PlatformSyncService(
      searchEngine: _searchEngine,
      seriesAutoDownloadService: _seriesAutoDownloadService,
    );
    _backgroundCollector = BackgroundChartCollector(
      chartService: _chartService,
    );
    _updateService = AppUpdateService();
    _updateSub = _updateService.autoUpdateAvailable.listen((_) {
      final ctx = HomeShell.navigatorKey.currentContext;
      if (ctx != null && ctx.mounted) {
        unawaited(UpdateDialog.show(ctx, allowIgnore: true));
      }
    });
    _hotPatchSub = _updateService.hotPatchReadyStream.listen((patchNum) {
      final label = patchNum != null ? '热更新 #$patchNum 已就绪' : '热更新已就绪';
      AppSnackBar.showWithMessenger(
        _messengerKey.currentState,
        label,
        actionLabel: '重启生效',
        onAction: () => unawaited(_updateService.restartToApplyHotPatch()),
      );
    });

    if (widget.bootstrap) {
      _initAsync();
    }
  }

  Future<void> _initAsync() async {
    await _themeController.init();
    await AppDatabase.instance.ensureDefaultSourcesSeeded();
    await _chartService.ensureSeededFromAsset();
    await _downloadManager.init();
    await _seriesAutoDownloadService.init();
    await _platformSyncService.init();
    unawaited(_updateService.init());
    // 后台静默预热本地拼音搜索引擎索引 + 实时热搜 + 空闲榜单片源预采
    unawaited(_searchEngine.localIndex.ensureBuilt());
    unawaited(
      _searchEngine.hotSearchService.fetchHotSearches().then((snap) {
        _searchEngine.localIndex.boostHotKeywords(
          snap.items.map((e) => e.title).toList(),
        );
      }),
    );
    _backgroundCollector.startWhenIdle();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!widget.bootstrap) return;
    if (state == AppLifecycleState.resumed) {
      _backgroundCollector.setUserBusy(false);
      unawaited(_platformSyncService.triggerAutoSyncIfDue());
      unawaited(_seriesAutoDownloadService.onAppResumed());
      unawaited(_updateService.checkAutoIfDue());
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      _backgroundCollector.setUserBusy(true);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _noticeSub?.cancel();
    _updateSub?.cancel();
    _hotPatchSub?.cancel();
    _backgroundCollector.dispose();
    _themeController.dispose();
    _crawlerService.dispose();
    _castService.dispose();
    _seriesAutoDownloadService.dispose();
    _downloadManager.dispose();
    _platformSyncService.dispose();
    _updateService.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: _themeController),
        Provider.value(value: _chartService),
        Provider.value(value: _searchEngine),
        Provider.value(value: _backgroundCollector),
        Provider.value(value: _commentService),
        Provider.value(value: _danmakuService),
        ChangeNotifierProvider.value(value: _crawlerService),
        ChangeNotifierProvider.value(value: _castService),
        ChangeNotifierProvider.value(value: _downloadManager),
        ChangeNotifierProvider.value(value: _seriesAutoDownloadService),
        ChangeNotifierProvider.value(value: _platformSyncService),
        ChangeNotifierProvider.value(value: _updateService),
      ],
      child: Consumer<ThemeController>(
        builder: (_, themeCtrl, _) => MaterialApp(
          navigatorKey: HomeShell.navigatorKey,
          scaffoldMessengerKey: _messengerKey,
          title: 'Your Cinema',
          debugShowCheckedModeBanner: false,
          scrollBehavior: const DesktopScrollBehavior(),
          theme: AppTheme.light(),
          darkTheme: AppTheme.dark(),
          themeMode: themeCtrl.mode,
          builder: (_, child) => Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: AppSnackBar.handleGlobalPointerDown,
            child: child ?? const SizedBox.shrink(),
          ),
          home: const HomeShell(),
        ),
      ),
    );
  }
}
