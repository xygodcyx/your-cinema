import 'dart:async';

import 'package:dio/dio.dart';

import '../data/db/app_database.dart';
import '../data/models/chart_models.dart';
import '../data/models/source_models.dart';
import '../data/models/video_models.dart';
import 'douban_chart_service.dart';
import 'maccms_client.dart';
import 'search_engine.dart';

/// 空闲后台静默榜单片源采集器：
/// - 完全静默运行，不弹任何提示或通知，不打扰用户；
/// - 仅在用户空闲时（非搜索/非播放）低频逐条采集高热榜单片源；
/// - 写入本地 `videos (in_library = 0)` 作为静默片源缓存，不污染用户手动维护的「片库」，
///   同时让点击榜单秒播与本地高级搜索速度大幅提升。
class BackgroundChartCollector {
  BackgroundChartCollector({
    AppDatabase? db,
    DoubanChartService? chartService,
    MacCmsClient? client,
  })  : _db = db ?? AppDatabase.instance,
        _chartService = chartService ?? DoubanChartService(),
        _client = client ?? MacCmsClient();

  static const List<String> _priorityCharts = [
    'hot_movie',
    'hot_tv',
    'weekly_movie',
    'movie_showing',
    'global_tv_weekly',
    'douban_top250',
    'couple_must',
    'family_kids',
    'personal_growth',
    'philosophy',
    'comedy',
    'horror',
  ];

  final AppDatabase _db;
  final DoubanChartService _chartService;
  final MacCmsClient _client;

  bool _started = false;
  bool _disposed = false;
  bool _pausedByUserActivity = false;
  CancelToken? _currentToken;

  /// 用户正在搜索或播放时暂停后台采集，释放带宽与 CPU
  void setUserBusy(bool busy) {
    _pausedByUserActivity = busy;
    if (busy) {
      _currentToken?.cancel('user_busy');
    }
  }

  void startWhenIdle() {
    if (_started || _disposed) return;
    _started = true;
    unawaited(_loop());
  }

  Future<void> _loop() async {
    // 启动后先等待 10 秒，让首屏渲染和用户操作完全优先
    await Future<void>.delayed(const Duration(seconds: 10));

    while (!_disposed) {
      if (_pausedByUserActivity) {
        await Future<void>.delayed(const Duration(seconds: 5));
        continue;
      }

      try {
        await _chartService.ensureSeededFromAsset();
        final cachedKeys = await _db.getAllCachedVideoKeys();
        final sources = await _db.getCollectSources(onlyEnabled: true);
        if (sources.isEmpty) {
          await Future<void>.delayed(const Duration(minutes: 2));
          continue;
        }

        // 只取优先级最高的 5 个快速源做低负载静默预采
        final topSources = sources.take(5).toList();
        var processedThisRound = 0;

        for (final chartKey in _priorityCharts) {
          if (_disposed) return;
          final entries = await _chartService.loadChart(chartKey, limit: 35);
          for (final entry in entries) {
            if (_disposed) return;
            while (_pausedByUserActivity && !_disposed) {
              await Future<void>.delayed(const Duration(seconds: 4));
            }
            if (_disposed) return;

            final key = TextNormalizer.canonicalTitleKey(entry.title);
            if (key.isEmpty || cachedKeys.contains(key)) continue;

            final saved = await _silentCollectOne(entry, topSources);
            cachedKeys.add(key);
            if (saved) processedThisRound++;

            // 温和节流：每部间隔 4 秒，避免耗电与卡顿
            await Future<void>.delayed(const Duration(seconds: 4));
            if (processedThisRound >= 25) break;
          }
          if (processedThisRound >= 25) break;
        }
      } catch (_) {}

      // 一轮结束后休眠 20 分钟再检查新榜单条目
      await Future<void>.delayed(const Duration(minutes: 20));
    }
  }

  Future<bool> _silentCollectOne(
    ChartEntry entry,
    List<CollectSource> sources,
  ) async {
    final token = CancelToken();
    _currentToken = token;

    VideoItem? bestVideo;
    final collectedLines = <VideoSourceLine>[];
    final seenLineKeys = <String>{};

    for (final src in sources) {
      if (token.isCancelled || _disposed) return false;
      try {
        final page = await _client.fetchPage(
          src,
          keyword: entry.title,
          page: 1,
          cancelToken: token,
        );
        for (final rec in page.records) {
          final cand = rec.video.copyWith(sources: rec.lines);
          if (MultiSourceSearchEngine.scoreChartCandidateMatch(entry, cand) <
              0) {
            continue;
          }
          bestVideo ??= rec.video;
          for (final l in rec.lines) {
            final lk = '${l.sourceName}|${l.playFrom}';
            if (seenLineKeys.add(lk)) collectedLines.add(l);
          }
        }
        // 已收集到 2 个以上可用源即停止，尽量省流量
        if (collectedLines.length >= 3) break;
      } catch (_) {}
    }

    if (bestVideo == null || collectedLines.isEmpty) return false;

    final enriched = bestVideo.copyWith(
      normalizedKey: TextNormalizer.canonicalTitleKey(entry.title),
      title: entry.title,
      doubanId: entry.doubanId.isNotEmpty ? entry.doubanId : bestVideo.doubanId,
      score: entry.score.isNotEmpty ? entry.score : bestVideo.score,
      year: entry.year.isNotEmpty ? entry.year : bestVideo.year,
      releaseDate: entry.releaseDate.isNotEmpty
          ? entry.releaseDate
          : bestVideo.releaseDate,
      director: entry.director.isNotEmpty ? entry.director : bestVideo.director,
      actors: entry.actors.isNotEmpty ? entry.actors : bestVideo.actors,
      area: entry.region.isNotEmpty ? entry.region : bestVideo.area,
      typeName: entry.genres.isNotEmpty ? entry.genres : bestVideo.typeName,
      coverUrl:
          entry.coverUrl.isNotEmpty ? entry.coverUrl : bestVideo.coverUrl,
      inLibrary: false,
    );

    await _db.upsertVideoWithSources(
      enriched,
      collectedLines,
      inLibrary: false,
    );
    return true;
  }

  void dispose() {
    _disposed = true;
    _currentToken?.cancel('disposed');
  }
}
