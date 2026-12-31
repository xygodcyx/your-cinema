import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'core/theme/app_theme.dart';
import 'core/theme/theme_controller.dart';
import 'data/db/app_database.dart';
import 'services/crawler_service.dart';
import 'services/dlna_cast_service.dart';
import 'services/douban_chart_service.dart';
import 'services/download_manager.dart';
import 'services/platforms/platform_sync_service.dart';
import 'services/search_engine.dart';
import 'ui/pages/home_shell.dart';

class YourCinemaApp extends StatefulWidget {
  const YourCinemaApp({super.key, this.bootstrap = true});

  final bool bootstrap;

  @override
  State<YourCinemaApp> createState() => _YourCinemaAppState();
}

class _YourCinemaAppState extends State<YourCinemaApp>
    with WidgetsBindingObserver {
  late final ThemeController _themeController;
  late final DoubanChartService _chartService;
  late final MultiSourceSearchEngine _searchEngine;
  late final SourceCrawlerService _crawlerService;
  late final DlnaCastService _castService;
  late final DownloadManager _downloadManager;
  late final PlatformSyncService _platformSyncService;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _themeController = ThemeController();
    _chartService = DoubanChartService();
    _searchEngine = MultiSourceSearchEngine();
    _crawlerService = SourceCrawlerService();
    _castService = DlnaCastService();
    _downloadManager = DownloadManager();
    _platformSyncService = PlatformSyncService(searchEngine: _searchEngine);

    if (widget.bootstrap) {
      _initAsync();
    }
  }

  Future<void> _initAsync() async {
    await _themeController.init();
    await AppDatabase.instance.ensureDefaultSourcesSeeded();
    await _downloadManager.init();
    await _platformSyncService.init();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && widget.bootstrap) {
      unawaited(_platformSyncService.triggerAutoSyncIfDue());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _themeController.dispose();
    _crawlerService.dispose();
    _castService.dispose();
    _downloadManager.dispose();
    _platformSyncService.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: _themeController),
        Provider.value(value: _chartService),
        Provider.value(value: _searchEngine),
        ChangeNotifierProvider.value(value: _crawlerService),
        ChangeNotifierProvider.value(value: _castService),
        ChangeNotifierProvider.value(value: _downloadManager),
        ChangeNotifierProvider.value(value: _platformSyncService),
      ],
      child: Consumer<ThemeController>(
        builder: (_, themeCtrl, _) => MaterialApp(
          title: 'Your Cinema',
          debugShowCheckedModeBanner: false,
          theme: AppTheme.light(),
          darkTheme: AppTheme.dark(),
          themeMode: themeCtrl.mode,
          home: const HomeShell(),
        ),
      ),
    );
  }
}
