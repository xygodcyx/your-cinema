import 'dart:convert';

import 'package:dio/dio.dart';

import '../data/db/app_database.dart';
import '../data/models/community_models.dart';
import '../data/models/video_models.dart';

/// 公开短评与简介只读聚合服务（豆瓣 + B站，默认实时拉取，仅离线下载场景按需读写本地备份）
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

  final AppDatabase _db;
  final Dio _dio;
  String? _biliCookie;

  /// 实时拉取影片简介（仅在离线播放模式下回退读取本地库）
  Future<String> fetchVideoSynopsis({
    required String title,
    String doubanId = '',
    bool useOfflineCache = false,
    CancelToken? cancelToken,
  }) async {
    final clean = _cleanTitle(title);
    final key = TextNormalizer.canonicalTitleKey(clean);
    if (key.isEmpty) return '';

    if (useOfflineCache) {
      try {
        final stored = await _db.findVideoByTitleOrDouban(
          title: clean,
          doubanId: doubanId,
        );
        final cleaned = HtmlCleaner.cleanSynopsis(stored?.summary);
        if (cleaned.isNotEmpty) return cleaned;
      } catch (_) {}
    }

    try {
      var sid = doubanId.trim();
      var targetType = 'movie';
      if (sid.isEmpty) {
        final searchResp = await _dio.get<dynamic>(
          'https://m.douban.com/rexxar/api/v2/search/movie',
          queryParameters: {'q': clean, 'count': 5},
          cancelToken: cancelToken,
          options: Options(
            headers: const {'Referer': 'https://m.douban.com/search/'},
          ),
        );
        final items = _asMap(searchResp.data)['items'];
        if (items is List && items.isNotEmpty) {
          final picked = _pickBestDoubanTarget(items, clean);
          if (picked != null) {
            sid = picked.id;
            targetType = picked.type;
          }
        }
      }
      if (sid.isEmpty) return '';

      final headers = {'Referer': 'https://m.douban.com/movie/subject/$sid/'};
      for (final typ in {targetType, targetType == 'movie' ? 'tv' : 'movie'}) {
        try {
          final resp = await _dio.get<dynamic>(
            'https://m.douban.com/rexxar/api/v2/$typ/$sid',
            cancelToken: cancelToken,
            options: Options(headers: headers),
          );
          final intro = HtmlCleaner.cleanSynopsis(
            (_asMap(resp.data)['intro'] ?? '').toString(),
          );
          if (intro.isNotEmpty) {
            return intro;
          }
        } catch (_) {}
      }
    } catch (_) {}
    return '';
  }

  /// 实时拉取官方分集副标题（供选集列表模式显示各集真实集名，按 1-based 集数索引）
  Future<Map<int, String>> fetchEpisodeTitles({
    required String title,
    CancelToken? cancelToken,
  }) async {
    final clean = _cleanTitle(title);
    final key = TextNormalizer.canonicalTitleKey(clean);
    if (key.isEmpty) return const {};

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
      final searchResults = await Future.wait(
        const ['media_bangumi', 'media_ft'].map((stype) async {
          try {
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
                final candTitle =
                    HtmlCleaner.strip((raw['title'] ?? '').toString());
                final candNorm = TextNormalizer.canonicalTitleKey(candTitle);
                if (candNorm == targetNorm ||
                    candNorm.startsWith(targetNorm) ||
                    targetNorm.startsWith(candNorm)) {
                  final sid = int.tryParse('${raw['season_id'] ?? ''}');
                  if (sid != null && sid > 0) return sid;
                }
              }
            }
          } catch (_) {}
          return null;
        }),
      );
      final seasonId = searchResults.whereType<int>().firstOrNull;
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
      var realIdx = 0;
      for (final ep in eps) {
        if (ep is! Map) continue;
        final sectionType = int.tryParse('${ep['section_type'] ?? 0}') ?? 0;
        final pv = int.tryParse('${ep['pv'] ?? 0}') ?? 0;
        final badge = (ep['badge'] ?? '').toString().trim();
        if (sectionType != 0 || pv == 1 || badge.contains('预告')) continue;
        realIdx++;
        final longTitle = (ep['long_title'] ?? '').toString().trim();
        if (longTitle.isNotEmpty) out[realIdx] = longTitle;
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

  /// 读取影片公开热门短评与长评：
  /// - 默认在线场景实时并发拉取豆瓣与 B站最新评论，不读写 SQLite 缓存；
  /// - 仅在离线下载（`saveForOffline: true`）或离线播放（`useOfflineCache: true`）时读写本地离线备份。
  Future<List<PublicComment>> fetchComments({
    required String title,
    String doubanId = '',
    CancelToken? cancelToken,
    bool forceRefresh = false,
    bool useOfflineCache = false,
    bool saveForOffline = false,
  }) async {
    final cleanTitle = _cleanTitle(title);
    if (cleanTitle.isEmpty) return const [];
    final videoKey = TextNormalizer.canonicalTitleKey(cleanTitle);
    if (videoKey.isEmpty) return const [];

    List<PublicComment> offlineBackup = const [];
    final now = DateTime.now().millisecondsSinceEpoch;
    if (useOfflineCache) {
      offlineBackup = await _db.getCachedComments(videoKey);
      if (!forceRefresh && offlineBackup.isNotEmpty) {
        return offlineBackup;
      }
    }

    final results = await Future.wait([
      _fetchDoubanAllComments(
        videoKey: videoKey,
        title: cleanTitle,
        doubanId: doubanId,
        now: now,
        cancelToken: cancelToken,
      ),
      _fetchBiliAllComments(
        videoKey: videoKey,
        title: cleanTitle,
        now: now,
        cancelToken: cancelToken,
      ),
    ]);

    final doubanPack = results[0];
    final biliPack = results[1];
    final mergedShorts = mergeComments(
      doubanPack.shorts,
      biliPack.shorts,
      limit: 120,
    );
    final mergedLongs = mergeComments(
      doubanPack.longs,
      biliPack.longs,
      limit: 36,
    );
    final merged = [...mergedShorts, ...mergedLongs];
    if (merged.isNotEmpty) {
      if (saveForOffline) {
        await _db.replaceCachedComments(videoKey, merged);
      }
      return merged;
    }
    return offlineBackup;
  }

  /// 按需实时获取豆瓣长评完整正文（仅离线模式回写本地备份）
  Future<String> fetchFullLongReview(
    PublicComment comment, {
    CancelToken? cancelToken,
    bool saveForOffline = false,
  }) async {
    if (!comment.isLong ||
        comment.source != '豆瓣' ||
        comment.externalId.isEmpty) {
      return comment.content;
    }
    if (comment.content.length > 700) return comment.content;
    try {
      final rid = comment.externalId;
      final resp = await _dio.get<dynamic>(
        'https://m.douban.com/rexxar/api/v2/review/$rid',
        cancelToken: cancelToken,
        options: Options(
          headers: {'Referer': 'https://m.douban.com/movie/review/$rid/'},
        ),
      );
      final rawHtml = (_asMap(resp.data)['content'] ?? '').toString();
      final fullText = htmlToParagraphs(rawHtml);
      if (fullText.length > comment.content.length) {
        if (saveForOffline) {
          await _db.updateCachedCommentContent(
            videoKey: comment.videoKey,
            externalId: rid,
            fullContent: fullText,
          );
        }
        return fullText;
      }
    } catch (_) {}
    return comment.content;
  }

  Future<({List<PublicComment> shorts, List<PublicComment> longs})>
      _fetchDoubanAllComments({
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

      if (sid.isEmpty) return (shorts: const <PublicComment>[], longs: const <PublicComment>[]);

      // 解析正确的 movie / tv 类型后并发拉取 2 页热门短评（最多 100 条）+ 1 页热门长评（最多 20 条）
      final headers = {'Referer': 'https://m.douban.com/movie/subject/$sid/'};
      final types = <String>[
        targetType,
        targetType == 'movie' ? 'tv' : 'movie',
      ];
      final probes = await Future.wait(types.map((typ) async {
        try {
          final resp = await _dio.get<dynamic>(
            'https://m.douban.com/rexxar/api/v2/$typ/$sid/interests',
            queryParameters: {'count': 50, 'order_by': 'hot', 'start': 0},
            cancelToken: cancelToken,
            options: Options(headers: headers),
          );
          return (
            typ: typ,
            parsed: parseDoubanInterests(
              _asMap(resp.data),
              videoKey: videoKey,
              nowMs: now,
            ),
          );
        } catch (_) {
          return null;
        }
      }));
      String? resolvedType;
      List<PublicComment> page1Shorts = const [];
      for (final probe in probes) {
        if (probe != null && probe.parsed.isNotEmpty) {
          resolvedType = probe.typ;
          page1Shorts = probe.parsed;
          break;
        }
      }

      if (resolvedType == null) {
        return (shorts: const <PublicComment>[], longs: const <PublicComment>[]);
      }

      final extra = await Future.wait<List<PublicComment>>([
        // 第二页热门短评（50 条）
        () async {
          try {
            final resp = await _dio.get<dynamic>(
              'https://m.douban.com/rexxar/api/v2/$resolvedType/$sid/interests',
              queryParameters: {'count': 50, 'order_by': 'hot', 'start': 50},
              cancelToken: cancelToken,
              options: Options(headers: headers),
            );
            return parseDoubanInterests(
              _asMap(resp.data),
              videoKey: videoKey,
              nowMs: now,
            );
          } catch (_) {
            return const <PublicComment>[];
          }
        }(),
        // 热门长评（20 篇）
        () async {
          try {
            final resp = await _dio.get<dynamic>(
              'https://m.douban.com/rexxar/api/v2/$resolvedType/$sid/reviews',
              queryParameters: {'count': 20, 'order_by': 'hot', 'start': 0},
              cancelToken: cancelToken,
              options: Options(headers: headers),
            );
            return parseDoubanLongReviews(
              _asMap(resp.data),
              videoKey: videoKey,
              nowMs: now,
            );
          } catch (_) {
            return const <PublicComment>[];
          }
        }(),
      ]);

      return (shorts: [...page1Shorts, ...extra[0]], longs: extra[1]);
    } catch (_) {
      return (shorts: const <PublicComment>[], longs: const <PublicComment>[]);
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

  Future<({List<PublicComment> shorts, List<PublicComment> longs})>
      _fetchBiliAllComments({
    required String videoKey,
    required String title,
    required int now,
    CancelToken? cancelToken,
  }) async {
    try {
      final cookie = await _ensureBiliCookie(cancelToken);
      final targetNorm = TextNormalizer.canonicalTitleKey(title);
      final searchResults = await Future.wait(
        const ['media_ft', 'media_bangumi'].map((stype) async {
          try {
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
                final candTitle =
                    HtmlCleaner.strip((raw['title'] ?? '').toString());
                final candNorm = TextNormalizer.canonicalTitleKey(candTitle);
                if (candNorm == targetNorm ||
                    candNorm.startsWith(targetNorm) ||
                    targetNorm.startsWith(candNorm)) {
                  final mid = int.tryParse('${raw['media_id'] ?? ''}');
                  if (mid != null && mid > 0) return mid;
                }
              }
            }
          } catch (_) {}
          return null;
        }),
      );
      final mediaId = searchResults.whereType<int>().firstOrNull;

      if (mediaId == null) {
        return (shorts: const <PublicComment>[], longs: const <PublicComment>[]);
      }

      final headers = {
        'Referer': 'https://www.bilibili.com/',
        'Cookie': cookie,
      };
      final results = await Future.wait<List<PublicComment>>([
        () async {
          try {
            final resp = await _dio.get<dynamic>(
              'https://api.bilibili.com/pgc/review/short/list',
              queryParameters: {'media_id': mediaId, 'ps': 30, 'sort': 0},
              cancelToken: cancelToken,
              options: Options(headers: headers),
            );
            return parseBilibiliShortReviews(
              _asMap(resp.data),
              videoKey: videoKey,
              nowMs: now,
            );
          } catch (_) {
            return const <PublicComment>[];
          }
        }(),
        () async {
          try {
            final resp = await _dio.get<dynamic>(
              'https://api.bilibili.com/pgc/review/long/list',
              queryParameters: {'media_id': mediaId, 'ps': 20, 'sort': 0},
              cancelToken: cancelToken,
              options: Options(headers: headers),
            );
            return parseBilibiliLongReviews(
              _asMap(resp.data),
              videoKey: videoKey,
              nowMs: now,
            );
          } catch (_) {
            return const <PublicComment>[];
          }
        }(),
      ]);

      return (shorts: results[0], longs: results[1]);
    } catch (_) {
      return (shorts: const <PublicComment>[], longs: const <PublicComment>[]);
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

  static List<PublicComment> parseDoubanLongReviews(
    Map<String, dynamic> payload, {
    required String videoKey,
    required int nowMs,
  }) {
    final list = payload['reviews'];
    if (list is! List) return const [];
    final out = <PublicComment>[];
    for (final raw in list) {
      if (raw is! Map) continue;
      final title = HtmlCleaner.strip((raw['title'] ?? '').toString());
      final abstractText = htmlToParagraphs((raw['abstract'] ?? '').toString());
      if (title.isEmpty && abstractText.isEmpty) continue;
      final user = raw['user'] is Map ? raw['user'] as Map : const {};
      final author = (user['name'] ?? '豆友').toString().trim();
      final avatar = (user['avatar'] ?? '').toString().trim();
      final rating = raw['rating'] is Map ? raw['rating'] as Map : const {};
      final stars = (num.tryParse('${rating['value'] ?? 0}')?.round() ?? 0)
          .clamp(0, 5);
      final likes = int.tryParse('${raw['useful_count'] ?? 0}') ?? 0;
      final rawTime = (raw['create_time'] ?? '').toString().trim();
      final dateText = rawTime.length >= 10 ? rawTime.substring(0, 10) : rawTime;
      final extId = (raw['id'] ?? '').toString().trim();

      out.add(
        PublicComment(
          videoKey: videoKey,
          source: '豆瓣',
          author: author.isEmpty ? '豆友' : author,
          avatarUrl: avatar,
          ratingStars: stars,
          content: abstractText,
          likes: likes,
          createdText: dateText,
          kind: 'long',
          title: title,
          externalId: extId,
          fetchedAt: nowMs,
        ),
      );
    }
    return out;
  }

  static List<PublicComment> parseBilibiliLongReviews(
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
      final title = HtmlCleaner.strip((raw['title'] ?? '').toString());
      final content = htmlToParagraphs((raw['content'] ?? '').toString());
      if (title.isEmpty && content.isEmpty) continue;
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
      final extId = (raw['review_id'] ?? '').toString().trim();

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
          kind: 'long',
          title: title,
          externalId: extId,
          fetchedAt: nowMs,
        ),
      );
    }
    return out;
  }

  static String htmlToParagraphs(String raw) {
    if (raw.trim().isEmpty) return '';
    return raw
        .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
        .replaceAll(RegExp(r'</p\s*>', caseSensitive: false), '\n\n')
        .replaceAll(RegExp(r'<[^>]+>'), '')
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll(RegExp(r'\n{3,}'), '\n\n')
        .trim();
  }

  static List<PublicComment> mergeComments(
    List<PublicComment> douban,
    List<PublicComment> bili, {
    int limit = 120,
  }) {
    final seen = <String>{};
    final out = <PublicComment>[];

    void addUnique(PublicComment c) {
      final fp = TextNormalizer.normalize(
        c.title.isNotEmpty ? '${c.title}${c.content}' : c.content,
      );
      final key = fp.length > 28 ? fp.substring(0, 28) : fp;
      if (key.isEmpty || !seen.add(key)) return;
      out.add(c);
    }

    // 穿插合并豆瓣与 B站，优先保留高赞内容
    final maxLen = douban.length > bili.length ? douban.length : bili.length;
    for (var i = 0; i < maxLen; i++) {
      if (i < douban.length) addUnique(douban[i]);
      if (i < bili.length) addUnique(bili[i]);
    }
    return out.take(limit).toList();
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
