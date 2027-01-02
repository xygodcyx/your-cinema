import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'core/theme/app_theme.dart';
import 'core/theme/theme_controller.dart';
import 'core/ui/responsive.dart';
import 'data/db/app_database.dart';
import 'data/models/media_models.dart';
import 'services/app_update_service.dart';
import 'services/celebrity_service.dart';
import 'services/community_comment_service.dart';
import 'services/crawler_service.dart';
import 'services/danmaku_service.dart';
import 'services/dlna_cast_service.dart';
import 'services/douban_chart_service.dart';
import 'services/download_manager.dart';
import 'services/local_media_server.dart';
import 'services/platforms/platform_sync_service.dart';
import 'services/search_engine.dart';
import 'services/series_auto_download_service.dart';
import 'ui/pages/home_shell.dart';
import 'ui/pages/library_page.dart';
import 'ui/widgets/app_snack_bar.dart';
import 'ui/widgets/swipe_navigation.dart';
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
  late final CommunityCommentService _commentService;
  late final CelebrityService _celebrityService;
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
    _searchEngine = MultiSourceSearchEngine(chartService: _chartService);
    _crawlerService = SourceCrawlerService();
    _castService = DlnaCastService();
    _commentService = CommunityCommentService();
    _celebrityService = CelebrityService();
    _danmakuService = DanmakuService();
    _downloadManager = DownloadManager(
      danmakuService: _danmakuService,
      commentService: _commentService,
    );
    LocalMediaServer.instance.catalogProvider = () => [
          for (final group in _downloadManager.groupedTasks)
            for (final t in group.tasks)
              if (t.status == DownloadStatus.completed &&
                  t.localPath.trim().isNotEmpty)
                LanShareEntry(
                  title: t.videoTitle,
                  episodeTitle: DownloadManager.cleanDisplayEpisodeName(
                    t.episodeTitle,
                  ),
                  localPath: t.localPath,
                  coverUrl: t.coverUrl,
                  sourceName: t.sourceName,
                ),
        ];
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
    _updateService = AppUpdateService();
    _updateSub = _updateService.autoUpdateAvailable.listen((_) {
      final ctx = HomeShell.navigatorKey.currentContext;
      if (ctx != null && ctx.mounted) {
        unawaited(UpdateDialog.show(ctx, allowIgnore: true));
      }
    });
    _hotPatchSub = _updateService.hotPatchReadyStream.listen(
      _presentHotPatchReady,
    );

    if (widget.bootstrap) {
      _initAsync();
    }
  }

  void _presentHotPatchReady(int? patchNum) {
    var attempts = 0;
    void tryPresent() {
      if (!mounted || !_updateService.hasHotPatchReady) return;
      final ctx = HomeShell.navigatorKey.currentContext;
      if (ctx != null && ctx.mounted) {
        unawaited(UpdateDialog.show(ctx, allowIgnore: false));
        return;
      }
      final messenger = _messengerKey.currentState;
      if (messenger != null && messenger.mounted) {
        final label = patchNum != null ? '热更新 #$patchNum 已就绪' : '热更新已就绪';
        AppSnackBar.showWithMessenger(
          messenger,
          label,
          duration: const Duration(seconds: 12),
          actionLabel: '重启生效',
          onAction: () => unawaited(_updateService.restartToApplyHotPatch()),
        );
        return;
      }
      if (attempts++ < 30) {
        WidgetsBinding.instance.addPostFrameCallback((_) => tryPresent());
        WidgetsBinding.instance.scheduleFrame();
      }
    }

    WidgetsBinding.instance.addPostFrameCallback((_) => tryPresent());
  }

  Future<void> _initAsync() async {
    // 所有互不依赖的初始化任务并行执行，避免启动时逐项串行等待
    final dbPrepare = Future.wait([
      AppDatabase.instance.ensureDefaultSourcesSeeded(),
      AppDatabase.instance.purgeLegacyDynamicCache(),
    ]);
    final hotSearch = _searchEngine.hotSearchService.fetchHotSearches().then(
      (snap) {
        _searchEngine.localIndex.boostHotKeywords(
          snap.items.map((e) => e.title).toList(),
        );
      },
    );
    await Future.wait([
      _themeController.init(),
      dbPrepare,
      _updateService.init(),
      _searchEngine.localIndex.ensureBuilt(),
      hotSearch,
      _downloadManager.init(),
      _seriesAutoDownloadService.init(),
      _platformSyncService.init(),
    ]);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!widget.bootstrap) return;
    if (state == AppLifecycleState.resumed) {
      _downloadManager.onAppResumed();
      unawaited(_platformSyncService.triggerAutoSyncIfDue());
      unawaited(_seriesAutoDownloadService.onAppResumed());
      unawaited(_updateService.checkAutoIfDue());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _noticeSub?.cancel();
    _updateSub?.cancel();
    _hotPatchSub?.cancel();
    _themeController.dispose();
    _crawlerService.dispose();
    _castService.dispose();
    _seriesAutoDownloadService.dispose();
    _downloadManager.dispose();
    _platformSyncService.dispose();
    _updateService.dispose();
    unawaited(LocalMediaServer.instance.stop());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: _themeController),
        Provider.value(value: _chartService),
        Provider.value(value: _searchEngine),
        Provider.value(value: _commentService),
        Provider.value(value: _celebrityService),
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
          navigatorObservers: [appRouteObserver],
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
