import 'dart:convert';
import 'dart:isolate';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';

import '../data/charts/chart_catalog.dart';
import '../data/models/chart_models.dart';

/// 豆瓣权威榜单实时拉取服务：
/// - 默认每次直接从豆瓣 Rexxar 官方接口实时拉取最新榜单，不写入 SQLite 动态缓存；
/// - 应用内置静态快照 `assets/data/curated_charts.json` 仅用于无在线榜单接口的主题片单（如哲思）、
///   离线兜底与本地拼音词库。
class DoubanChartService {
  DoubanChartService({
    Dio? dio,
  }) : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 8),
                receiveTimeout: const Duration(seconds: 12),
                headers: const {
                  'User-Agent':
                      'Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148',
                  'Referer': 'https://m.douban.com/movie/',
                },
              ),
            );

  static const Map<String, String> imageHeaders = {
    'Referer': 'https://movie.douban.com/',
    'User-Agent':
        'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36',
  };

  final Dio _dio;
  Map<String, List<ChartEntry>>? _staticAssetCharts;
  Future<Map<String, List<ChartEntry>>>? _loadingStatic;

  Future<Map<String, List<ChartEntry>>> _loadStaticAssetMap() async {
    final existing = _staticAssetCharts;
    if (existing != null) return existing;
    _loadingStatic ??= () async {
      try {
        final rawJson = await rootBundle.loadString(
          'assets/data/curated_charts.json',
        );
        final parsed = await Isolate.run(() => _parseSeedJson(rawJson));
        _staticAssetCharts = parsed;
        return parsed;
      } catch (_) {
        return const <String, List<ChartEntry>>{};
      } finally {
        _loadingStatic = null;
      }
    }();
    return _loadingStatic!;
  }

  static Map<String, List<ChartEntry>> _parseSeedJson(String rawJson) {
    final decoded = jsonDecode(rawJson) as Map<String, dynamic>;
    final generatedAt = (decoded['generatedAt'] as num?)?.toInt() ??
        DateTime.now().millisecondsSinceEpoch;
    final chartsRaw = decoded['charts'] as Map<String, dynamic>? ?? const {};
    final out = <String, List<ChartEntry>>{};
    for (final entry in chartsRaw.entries) {
      final list = entry.value as List<dynamic>? ?? const [];
      out[entry.key] = list
          .whereType<Map<String, dynamic>>()
          .map((m) => ChartEntry.fromSeedJson(entry.key, m, generatedAt))
          .toList();
    }
    return out;
  }

  /// 读取内置静态资源中的单榜快照（仅作静态主题榜或离线兜底，不涉及动态缓存）
  Future<List<ChartEntry>> loadStaticChart(
    String chartKey, {
    int? limit,
  }) async {
    final map = await _loadStaticAssetMap();
    final list = map[chartKey] ?? const <ChartEntry>[];
    if (limit != null && list.length > limit) {
      return list.take(limit).toList();
    }
    return list;
  }

  /// 读取内置静态资源中的全部榜单条目（用于拼音词库与推荐画像）
  Future<List<ChartEntry>> loadAllStaticEntries() async {
    final map = await _loadStaticAssetMap();
    if (map.isEmpty) return const [];
    final out = <ChartEntry>[];
    for (final list in map.values) {
      out.addAll(list);
    }
    return out;
  }

  /// 实时获取榜单数据（不读写 SQLite 动态缓存；仅无官方接口或离线失败时回退内置静态快照）
  Future<List<ChartEntry>> loadChart(
    String chartKey, {
    int? limit,
    CancelToken? cancelToken,
    void Function(List<ChartEntry> partial)? onPartial,
  }) async {
    final def = ChartCatalog.byKey(chartKey);
    if (def == null || def.rexxarIds.isEmpty) {
      return loadStaticChart(chartKey, limit: limit);
    }
    return refreshChart(
      def,
      limit: limit,
      cancelToken: cancelToken,
      onPartial: onPartial,
    );
  }

  /// 从豆瓣 Rexxar 官方榜单接口实时拉取最新条目
  Future<List<ChartEntry>> refreshChart(
    ChartDefinition def, {
    int? limit,
    CancelToken? cancelToken,
    void Function(List<ChartEntry> partial)? onPartial,
  }) async {
    if (def.rexxarIds.isEmpty) {
      return loadStaticChart(def.key, limit: limit);
    }

    final now = DateTime.now().millisecondsSinceEpoch;
    final seenIds = <String>{};
    final seenTitles = <String>{};
    final collected = <ChartEntry>[];
    final maxPerCollection = limit ?? (def.key == 'douban_top250' ? 250 : 40);

    for (final cid in def.rexxarIds) {
      if (cancelToken?.isCancelled ?? false) break;
      if (limit != null && collected.length >= limit) break;

      var start = 0;
      while (start < maxPerCollection) {
        if (cancelToken?.isCancelled ?? false) break;
        if (limit != null && collected.length >= limit) break;

        final remaining = limit != null
            ? (limit - collected.length + 4)
            : (maxPerCollection - start);
        final count = remaining.clamp(1, 50);
        try {
          final resp = await _dio.get<dynamic>(
            'https://m.douban.com/rexxar/api/v2/subject_collection/$cid/items',
            queryParameters: {'start': start, 'count': count},
            cancelToken: cancelToken,
          );
          final data = resp.data;
          if (data is! Map<String, dynamic>) break;
          final rawItems =
              (data['subject_collection_items'] as List<dynamic>?) ?? const [];
          if (rawItems.isEmpty) break;

          var addedThisPage = 0;
          for (final raw in rawItems) {
            if (raw is! Map<String, dynamic>) continue;
            final entry = parseRexxarItem(
              chartKey: def.key,
              raw: raw,
              rank: collected.length + 1,
              updatedAt: now,
            );
            if (entry == null) continue;
            if ((entry.doubanId.isNotEmpty &&
                    seenIds.contains(entry.doubanId)) ||
                seenTitles.contains(entry.title)) {
              continue;
            }
            if (entry.doubanId.isNotEmpty) seenIds.add(entry.doubanId);
            seenTitles.add(entry.title);
            collected.add(entry);
            addedThisPage++;
            if (limit != null && collected.length >= limit) break;
          }

          if (addedThisPage > 0 && !(cancelToken?.isCancelled ?? false)) {
            final snap = limit != null && collected.length > limit
                ? collected.take(limit).toList()
                : List<ChartEntry>.unmodifiable(collected);
            onPartial?.call(snap);
          }

          final total = (data['total'] as num?)?.toInt() ?? 0;
          start += rawItems.length;
          if (start >= total || rawItems.length < count) break;
        } catch (_) {
          break;
        }
      }
    }

    if (cancelToken?.isCancelled ?? false) {
      return const [];
    }
    if (collected.isNotEmpty) {
      return limit != null && collected.length > limit
          ? collected.take(limit).toList()
          : collected;
    }
    return loadStaticChart(def.key, limit: limit);
  }

  /// 并发实时拉取整组榜单（限制并发数防限流，每完成一榜即回调更新界面）
  Future<Map<String, List<ChartEntry>>> fetchGroupLive(
    ChartGroup group, {
    int? limit,
    int concurrency = 4,
    CancelToken? cancelToken,
    void Function(String chartKey, List<ChartEntry> entries)? onChartLoaded,
    void Function(int done, int total)? onProgress,
  }) async {
    final targets = ChartCatalog.byGroup(group);
    if (targets.isEmpty) return const {};

    final result = <String, List<ChartEntry>>{};
    var done = 0;
    var nextIdx = 0;
    onProgress?.call(0, targets.length);

    Future<void> worker() async {
      while (!(cancelToken?.isCancelled ?? false)) {
        final idx = nextIdx++;
        if (idx >= targets.length) break;
        final def = targets[idx];
        try {
          final entries = await refreshChart(
            def,
            limit: limit,
            cancelToken: cancelToken,
          );
          if (!(cancelToken?.isCancelled ?? false)) {
            result[def.key] = entries;
            onChartLoaded?.call(def.key, entries);
          }
        } catch (_) {
        } finally {
          if (!(cancelToken?.isCancelled ?? false)) {
            done++;
            onProgress?.call(done, targets.length);
          }
        }
      }
    }

    final workerCount =
        targets.length < concurrency ? targets.length : concurrency;
    await Future.wait(List.generate(workerCount, (_) => worker()));
    return result;
  }

  static ChartEntry? parseRexxarItem({
    required String chartKey,
    required Map<String, dynamic> raw,
    required int rank,
    required int updatedAt,
  }) {
    final title = (raw['title'] ?? '').toString().trim();
    if (title.isEmpty) return null;

    final doubanId = (raw['id'] ?? '').toString().trim();
    final ratingMap = raw['rating'];
    var score = '';
    if (ratingMap is Map<String, dynamic>) {
      final v = ratingMap['value'];
      if (v is num && v > 0) score = v.toStringAsFixed(1);
    }

    var coverUrl = '';
    final pic = raw['pic'] ?? raw['cover'];
    if (pic is Map<String, dynamic>) {
      coverUrl = (pic['normal'] ?? pic['large'] ?? pic['url'] ?? '').toString();
    } else if (pic is String) {
      coverUrl = pic;
    }

    final sub = (raw['card_subtitle'] ?? raw['info'] ?? '').toString();
    final parsed = _parseCardSubtitle(sub);

    var year = parsed.year;
    if (year.isEmpty && raw['year'] != null) {
      year = raw['year'].toString();
    }

    var releaseDate = '';
    final pubdate = raw['pubdate'];
    if (pubdate is List && pubdate.isNotEmpty) {
      releaseDate = pubdate.first.toString();
    } else if (raw['release_date'] is String) {
      releaseDate = raw['release_date'] as String;
    }

    var quote = (raw['description'] ?? raw['comment'] ?? '').toString().trim();
    if (quote.length > 80) {
      quote = '${quote.substring(0, 80).trimRight()}…';
    }

    final mediaType = raw['type'] == 'tv' ? 'tv' : 'movie';

    return ChartEntry(
      chartKey: chartKey,
      rank: rank,
      doubanId: doubanId,
      title: title,
      coverUrl: coverUrl,
      score: score,
      year: year,
      releaseDate: releaseDate,
      region: parsed.region,
      genres: parsed.genres,
      director: parsed.director,
      actors: parsed.actors,
      quote: quote,
      mediaType: mediaType,
      updatedAt: updatedAt,
    );
  }

  static ({
    String year,
    String region,
    String genres,
    String director,
    String actors,
  }) _parseCardSubtitle(String sub) {
    final parts = sub
        .split('/')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    var idx = 0;
    var year = '';
    var region = '';
    var genres = '';
    var director = '';
    var actors = '';

    final yearMatch =
        parts.isNotEmpty ? RegExp(r'^(\d{4})').firstMatch(parts[0]) : null;
    if (yearMatch != null) {
      year = yearMatch.group(1)!;
      idx++;
    }
    if (idx < parts.length) region = parts[idx++];
    if (idx < parts.length) genres = parts[idx++];
    if (idx < parts.length) director = parts[idx++];
    if (idx < parts.length) actors = parts.sublist(idx).join(' / ');

    return (
      year: year,
      region: region,
      genres: genres,
      director: director,
      actors: actors,
    );
  }
}
