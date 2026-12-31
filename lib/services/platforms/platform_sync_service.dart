import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../../data/db/app_database.dart';
import '../../data/models/chart_models.dart';
import '../../data/models/platform_models.dart';
import '../search_engine.dart';
import 'platform_adapters.dart';

/// 影视平台「想看」自动同步引擎：
/// - 支持豆瓣、Bangumi、TMDB、Trakt、Letterboxd；
/// - 检测到「想看」新增影片后，自动并发爬取自定义资源站，
///   对全部命中的线路进行真实流测速，自动选择最快、不易卡顿的来源并存入本地片库；
/// - 应用启动、切回前台（例如在豆瓣点完「想看」切回）以及每 15 分钟自动增量同步。
class PlatformSyncService extends ChangeNotifier {
  PlatformSyncService({
    AppDatabase? db,
    MultiSourceSearchEngine? searchEngine,
    PlatformAdapterRegistry? registry,
  })  : _db = db ?? AppDatabase.instance,
        _searchEngine = searchEngine ?? MultiSourceSearchEngine(),
        _registry = registry ?? PlatformAdapterRegistry();

  final AppDatabase _db;
  final MultiSourceSearchEngine _searchEngine;
  final PlatformAdapterRegistry _registry;

  List<PlatformAccount> _accounts = const [];
  List<PlatformAccount> get accounts => _accounts;

  List<PlatformSyncItem> _items = const [];
  List<PlatformSyncItem> get items => _items;

  bool _initialized = false;
  bool get initialized => _initialized;

  bool _syncing = false;
  bool get isSyncing => _syncing;

  String _statusText = '';
  String get statusText => _statusText;

  int _syncDone = 0;
  int _syncTotal = 0;
  int get syncDone => _syncDone;
  int get syncTotal => _syncTotal;
  double? get syncProgress =>
      _syncTotal > 0 ? (_syncDone / _syncTotal).clamp(0.0, 1.0) : null;

  int _lastAutoCheckMs = 0;
  Timer? _periodicTimer;
  CancelToken? _cancelToken;

  Future<void> init() async {
    await reload();
    _periodicTimer?.cancel();
    _periodicTimer = Timer.periodic(
      const Duration(minutes: 15),
      (_) => triggerAutoSyncIfDue(),
    );
    unawaited(triggerAutoSyncIfDue());
  }

  Future<void> reload() async {
    _accounts = await _db.getPlatformAccounts();
    _items = await _db.getPlatformSyncItems();
    _initialized = true;
    notifyListeners();
  }

