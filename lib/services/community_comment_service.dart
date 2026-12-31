import 'dart:convert';

import 'package:dio/dio.dart';

import '../data/db/app_database.dart';
import '../data/models/community_models.dart';
import '../data/models/video_models.dart';

/// 公开短评只读聚合服务（豆瓣热门短评 + B站短评，本地 SQLite 缓存）
class CommunityCommentService {
  CommunityCommentService({AppDatabase? db, Dio? dio})
      : _db = db ?? AppDatabase.instance,
        _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 6),
                receiveTimeout: const Duration(seconds: 8),
                headers: const {
                  'User-Agent':
                      'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36',
                },
              ),
            );

  static const int _cacheTtlMs = 24 * 60 * 60 * 1000;

  final AppDatabase _db;
  final Dio _dio;
  String? _biliCookie;
  final Map<String, Map<int, String>> _episodeTitleCache = {};

  /// 拉取官方分集副标题（供选集列表模式显示各集真实集名，按 1-based 集数索引）
  Future<Map<int, String>> fetchEpisodeTitles({
    required String title,
    CancelToken? cancelToken,
  }) async {
    final clean = _cleanTitle(title);
    final key = TextNormalizer.canonicalTitleKey(clean);
    if (key.isEmpty) return const {};
    final cached = _episodeTitleCache[key];
    if (cached != null) return cached;

    final results = await Future.wait([
      _fetchIqiyiEpisodeTitles(clean, cancelToken: cancelToken),
      _fetchBiliEpisodeTitles(clean, cancelToken: cancelToken),
      _fetchBangumiEpisodeTitles(clean, cancelToken: cancelToken),
    ]);

    final merged = <int, String>{};
    // 优先级：B站 > 爱奇艺 > Bangumi（中文剧集名最准确）
    for (final src in [results[2], results[0], results[1]]) {
      for (final e in src.entries) {
        if (e.value.trim().isNotEmpty) {
          merged[e.key] = e.value.trim();
        }
      }
    }
    if (merged.isNotEmpty) {
      _episodeTitleCache[key] = merged;
    }
    return merged;
  }

  Future<Map<int, String>> _fetchIqiyiEpisodeTitles(
    String title, {
    CancelToken? cancelToken,
  }) async {
    try {
      final resp = await _dio.get<dynamic>(
        'https://mesh.if.iqiyi.com/portal/lw/search/homePageV3',
        queryParameters: {'key': title, 'pageNum': 1, 'pageSize': 3},
        cancelToken: cancelToken,
      );
      final templates = _asMap(_asMap(resp.data)['data'])['templates'];
      if (templates is! List) return const {};
      final targetNorm = TextNormalizer.canonicalTitleKey(title);
      final out = <int, String>{};
      for (final raw in templates) {
        if (raw is! Map) continue;
        final ai = raw['albumInfo'];
        if (ai is! Map) continue;
        final aTitle = HtmlCleaner.strip((ai['title'] ?? '').toString());
        final aNorm = TextNormalizer.canonicalTitleKey(aTitle);
        if (aNorm != targetNorm &&
            !aNorm.startsWith(targetNorm) &&
            !targetNorm.startsWith(aNorm)) {
          continue;
        }
        final videos = ai['videos'];
        if (videos is! List) continue;
        for (var i = 0; i < videos.length; i++) {
          final v = videos[i];
          if (v is! Map) continue;
          final rawName = HtmlCleaner.strip(
            (v['subTitle'] ?? v['shortTitle'] ?? v['title'] ?? '').toString(),
          );
          final epName = _stripEpisodePrefix(rawName, title);
          if (epName.isNotEmpty) out[i + 1] = epName;
        }
        if (out.isNotEmpty) return out;
      }
      return out;
    } catch (_) {
      return const {};
    }
  }

  Future<Map<int, String>> _fetchBiliEpisodeTitles(
    String title, {
    CancelToken? cancelToken,
  }) async {
    try {
      final cookie = await _ensureBiliCookie(cancelToken);
      final targetNorm = TextNormalizer.canonicalTitleKey(title);
      int? seasonId;
      for (final stype in const ['media_bangumi', 'media_ft']) {
        final resp = await _dio.get<dynamic>(
          'https://api.bilibili.com/x/web-interface/search/type',
          queryParameters: {'search_type': stype, 'keyword': title},
          cancelToken: cancelToken,
          options: Options(
            headers: {
              'Referer': 'https://www.bilibili.com/',
              'Cookie': cookie,
            },
          ),
        );
        final list = _asMap(_asMap(resp.data)['data'])['result'];
        if (list is! List) continue;
        for (final raw in list.take(4)) {
          if (raw is! Map) continue;
          final candTitle = HtmlCleaner.strip((raw['title'] ?? '').toString());
          final candNorm = TextNormalizer.canonicalTitleKey(candTitle);
          if (candNorm == targetNorm ||
              candNorm.startsWith(targetNorm) ||
              targetNorm.startsWith(candNorm)) {
            final sid = int.tryParse('${raw['season_id'] ?? ''}');
            if (sid != null && sid > 0) {
              seasonId = sid;
              break;
            }
          }
        }
        if (seasonId != null) break;
      }
      if (seasonId == null) return const {};

      final sResp = await _dio.get<dynamic>(
        'https://api.bilibili.com/pgc/view/web/season',
        queryParameters: {'season_id': seasonId},
        cancelToken: cancelToken,
        options: Options(
          headers: {
            'Referer': 'https://www.bilibili.com/',
            'Cookie': cookie,
          },
        ),
      );
      final eps = _asMap(_asMap(sResp.data)['result'])['episodes'];
      if (eps is! List) return const {};
      final out = <int, String>{};
      for (var i = 0; i < eps.length; i++) {
        final ep = eps[i];
        if (ep is! Map) continue;
        final longTitle = (ep['long_title'] ?? '').toString().trim();
        if (longTitle.isNotEmpty) out[i + 1] = longTitle;
      }
      return out;
    } catch (_) {
      return const {};
    }
  }

  Future<Map<int, String>> _fetchBangumiEpisodeTitles(
    String title, {
    CancelToken? cancelToken,
  }) async {
    try {
      final resp = await _dio.post<dynamic>(
        'https://api.bgm.tv/v0/search/subjects',
        queryParameters: {'limit': 3},
        data: {'keyword': title},
        cancelToken: cancelToken,
        options: Options(
          headers: const {'User-Agent': 'xygodcyx/your-cinema (open-source)'},
        ),
      );
      final data = _asMap(resp.data)['data'];
      if (data is! List || data.isEmpty) return const {};
      final targetNorm = TextNormalizer.canonicalTitleKey(title);
      int? subjectId;
      for (final raw in data) {
        if (raw is! Map) continue;
        final nCn = (raw['name_cn'] ?? '').toString();
        final nRaw = (raw['name'] ?? '').toString();
        if (TextNormalizer.canonicalTitleKey(nCn) == targetNorm ||
            TextNormalizer.canonicalTitleKey(nRaw) == targetNorm) {
          subjectId = int.tryParse('${raw['id'] ?? ''}');
          break;
        }
      }
      subjectId ??= int.tryParse('${(data.first as Map)['id'] ?? ''}');
      if (subjectId == null) return const {};

      final epResp = await _dio.get<dynamic>(
        'https://api.bgm.tv/v0/episodes',
        queryParameters: {'subject_id': subjectId, 'type': 0, 'limit': 100},
        cancelToken: cancelToken,
        options: Options(
          headers: const {'User-Agent': 'xygodcyx/your-cinema (open-source)'},
        ),
      );
      final eps = _asMap(epResp.data)['data'];
      if (eps is! List) return const {};
      final out = <int, String>{};
      for (final raw in eps) {
        if (raw is! Map) continue;
        final sortNum = num.tryParse('${raw['sort'] ?? raw['ep'] ?? 0}')?.round() ?? 0;
        final nameCn = (raw['name_cn'] ?? raw['name'] ?? '').toString().trim();
        if (sortNum > 0 && nameCn.isNotEmpty) {
          out[sortNum] = nameCn;
        }
      }
      return out;
    } catch (_) {
      return const {};
    }
  }

  static String _stripEpisodePrefix(String raw, String showTitle) {
    var s = raw.trim();
    if (s.isEmpty) return '';
    if (showTitle.isNotEmpty && s.startsWith(showTitle)) {
      s = s.substring(showTitle.length).trim();
    }
    s = s.replaceFirst(RegExp(r'^第\s*\d+\s*[集话期話]\s*[-:：]?\s*'), '').trim();
    if (RegExp(r'^(第?\d+[集话期話]?|正片|预告|花絮)$').hasMatch(s)) return '';
    return s;
  }

  /// 读取影片公开热门短评：优先返回本地缓存，过期或为空时并发拉取豆瓣与 B站公开短评并落盘
  Future<List<PublicComment>> fetchComments({
    required String title,
    String doubanId = '',
    CancelToken? cancelToken,
    bool forceRefresh = false,
  }) async {
    final cleanTitle = _cleanTitle(title);
    if (cleanTitle.isEmpty) return const [];
    final videoKey = TextNormalizer.canonicalTitleKey(cleanTitle);
    if (videoKey.isEmpty) return const [];

    final cached = await _db.getCachedComments(videoKey);
    final now = DateTime.now().millisecondsSinceEpoch;
    if (!forceRefresh &&
        cached.isNotEmpty &&
        now - cached.first.fetchedAt < _cacheTtlMs) {
      return cached;
    }

    final results = await Future.wait([
      _fetchDoubanComments(
        videoKey: videoKey,
        title: cleanTitle,
        doubanId: doubanId,
        now: now,
        cancelToken: cancelToken,
      ),
      _fetchBiliComments(
        videoKey: videoKey,
        title: cleanTitle,
        now: now,
        cancelToken: cancelToken,
      ),
    ]);

    final merged = mergeComments(results[0], results[1]);
    if (merged.isNotEmpty) {
      await _db.replaceCachedComments(videoKey, merged);
      return merged;
    }
    return cached;
  }

  Future<List<PublicComment>> _fetchDoubanComments({
    required String videoKey,
    required String title,
    required String doubanId,
    required int now,
    CancelToken? cancelToken,
  }) async {
    try {
      var sid = doubanId.trim();
      var targetType = 'movie';

      if (sid.isEmpty) {
        final searchResp = await _dio.get<dynamic>(
          'https://m.douban.com/rexxar/api/v2/search/movie',
          queryParameters: {'q': title, 'count': 5},
          cancelToken: cancelToken,
          options: Options(
            headers: const {'Referer': 'https://m.douban.com/search/'},
          ),
        );
        final decoded = _asMap(searchResp.data);
        final items = decoded['items'];
        if (items is List && items.isNotEmpty) {
          final picked = _pickBestDoubanTarget(items, title);
          if (picked != null) {
            sid = picked.id;
            targetType = picked.type;
          }
        }
      }

      if (sid.isEmpty) return const [];

      // 若指定了 doubanId，先按 movie 试探，空再回退 tv
      for (final typ in {targetType, targetType == 'movie' ? 'tv' : 'movie'}) {
        try {
          final resp = await _dio.get<dynamic>(
            'https://m.douban.com/rexxar/api/v2/$typ/$sid/interests',
            queryParameters: {'count': 25, 'order_by': 'hot', 'start': 0},
            cancelToken: cancelToken,
            options: Options(
              headers: {'Referer': 'https://m.douban.com/movie/subject/$sid/'},
            ),
          );
          final parsed = parseDoubanInterests(
            _asMap(resp.data),
            videoKey: videoKey,
            nowMs: now,
          );
          if (parsed.isNotEmpty) return parsed;
        } catch (_) {
          // 尝试另一种类型
        }
      }
      return const [];
    } catch (_) {
      return const [];
    }
  }

  Future<String> _ensureBiliCookie(CancelToken? cancelToken) async {
    if (_biliCookie != null && _biliCookie!.isNotEmpty) return _biliCookie!;
    try {
      final resp = await _dio.get<dynamic>(
        'https://api.bilibili.com/x/frontend/finger/spi',
        cancelToken: cancelToken,
      );
      final data = _asMap(_asMap(resp.data)['data']);
      final b3 = (data['b_3'] ?? '').toString();
      final b4 = (data['b_4'] ?? '').toString();
      if (b3.isNotEmpty) {
        _biliCookie = 'buvid3=$b3; buvid4=$b4';
        return _biliCookie!;
      }
    } catch (_) {}
    return 'buvid3=infoc';
  }

  Future<List<PublicComment>> _fetchBiliComments({
    required String videoKey,
    required String title,
    required int now,
    CancelToken? cancelToken,
  }) async {
    try {
      final cookie = await _ensureBiliCookie(cancelToken);
      int? mediaId;
      final targetNorm = TextNormalizer.canonicalTitleKey(title);

      for (final stype in const ['media_ft', 'media_bangumi']) {
        final resp = await _dio.get<dynamic>(
          'https://api.bilibili.com/x/web-interface/search/type',
          queryParameters: {'search_type': stype, 'keyword': title},
          cancelToken: cancelToken,
          options: Options(
            headers: {
              'Referer': 'https://www.bilibili.com/',
              'Cookie': cookie,
            },
          ),
        );
        final list = _asMap(_asMap(resp.data)['data'])['result'];
        if (list is List) {
          for (final raw in list.take(4)) {
            if (raw is! Map) continue;
            final candTitle = HtmlCleaner.strip((raw['title'] ?? '').toString());
            final candNorm = TextNormalizer.canonicalTitleKey(candTitle);
            if (candNorm == targetNorm ||
                candNorm.startsWith(targetNorm) ||
                targetNorm.startsWith(candNorm)) {
              final mid = int.tryParse('${raw['media_id'] ?? ''}');
              if (mid != null && mid > 0) {
                mediaId = mid;
                break;
              }
            }
          }
        }
        if (mediaId != null) break;
      }

      if (mediaId == null) return const [];

      final revResp = await _dio.get<dynamic>(
        'https://api.bilibili.com/pgc/review/short/list',
        queryParameters: {'media_id': mediaId, 'ps': 15, 'sort': 0},
        cancelToken: cancelToken,
        options: Options(
          headers: {
            'Referer': 'https://www.bilibili.com/',
            'Cookie': cookie,
          },
        ),
      );
      return parseBilibiliShortReviews(
        _asMap(revResp.data),
        videoKey: videoKey,
        nowMs: now,
      );
    } catch (_) {
      return const [];
    }
  }

  static ({String id, String type})? _pickBestDoubanTarget(
    List<dynamic> items,
    String title,
  ) {
    final targetNorm = TextNormalizer.canonicalTitleKey(title);
    ({String id, String type})? fallback;
    for (final raw in items) {
      if (raw is! Map) continue;
      final tType = (raw['target_type'] ?? 'movie').toString();
      if (tType != 'movie' && tType != 'tv') continue;
      final target = raw['target'];
      if (target is! Map) continue;
      final id = (target['id'] ?? '').toString().trim();
      final tTitle = (target['title'] ?? '').toString().trim();
      if (id.isEmpty || tTitle.isEmpty) continue;
      fallback ??= (id: id, type: tType);
      final candNorm = TextNormalizer.canonicalTitleKey(tTitle);
      if (candNorm == targetNorm) {
        return (id: id, type: tType);
      }
    }
    return fallback;
  }

  static List<PublicComment> parseDoubanInterests(
    Map<String, dynamic> payload, {
    required String videoKey,
    required int nowMs,
  }) {
    final list = payload['interests'];
    if (list is! List) return const [];
    final out = <PublicComment>[];
    for (final raw in list) {
      if (raw is! Map) continue;
      final content = HtmlCleaner.strip((raw['comment'] ?? '').toString());
      if (content.length < 2) continue;
      final user = raw['user'] is Map ? raw['user'] as Map : const {};
      final author = (user['name'] ?? '豆友').toString().trim();
      final avatar = (user['avatar'] ?? '').toString().trim();
      final rating = raw['rating'] is Map ? raw['rating'] as Map : const {};
      final stars = (num.tryParse('${rating['value'] ?? 0}')?.round() ?? 0)
          .clamp(0, 5);
      final likes = int.tryParse('${raw['vote_count'] ?? 0}') ?? 0;
      final rawTime = (raw['create_time'] ?? '').toString().trim();
      final dateText = rawTime.length >= 10 ? rawTime.substring(0, 10) : rawTime;

      out.add(
        PublicComment(
          videoKey: videoKey,
          source: '豆瓣',
          author: author.isEmpty ? '豆友' : author,
          avatarUrl: avatar,
          ratingStars: stars,
          content: content,
          likes: likes,
          createdText: dateText,
          fetchedAt: nowMs,
        ),
      );
    }
    return out;
  }

  static List<PublicComment> parseBilibiliShortReviews(
    Map<String, dynamic> payload, {
    required String videoKey,
    required int nowMs,
  }) {
    final data = payload['data'];
    final list = data is Map ? data['list'] : null;
    if (list is! List) return const [];
    final out = <PublicComment>[];
    for (final raw in list) {
      if (raw is! Map) continue;
      final content = HtmlCleaner.strip((raw['content'] ?? '').toString());
      if (content.length < 2) continue;
      final authorMap = raw['author'] is Map ? raw['author'] as Map : const {};
      final author = (authorMap['uname'] ?? 'B站观众').toString().trim();
      final avatar = (authorMap['avatar'] ?? '').toString().trim();
      final score10 = num.tryParse('${raw['score'] ?? 0}') ?? 0;
      final stars = (score10 / 2).round().clamp(0, 5);
      final stat = raw['stat'] is Map ? raw['stat'] as Map : const {};
      final likes = int.tryParse('${stat['likes'] ?? 0}') ?? 0;
      final ctimeSec = int.tryParse('${raw['ctime'] ?? 0}') ?? 0;
      var dateText = '';
      if (ctimeSec > 0) {
        final dt = DateTime.fromMillisecondsSinceEpoch(ctimeSec * 1000);
        dateText =
            '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';
      }

      out.add(
        PublicComment(
          videoKey: videoKey,
          source: 'B站',
          author: author.isEmpty ? 'B站观众' : author,
          avatarUrl: avatar,
          ratingStars: stars,
          content: content,
          likes: likes,
          createdText: dateText,
          fetchedAt: nowMs,
        ),
      );
    }
    return out;
  }

  static List<PublicComment> mergeComments(
    List<PublicComment> douban,
    List<PublicComment> bili,
  ) {
    final seen = <String>{};
    final out = <PublicComment>[];

    void addUnique(PublicComment c) {
      final fp = TextNormalizer.normalize(c.content);
      final key = fp.length > 24 ? fp.substring(0, 24) : fp;
      if (key.isEmpty || !seen.add(key)) return;
      out.add(c);
    }

    // 按热度穿插合并豆瓣与 B站热评，社区感更自然
    final maxLen = douban.length > bili.length ? douban.length : bili.length;
    for (var i = 0; i < maxLen; i++) {
      if (i < douban.length) addUnique(douban[i]);
      if (i < bili.length) addUnique(bili[i]);
    }
    return out.take(36).toList();
  }

  static String _cleanTitle(String raw) {
    return raw
        .replaceAll(RegExp(r'\b(TC|TS|HD|BD|DVD|1080P|720P|4K)\b', caseSensitive: false), '')
        .replaceAll(RegExp(r'(国语|粤语|中字|抢先版|完整版|未删减版|高清版)$'), '')
        .trim();
  }

  static Map<String, dynamic> _asMap(dynamic data) {
    if (data is Map<String, dynamic>) return data;
    if (data is Map) return Map<String, dynamic>.from(data);
    if (data is String && data.trim().startsWith('{')) {
      try {
        final d = jsonDecode(data);
        if (d is Map) return Map<String, dynamic>.from(d);
      } catch (_) {}
    }
    return const {};
  }
}
