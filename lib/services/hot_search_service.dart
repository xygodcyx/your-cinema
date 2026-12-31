import 'dart:convert';

import 'package:dio/dio.dart';

import 'douban_chart_service.dart';

class HotSearchItem {
  const HotSearchItem({
    required this.rank,
    required this.title,
    this.badge = '',
    this.score = '',
  });

  final int rank;
  final String title;
  final String badge; // 热 | 新 | ''
  final String score;
}

class HotSearchSnapshot {
  const HotSearchSnapshot({
    required this.items,
    required this.updatedLabel,
  });

  final List<HotSearchItem> items;
  final String updatedLabel;
}

/// 实时权威热搜 & 拼音/错字智能联想服务：
/// - 实时热搜融合豆瓣实时热门电影/剧集与爱奇艺小时热度总榜，支持一键刷新；
/// - 拼音/错字转标准中文片名融合联想接口 + 豆瓣搜索降级，彻底解决拼音无法采集远端片源的问题。
class HotSearchService {
  HotSearchService({
    Dio? dio,
    DoubanChartService? chartService,
  })  : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 5),
                receiveTimeout: const Duration(seconds: 6),
              ),
            ),
        _chartService = chartService ?? DoubanChartService();

  final Dio _dio;
  final DoubanChartService _chartService;

  HotSearchSnapshot? _cached;
  int _cachedAtMs = 0;

  Future<HotSearchSnapshot> fetchHotSearches({bool forceRefresh = false}) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (!forceRefresh &&
        _cached != null &&
        _cached!.items.isNotEmpty &&
        now - _cachedAtMs < 10 * 60 * 1000) {
      return _cached!;
    }

    final results = await Future.wait([
      _fetchDoubanRealtime('movie_real_time_hotest'),
      _fetchDoubanRealtime('tv_real_time_hotest'),
      _fetchIqiyiRealtime(),
    ]);

    final doubanMovies = results[0];
    final doubanTvs = results[1];
    final iqiyiHot = results[2];

    final seen = <String>{};
    final merged = <HotSearchItem>[];

    void addItem(String title, {String badge = '', String score = ''}) {
      final clean = title.trim();
      if (clean.isEmpty || !seen.add(clean)) return;
      merged.add(
        HotSearchItem(
          rank: merged.length + 1,
          title: clean,
          badge: badge,
          score: score,
        ),
      );
    }

    // 交错融合三路权威实时热榜，确保电影与剧集热门词都排在前列
    final maxLen = [
      doubanMovies.length,
      doubanTvs.length,
      iqiyiHot.length,
    ].reduce((a, b) => a > b ? a : b);

    for (var i = 0; i < maxLen && merged.length < 16; i++) {
      if (i < doubanMovies.length) {
        addItem(
          doubanMovies[i].title,
          badge: i < 2 ? '热' : '',
          score: doubanMovies[i].score,
        );
      }
      if (i < doubanTvs.length && merged.length < 16) {
        addItem(
          doubanTvs[i].title,
          badge: i == 0 ? '热' : (i == 1 ? '新' : ''),
          score: doubanTvs[i].score,
        );
      }
      if (i < iqiyiHot.length && merged.length < 16) {
        addItem(
          iqiyiHot[i].title,
          badge: i == 0 ? '新' : '',
        );
      }
    }

    // 离线降级：使用本地缓存的实时热榜
    if (merged.isEmpty) {
      final localMovies = await _chartService.loadChart('hot_movie', limit: 8);
      final localTvs = await _chartService.loadChart('hot_tv', limit: 8);
      for (var i = 0; i < 8; i++) {
        if (i < localMovies.length) {
          addItem(
            localMovies[i].title,
            badge: i < 2 ? '热' : '',
            score: localMovies[i].score,
          );
        }
        if (i < localTvs.length) {
          addItem(localTvs[i].title, score: localTvs[i].score);
        }
      }
    }

    final dt = DateTime.now();
    final timeStr =
        '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';

    final snapshot = HotSearchSnapshot(
      items: merged.take(16).toList(),
      updatedLabel: timeStr,
    );
    _cached = snapshot;
    _cachedAtMs = now;
    return snapshot;
  }

  Future<List<({String title, String score})>> _fetchDoubanRealtime(
    String slug,
  ) async {
    try {
      final resp = await _dio.get<dynamic>(
        'https://m.douban.com/rexxar/api/v2/subject_collection/$slug/items',
        queryParameters: const {'start': 0, 'count': 10},
        options: Options(
          headers: const {
            'User-Agent':
                'Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148',
            'Referer': 'https://m.douban.com/movie/',
          },
        ),
      );
      final data = resp.data;
      if (data is! Map<String, dynamic>) return const [];
      final items =
          (data['subject_collection_items'] as List<dynamic>?) ?? const [];
      final out = <({String title, String score})>[];
      for (final raw in items) {
        if (raw is! Map<String, dynamic>) continue;
        final title = (raw['title'] ?? '').toString().trim();
        if (title.isEmpty) continue;
        final rating = raw['rating'];
        var score = '';
        if (rating is Map<String, dynamic> && rating['value'] is num) {
          final v = (rating['value'] as num).toDouble();
          if (v > 0) score = v.toStringAsFixed(1);
        }
        out.add((title: title, score: score));
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  Future<List<({String title, String score})>> _fetchIqiyiRealtime() async {
    try {
      final resp = await _dio.get<dynamic>(
        'https://mesh.if.iqiyi.com/portal/pcw/rankList/comSecRankList',
        queryParameters: const {'category_id': -1},
        options: Options(
          headers: const {
            'User-Agent':
                'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
          },
        ),
      );
      final data = resp.data;
      if (data is! Map<String, dynamic>) return const [];
      final items = (data['data']?['items'] as List<dynamic>?) ?? const [];
      if (items.isEmpty) return const [];
      final contents =
          ((items.first as Map<String, dynamic>)['contents'] as List<dynamic>?) ??
              const [];
      final out = <({String title, String score})>[];
      for (final raw in contents.take(10)) {
        if (raw is! Map<String, dynamic>) continue;
        final title = (raw['title'] ?? '').toString().trim();
        if (title.isNotEmpty) out.add((title: title, score: ''));
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  /// 将拼音（如 qyqx / liulangdiqiu）、首字母或错字（如 肖神克）实时解析为标准中文片名
  Future<List<String>> resolveRemoteKeywords(
    String rawQuery, {
    CancelToken? cancelToken,
  }) async {
    final q = rawQuery.trim();
    if (q.length < 2) return const [];

    final fromSuggest = await _fetchIqiyiSuggest(q, cancelToken: cancelToken);
    if (fromSuggest.isNotEmpty) return fromSuggest;

    return _fetchDoubanSuggest(q, cancelToken: cancelToken);
  }

  Future<List<String>> _fetchIqiyiSuggest(
    String query, {
    CancelToken? cancelToken,
  }) async {
    try {
      final resp = await _dio.get<dynamic>(
        'https://suggest.video.iqiyi.com/',
        queryParameters: {'if': 'mobile', 'key': query},
        cancelToken: cancelToken,
        options: Options(responseType: ResponseType.plain),
      );
      final body = resp.data?.toString() ?? '';
      if (body.isEmpty) return const [];
      return parseIqiyiSuggestJson(body);
    } catch (_) {
      return const [];
    }
  }

  static List<String> parseIqiyiSuggestJson(String rawBody) {
    try {
      final decoded = jsonDecode(rawBody);
      if (decoded is! Map<String, dynamic>) return const [];
      final data = decoded['data'];
      if (data is! List) return const [];
      final out = <String>[];
      final seen = <String>{};
      for (final item in data) {
        if (item is! Map<String, dynamic>) continue;
        final name = (item['name'] ?? '').toString().trim();
        if (name.isEmpty) continue;
        // 过滤明显非影视正片词条
        if (name.contains('解说') || name.contains('花絮')) continue;
        if (seen.add(name)) out.add(name);
        if (out.length >= 6) break;
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  Future<List<String>> _fetchDoubanSuggest(
    String query, {
    CancelToken? cancelToken,
  }) async {
    try {
      final resp = await _dio.get<dynamic>(
        'https://m.douban.com/rexxar/api/v2/search/movie',
        queryParameters: {'q': query, 'count': 5},
        cancelToken: cancelToken,
        options: Options(
          headers: const {
            'User-Agent':
                'Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148',
            'Referer': 'https://m.douban.com/',
          },
        ),
      );
      final data = resp.data;
      if (data is! Map<String, dynamic>) return const [];
      final items = (data['items'] as List<dynamic>?) ?? const [];
      final out = <String>[];
      final seen = <String>{};
      for (final item in items) {
        if (item is! Map<String, dynamic>) continue;
        final target = item['target'];
        if (target is! Map<String, dynamic>) continue;
        final title = (target['title'] ?? '').toString().trim();
        if (title.isNotEmpty && seen.add(title)) out.add(title);
      }
      return out;
    } catch (_) {
      return const [];
    }
  }
}