  /// 应用切回前台时调用：若开启自动同步且距上次超过 60 秒，静默检测豆瓣等平台新增「想看」
  Future<void> triggerAutoSyncIfDue() async {
    if (_syncing) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastAutoCheckMs < 60 * 1000) return;
    final autoAccounts =
        _accounts.where((a) => a.enabled && a.autoSync).toList();
    if (autoAccounts.isEmpty) return;
    _lastAutoCheckMs = now;
    await syncAll(onlyAutoEnabled: true);
  }

  Future<PlatformAccount> saveAccount(PlatformAccount account) async {
    final normalizedId = account.platform == MediaPlatform.douban
        ? DoubanPlatformAdapter.extractUserId(account.identifier)
        : account.identifier.trim();
    final id = await _db.upsertPlatformAccount(
      account.copyWith(identifier: normalizedId),
    );
    await reload();
    return _accounts.firstWhere((a) => a.id == id);
  }

  Future<void> deleteAccount(int id) async {
    await _db.deletePlatformAccount(id);
    await reload();
  }

  void cancelSync() {
    _cancelToken?.cancel('user_cancelled');
  }

  Future<void> syncAll({bool onlyAutoEnabled = false}) async {
    if (_syncing) return;
    await reload();
    final targets = _accounts.where((a) {
      if (!a.enabled) return false;
      if (onlyAutoEnabled && !a.autoSync) return false;
      return true;
    }).toList();
    if (targets.isEmpty) return;

    _syncing = true;
    _syncDone = 0;
    _syncTotal = 0;
    _cancelToken = CancelToken();
    _statusText = '同步 ${targets.length} 个平台';
    notifyListeners();

    try {
      for (final account in targets) {
        if (_cancelToken!.isCancelled) break;
        await _syncSingleAccount(account, _cancelToken!);
      }
    } finally {
      _syncing = false;
      _syncDone = 0;
      _syncTotal = 0;
      if (_statusText.startsWith('同步') || _statusText.startsWith('正在')) {
        _statusText = '同步完成';
      }
      await reload();
    }
  }

  Future<void> syncAccount(PlatformAccount account) async {
    if (_syncing) return;
    _syncing = true;
    _syncDone = 0;
    _syncTotal = 0;
    _cancelToken = CancelToken();
    _statusText = '连接 ${account.title}';
    notifyListeners();

    try {
      await _syncSingleAccount(account, _cancelToken!);
    } finally {
      _syncing = false;
      _syncDone = 0;
      _syncTotal = 0;
      await reload();
    }
  }

  Future<void> _syncSingleAccount(
    PlatformAccount account,
    CancelToken token,
  ) async {
    final accountId = account.id;
    if (accountId == null) return;

    _statusText = '拉取 ${account.title}';
    notifyListeners();

    List<RawWatchlistEntry> entries;
    try {
      final adapter = _registry.forPlatform(account.platform);
      entries = await adapter.fetchWatchlist(account, cancelToken: token);
    } catch (_) {
      await _db.upsertPlatformAccount(
        account.copyWith(
          lastSyncAt: DateTime.now().millisecondsSinceEpoch,
          lastStatus: '拉取失败',
        ),
      );
      return;
    }

    final now = DateTime.now().millisecondsSinceEpoch;
    final toCrawl = <PlatformSyncItem>[];

    for (final raw in entries) {
      final existing = await _db.getPlatformSyncItem(accountId, raw.externalId);
      if (existing == null) {
        final item = PlatformSyncItem(
          accountId: accountId,
          platform: account.platform,
          externalId: raw.externalId,
          title: raw.title,
          originalTitle: raw.originalTitle,
          year: raw.year,
          releaseDate: raw.releaseDate,
          coverUrl: raw.coverUrl,
          score: raw.score,
          director: raw.director,
          actors: raw.actors,
          genres: raw.genres,
          mediaType: raw.mediaType,
          syncStatus: PlatformSyncItemStatus.pending,
          addedAt: raw.addedAt,
          updatedAt: now,
        );
        final id = await _db.upsertPlatformSyncItem(item);
        toCrawl.add(item.copyWith(id: id));
      } else if (existing.syncStatus != PlatformSyncItemStatus.ready) {
        toCrawl.add(existing);
      }
    }

    await reload();

    // 限制单次增量自动爬取前 15 条新想看，避免冷启动一次性请求过重
    final batch = toCrawl.take(15).toList();
    var readyCount = 0;
    _syncTotal = batch.length;
    _syncDone = 0;
    notifyListeners();

    for (var i = 0; i < batch.length; i++) {
      if (token.isCancelled) break;
      final item = batch[i];
      _statusText = '匹配片源 ${item.title}';
      await _db.upsertPlatformSyncItem(
        item.copyWith(
          syncStatus: PlatformSyncItemStatus.crawling,
          updatedAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      await reload();

      final ok = await _crawlAndPickFastest(item, token);
      if (ok) readyCount++;
      _syncDone = i + 1;
      notifyListeners();
    }

    await _db.upsertPlatformAccount(
      account.copyWith(
        lastSyncAt: DateTime.now().millisecondsSinceEpoch,
        lastStatus: '共 ${entries.length} 部  新增就绪 $readyCount',
      ),
    );
  }

  Future<bool> retryItem(PlatformSyncItem item) async {
    final token = CancelToken();
    await _db.upsertPlatformSyncItem(
      item.copyWith(
        syncStatus: PlatformSyncItemStatus.crawling,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    await reload();
    final ok = await _crawlAndPickFastest(item, token);
    await reload();
    return ok;
  }

  Future<bool> _crawlAndPickFastest(
    PlatformSyncItem item,
    CancelToken token,
  ) async {
    final chartProxy = ChartEntry(
      chartKey: 'sync_${item.platform.name}',
      rank: 0,
      doubanId: item.platform == MediaPlatform.douban ? item.externalId : '',
      title: item.title,
      coverUrl: item.coverUrl,
      score: item.score,
      year: item.year,
      releaseDate: item.releaseDate,
      genres: item.genres,
      director: item.director,
      actors: item.actors,
      mediaType: item.mediaType,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );

    final matched = await _searchEngine.resolvePlayableForChartEntry(
      chartProxy,
      cancelToken: token,
      autoSave: true,
      autoSpeedTest: true,
      extraSearchTerms: [
        if (item.originalTitle.isNotEmpty) item.originalTitle,
      ],
    );

    final now = DateTime.now().millisecondsSinceEpoch;
    if (matched != null && matched.sources.isNotEmpty) {
      final fastest = matched.sources.first;
      await _db.upsertPlatformSyncItem(
        item.copyWith(
          syncStatus: PlatformSyncItemStatus.ready,
          matchedVideoId: matched.id,
          fastestSourceName: fastest.sourceName,
          fastestLatencyMs: fastest.speedLatencyMs,
          fastestSpeedKbps: fastest.speedKbps,
          updatedAt: now,
        ),
      );
      return true;
    }

    await _db.upsertPlatformSyncItem(
      item.copyWith(
        syncStatus: PlatformSyncItemStatus.notFound,
        updatedAt: now,
      ),
    );
    return false;
  }

  @override
  void dispose() {
    _periodicTimer?.cancel();
    _cancelToken?.cancel();
    super.dispose();
  }
}
