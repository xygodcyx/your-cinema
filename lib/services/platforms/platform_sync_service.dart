import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../../data/db/app_database.dart';
import '../../data/models/chart_models.dart';
import '../../data/models/media_models.dart';
import '../../data/models/platform_models.dart';
import '../../data/models/video_models.dart';
import '../download_manager.dart';
import '../search_engine.dart';
import '../series_auto_download_service.dart';
import 'platform_adapters.dart';

/// 影视平台「想看」自动同步引擎：
/// - 支持自建小程序（一日影单）、豆瓣、Bangumi、TMDB、Trakt、Letterboxd；
/// - 检测到「想看」新增影片后，自动并发爬取自定义资源站，
///   对全部命中的线路进行真实流测速，自动选择最快、不易卡顿的来源并存入本地片库；
/// - 小程序「想看」同步后自动加入「追片」分类，无片源时挂起待上线，
///   上线或连载更新时自动采集并下载；
/// - 应用启动、切回前台以及每 15 分钟自动增量同步。
class PlatformSyncService extends ChangeNotifier {
  PlatformSyncService({
    AppDatabase? db,
    MultiSourceSearchEngine? searchEngine,
    PlatformAdapterRegistry? registry,
    this.seriesAutoDownloadService,
  })  : _db = db ?? AppDatabase.instance,
        _searchEngine = searchEngine ?? MultiSourceSearchEngine(),
        _registry = registry ?? PlatformAdapterRegistry();

  final AppDatabase _db;
  final MultiSourceSearchEngine _searchEngine;
  final PlatformAdapterRegistry _registry;
  final SeriesAutoDownloadService? seriesAutoDownloadService;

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

  /// 小程序账号密码登录换取复用 Bearer Token（本地绝不保存明文密码）
  Future<({String token, String displayName})> loginMiniprogram({
    required String serverUrl,
    required String username,
    required String password,
  }) {
    return _registry.miniprogram.loginWithCredentials(
      serverUrl: serverUrl,
      username: username,
      password: password,
    );
  }

  /// 验证小程序同步码并获取用户展示昵称
  Future<String> verifyMiniprogramToken({
    required String serverUrl,
    required String token,
  }) {
    return _registry.miniprogram.verifyTokenAndGetDisplayName(
      serverUrl: serverUrl,
      token: token,
    );
  }

  /// 应用切回前台时调用：若开启自动同步且距上次超过 60 秒，静默检测平台新增「想看」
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
    final normalizedId = switch (account.platform) {
      MediaPlatform.douban =>
        DoubanPlatformAdapter.extractUserId(account.identifier),
      MediaPlatform.miniprogram =>
        MiniprogramPlatformAdapter.normalizeServerUrl(account.identifier),
      _ => account.identifier.trim(),
    };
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

    // 小程序后端为精确权威片单，远端移出稍后再看时同步清理对应想看条目
    if (account.platform == MediaPlatform.miniprogram) {
      final remoteIds = entries.map((e) => e.externalId).toSet();
      await _db.deletePlatformSyncItemsNotIn(accountId, remoteIds);
    }

    final now = DateTime.now().millisecondsSinceEpoch;
    final toCrawl = <PlatformSyncItem>[];
    final rawByExternalId = <String, RawWatchlistEntry>{};
    final newlyDiscoveredIds = <String>{};

