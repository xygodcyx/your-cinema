import 'dart:convert';
import 'dart:isolate';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';

import '../data/charts/chart_catalog.dart';
import '../data/db/app_database.dart';
import '../data/models/chart_models.dart';

class DoubanChartService {
  DoubanChartService({
    AppDatabase? db,
    Dio? dio,
  })  : _db = db ?? AppDatabase.instance,
        _dio = dio ??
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

  final AppDatabase _db;
  final Dio _dio;
  bool _seeded = false;

  Future<void> ensureSeededFromAsset() async {
    if (_seeded) return;
    final existingCount = await _db.getChartItemCount();
    if (existingCount > 0) {
      _seeded = true;
      return;
    }

    final rawJson = await rootBundle.loadString(
      'assets/data/curated_charts.json',
    );
    final parsed = await Isolate.run(() => _parseSeedJson(rawJson));
    await _db.seedChartsBatch(parsed);
    _seeded = true;
  }

  static Map<String, List<ChartEntry>> _parseSeedJson(String rawJson) {
    final decoded = jsonDecode(rawJson) as Map<String, dynamic>;
    final generatedAt =
        (decoded['generatedAt'] as num?)?.toInt() ??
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

  Future<List<ChartEntry>> loadChart(
    String chartKey, {
    int? limit,
  }) async {
    await ensureSeededFromAsset();
    return _db.getChartEntries(chartKey, limit: limit);
  }

  /// 从豆瓣 Rexxar 官方榜单接口实时刷新，失败时保留本地缓存数据
  Future<List<ChartEntry>> refreshChart(ChartDefinition def) async {
    if (def.rexxarIds.isEmpty) {
      return loadChart(def.key);
    }

    final now = DateTime.now().millisecondsSinceEpoch;
    final seenIds = <String>{};
    final seenTitles = <String>{};
    final collected = <ChartEntry>[];
    final maxPerCollection = def.key == 'douban_top250' ? 250 : 40;

    for (final cid in def.rexxarIds) {
      var start = 0;
      while (start < maxPerCollection) {
        final count = (maxPerCollection - start).clamp(1, 50);
        try {
          final resp = await _dio.get<dynamic>(
            'https://m.douban.com/rexxar/api/v2/subject_collection/$cid/items',
            queryParameters: {'start': start, 'count': count},
          );
          final data = resp.data;
          if (data is! Map<String, dynamic>) break;
          final rawItems =
              (data['subject_collection_items'] as List<dynamic>?) ?? const [];
          if (rawItems.isEmpty) break;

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
          }

          final total = (data['total'] as num?)?.toInt() ?? 0;
          start += rawItems.length;
          if (start >= total || rawItems.length < count) break;
        } catch (_) {
          break;
        }
      }
    }

    if (collected.isNotEmpty) {
      await _db.replaceChartEntries(def.key, collected);
      return collected;
    }
    return loadChart(def.key);
  }

  Future<void> refreshGroup(
    ChartGroup group, {
    void Function(int done, int total)? onProgress,
  }) async {
    final targets = ChartCatalog.byGroup(group).take(4).toList();
    if (targets.isEmpty) return;
    var done = 0;
    onProgress?.call(0, targets.length);
    await Future.wait(
      targets.map((d) async {
        try {
          await refreshChart(d);
        } catch (_) {
        } finally {
          done++;
          onProgress?.call(done, targets.length);
        }
      }),
    );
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