    for (final raw in entries) {
      rawByExternalId[raw.externalId] = raw;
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
        newlyDiscoveredIds.add(raw.externalId);
        toCrawl.add(item.copyWith(id: id));
      } else if (existing.syncStatus != PlatformSyncItemStatus.ready) {
        toCrawl.add(existing);
      }
    }

    await reload();

    // 限制单次增量自动爬取前 20 条，避免冷启动一次性请求过重
    final batch = toCrawl.take(20).toList();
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

      final ok = await _crawlAndPickFastest(
        item,
        token,
        rawEntry: rawByExternalId[item.externalId],
        autoEnrollFollowing: account.platform == MediaPlatform.miniprogram &&
            newlyDiscoveredIds.contains(item.externalId),
      );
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
    final ok = await _crawlAndPickFastest(
      item,
      token,
      autoEnrollFollowing: item.platform == MediaPlatform.miniprogram,
    );
    await reload();
    return ok;
  }

  Future<bool> _crawlAndPickFastest(
    PlatformSyncItem item,
    CancelToken token, {
    RawWatchlistEntry? rawEntry,
    bool autoEnrollFollowing = false,
  }) async {
    final doubanId = (rawEntry?.doubanId ?? '').isNotEmpty
        ? rawEntry!.doubanId
        : (item.platform == MediaPlatform.douban ? item.externalId : '');
    final now = DateTime.now().millisecondsSinceEpoch;
    final chartProxy = ChartEntry(
      chartKey: 'sync_${item.platform.name}',
      rank: 0,
      doubanId: doubanId,
      title: item.title,
      coverUrl: item.coverUrl,
      score: item.score,
      year: item.year,
      releaseDate: item.releaseDate,
      region: rawEntry?.area ?? '',
      genres: item.genres,
      director: item.director,
      actors: item.actors,
      mediaType: item.mediaType,
      updatedAt: now,
    );

    final matched = await _searchEngine.resolvePlayableForChartEntry(
      chartProxy,
      cancelToken: token,
      autoSave: true,
      autoSpeedTest: true,
      stopOnExpectedSpeed: true,
      extraSearchTerms: [
        if (item.originalTitle.isNotEmpty) item.originalTitle,
      ],
    );

    final afterNow = DateTime.now().millisecondsSinceEpoch;
    if (matched != null && matched.sources.isNotEmpty) {
      final nonTrailerLines = matched.sources
          .where(
            (l) => !SeriesAutoDownloadRule.isTrailerOnlyEpisodes(
              l.episodes,
              remarks: matched.remarks,
            ),
          )
          .toList();
      final fastest = nonTrailerLines.isNotEmpty
          ? nonTrailerLines.first
          : matched.sources.first;
      await _db.upsertPlatformSyncItem(
        item.copyWith(
          syncStatus: PlatformSyncItemStatus.ready,
          matchedVideoId: matched.id,
          fastestSourceName: fastest.sourceName,
          fastestLatencyMs: fastest.speedLatencyMs,
          fastestSpeedKbps: fastest.speedKbps,
          updatedAt: afterNow,
        ),
      );
      await _syncFollowingEnrollment(
        video: matched,
        fastestLine: fastest,
        shouldEnrollNew: autoEnrollFollowing,
      );
      return true;
    }

    await _db.upsertPlatformSyncItem(
      item.copyWith(
        syncStatus: PlatformSyncItemStatus.notFound,
        updatedAt: afterNow,
      ),
    );

    // 小程序「想看」暂未采集到片源时，保存基础元数据并以「待上线」加入追片，
    // 后续资源站一有更新立即自动采集最快源并下载。
    if (autoEnrollFollowing && seriesAutoDownloadService != null) {
      final metaVideo = await _ensurePendingMetadataVideo(
        item,
        doubanId: doubanId,
        rawEntry: rawEntry,
        now: afterNow,
      );
      await _syncFollowingEnrollment(
        video: metaVideo,
        fastestLine: null,
        shouldEnrollNew: true,
      );
    }
    return false;
  }

  Future<VideoItem> _ensurePendingMetadataVideo(
    PlatformSyncItem item, {
    required String doubanId,
    RawWatchlistEntry? rawEntry,
    required int now,
  }) async {
    final existing = await _db.findVideoByTitleOrDouban(
      title: item.title,
      doubanId: doubanId,
    );
    if (existing != null) return existing;

    final draft = VideoItem(
      normalizedKey: TextNormalizer.canonicalTitleKey(item.title),
      doubanId: doubanId,
      title: item.title,
      subtitle: item.originalTitle,
      coverUrl: item.coverUrl,
      typeName: item.genres,
      year: item.year,
      releaseDate: item.releaseDate,
      area: rawEntry?.area ?? '',
      director: item.director,
      actors: item.actors,
      score: item.score,
      remarks: rawEntry?.remarks.isNotEmpty == true ? rawEntry!.remarks : '待上线',
      summary: rawEntry?.content ?? '',
      updatedAt: now,
    );
    try {
      return await _db.upsertVideoWithSources(
        draft,
        const [],
        inLibrary: false,
      );
    } catch (_) {
      return draft;
    }
  }

  Future<void> _syncFollowingEnrollment({
    required VideoItem video,
    required VideoSourceLine? fastestLine,
    required bool shouldEnrollNew,
  }) async {
    final svc = seriesAutoDownloadService;
    if (svc == null) return;

    final groupKey = DownloadManager.buildVideoGroupKey(
      videoTitle: video.title,
      videoId: video.id,
    );
    final existingRule = svc.ruleForGroup(groupKey);
    final wasPendingForRelease = existingRule != null &&
        (existingRule.isPendingSource || existingRule.isTrailerOnly);

    if (fastestLine != null) {
      // 若之前是「待上线 / 待上映」追片，现在已采集到片源：交由 upgradePendingSource 判定是否已出正片
      if (wasPendingForRelease) {
        await svc.upgradePendingSource(
          video: video,
          bestLine: fastestLine,
          existingRule: existingRule,
        );
        return;
      }
      if (shouldEnrollNew && existingRule == null) {
        await svc.subscribe(video: video, sourceLine: fastestLine);
      }
      return;
    }

    if (shouldEnrollNew && existingRule == null) {
      await svc.subscribe(video: video, sourceLine: null);
    }
  }

  @override
  void dispose() {
    _periodicTimer?.cancel();
    _cancelToken?.cancel();
    super.dispose();
  }
}
