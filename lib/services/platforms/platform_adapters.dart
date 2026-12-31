import 'package:dio/dio.dart';
import 'package:xml/xml.dart';

import '../../data/models/platform_models.dart';

class RawWatchlistEntry {
  const RawWatchlistEntry({
    required this.externalId,
    required this.title,
    this.originalTitle = '',
    this.year = '',
    this.releaseDate = '',
    this.coverUrl = '',
    this.score = '',
    this.director = '',
    this.actors = '',
    this.genres = '',
    this.mediaType = 'movie',
    required this.addedAt,
  });

  final String externalId;
  final String title;
  final String originalTitle;
  final String year;
  final String releaseDate;
  final String coverUrl;
  final String score;
  final String director;
  final String actors;
  final String genres;
  final String mediaType;
  final int addedAt;
}

abstract class PlatformAdapter {
  MediaPlatform get platform;

  Future<List<RawWatchlistEntry>> fetchWatchlist(
    PlatformAccount account, {
    CancelToken? cancelToken,
  });
}

class PlatformAdapterRegistry {
  PlatformAdapterRegistry({Dio? dio})
      : _adapters = {
          MediaPlatform.douban: DoubanPlatformAdapter(dio: dio),
          MediaPlatform.bangumi: BangumiPlatformAdapter(dio: dio),
          MediaPlatform.tmdb: TmdbPlatformAdapter(dio: dio),
          MediaPlatform.trakt: TraktPlatformAdapter(dio: dio),
          MediaPlatform.letterboxd: LetterboxdPlatformAdapter(dio: dio),
        };

  final Map<MediaPlatform, PlatformAdapter> _adapters;

  PlatformAdapter forPlatform(MediaPlatform platform) => _adapters[platform]!;
}

/// 豆瓣适配器：支持豆瓣 ID / 个人主页链接，通过 Rexxar 官方接口同步「想看/在看」，
/// 若被限流自动降级到豆瓣公开 RSS Feed。
class DoubanPlatformAdapter implements PlatformAdapter {
  DoubanPlatformAdapter({Dio? dio})
      : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 8),
                receiveTimeout: const Duration(seconds: 12),
              ),
            );

  final Dio _dio;

  @override
  MediaPlatform get platform => MediaPlatform.douban;

  static String extractUserId(String raw) {
    final trimmed = raw.trim();
    final match = RegExp(r'douban\.com/people/([^/?#]+)').firstMatch(trimmed);
    if (match != null) return match.group(1)!.trim();
    return trimmed.replaceAll('/', '');
  }

  @override
  Future<List<RawWatchlistEntry>> fetchWatchlist(
    PlatformAccount account, {
    CancelToken? cancelToken,
  }) async {
    final uid = extractUserId(account.identifier);
    if (uid.isEmpty) throw StateError('无效的豆瓣 ID');

    final statuses = account.includeDoing ? const ['mark', 'doing'] : const ['mark'];
    final collected = <RawWatchlistEntry>[];
    final seen = <String>{};

    var rexxarSucceeded = false;
    for (final st in statuses) {
      try {
        final headers = <String, String>{
          'User-Agent':
              'Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148',
          'Referer': 'https://m.douban.com/',
          if (account.token.trim().isNotEmpty) 'Cookie': account.token.trim(),
        };
        final resp = await _dio.get<dynamic>(
          'https://m.douban.com/rexxar/api/v2/user/$uid/interests',
          queryParameters: {
            'type': 'movie',
            'status': st,
            'count': 50,
            'start': 0,
          },
          cancelToken: cancelToken,
          options: Options(headers: headers),
        );
        if (resp.data is Map<String, dynamic>) {
          rexxarSucceeded = true;
          final parsed = parseRexxarInterests(resp.data as Map<String, dynamic>);
          for (final item in parsed) {
            if (seen.add(item.externalId)) collected.add(item);
          }
        }
      } catch (_) {}
    }

    if (rexxarSucceeded) return collected;

    // 降级：豆瓣公开 RSS Feed
    final rssResp = await _dio.get<String>(
      'https://www.douban.com/feed/people/$uid/interests',
      cancelToken: cancelToken,
      options: Options(
        responseType: ResponseType.plain,
        headers: const {
          'User-Agent':
              'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
        },
      ),
    );
    return parseDoubanRss(
      rssResp.data ?? '',
      includeDoing: account.includeDoing,
    );
  }

  static List<RawWatchlistEntry> parseRexxarInterests(
    Map<String, dynamic> data,
  ) {
    final interests = data['interests'];
    if (interests is! List) return const [];
    final out = <RawWatchlistEntry>[];

    for (final raw in interests) {
      if (raw is! Map<String, dynamic>) continue;
      final subj = raw['subject'];
      if (subj is! Map<String, dynamic>) continue;

      final title = (subj['title'] ?? '').toString().trim();
      final id = (subj['id'] ?? '').toString().trim();
      if (title.isEmpty || id.isEmpty) continue;

      final rating = subj['rating'];
      var score = '';
      if (rating is Map<String, dynamic> && rating['value'] is num) {
        final v = (rating['value'] as num).toDouble();
        if (v > 0) score = v.toStringAsFixed(1);
      }

      var cover = '';
      final pic = subj['pic'] ?? subj['cover'];
      if (pic is Map<String, dynamic>) {
        cover = (pic['normal'] ?? pic['large'] ?? pic['url'] ?? '').toString();
      } else if (pic is String) {
        cover = pic;
      }

      String joinNames(dynamic list, int maxCount) {
        if (list is! List) return '';
        return list
            .take(maxCount)
            .map((e) => e is Map<String, dynamic> ? (e['name'] ?? '') : '$e')
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .join(' / ');
      }

      final pubdate = subj['pubdate'];
      final releaseDate =
          (pubdate is List && pubdate.isNotEmpty) ? '${pubdate.first}' : '';
      final genres = (subj['genres'] is List)
          ? (subj['genres'] as List).map((e) => '$e').join(' ')
          : '';

      final createTime = (raw['create_time'] ?? '').toString();
      final addedAt = DateTime.tryParse(createTime.replaceFirst(' ', 'T'))
              ?.millisecondsSinceEpoch ??
          DateTime.now().millisecondsSinceEpoch;

      out.add(
        RawWatchlistEntry(
          externalId: id,
          title: title,
          year: (subj['year'] ?? '').toString(),
          releaseDate: releaseDate,
          coverUrl: cover,
          score: score,
          director: joinNames(subj['directors'], 3),
          actors: joinNames(subj['actors'], 5),
          genres: genres,
          mediaType: subj['type'] == 'tv' ? 'tv' : 'movie',
          addedAt: addedAt,
        ),
      );
    }
    return out;
  }

  static List<RawWatchlistEntry> parseDoubanRss(
    String xmlText, {
    bool includeDoing = false,
  }) {
    if (xmlText.trim().isEmpty) return const [];
    final doc = XmlDocument.parse(xmlText);
    final out = <RawWatchlistEntry>[];

    for (final item in doc.findAllElements('item')) {
      final rawTitle = item.findElements('title').firstOrNull?.innerText.trim() ?? '';
      final link = item.findElements('link').firstOrNull?.innerText.trim() ?? '';
      if (!link.contains('movie.douban.com/subject/')) continue;

      final isWish = rawTitle.startsWith('想看');
      final isDoing = rawTitle.startsWith('在看');
      if (!isWish && !(includeDoing && isDoing)) continue;

      final cleanTitle = rawTitle.replaceFirst(RegExp(r'^(想看|在看)'), '').trim();
      final idMatch = RegExp(r'/subject/(\d+)').firstMatch(link);
      final id = idMatch?.group(1) ?? cleanTitle;

      final desc = item.findElements('description').firstOrNull?.innerText ?? '';
      final imgMatch = RegExp(r'<img[^>]+src="([^"]+)"').firstMatch(desc);

      out.add(
        RawWatchlistEntry(
          externalId: id,
          title: cleanTitle,
          coverUrl: imgMatch?.group(1) ?? '',
          addedAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );
    }
    return out;
  }
}

/// Bangumi（番组计划）官方 Open API v0 适配器
class BangumiPlatformAdapter implements PlatformAdapter {
  BangumiPlatformAdapter({Dio? dio})
      : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 8),
                receiveTimeout: const Duration(seconds: 12),
              ),
            );

  final Dio _dio;

  @override
  MediaPlatform get platform => MediaPlatform.bangumi;

  @override
  Future<List<RawWatchlistEntry>> fetchWatchlist(
    PlatformAccount account, {
    CancelToken? cancelToken,
  }) async {
    final user = account.identifier.trim();
    if (user.isEmpty) throw StateError('无效的 Bangumi 用户名');

    final headers = <String, String>{
      'User-Agent': 'your-cinema/1.0 (https://github.com/xygodcyx/your-cinema)',
      if (account.token.trim().isNotEmpty)
        'Authorization': 'Bearer ${account.token.trim()}',
    };

    // subject_type: 2=动画, 6=三次元剧集/电影；type: 1=想看, 3=在看
    final types = account.includeDoing ? const [1, 3] : const [1];
    final subjects = const [2, 6];
    final collected = <RawWatchlistEntry>[];
    final seen = <String>{};

    for (final st in subjects) {
      for (final ct in types) {
        try {
          final resp = await _dio.get<dynamic>(
            'https://api.bgm.tv/v0/users/$user/collections',
            queryParameters: {
              'subject_type': st,
              'type': ct,
              'limit': 50,
            },
            cancelToken: cancelToken,
            options: Options(headers: headers),
          );
          if (resp.data is Map<String, dynamic>) {
            for (final item in parseCollections(
              resp.data as Map<String, dynamic>,
              isAnime: st == 2,
            )) {
              if (seen.add(item.externalId)) collected.add(item);
            }
          }
        } catch (_) {}
      }
    }
    return collected;
  }

  static List<RawWatchlistEntry> parseCollections(
    Map<String, dynamic> data, {
    bool isAnime = true,
  }) {
    final list = data['data'];
    if (list is! List) return const [];
    final out = <RawWatchlistEntry>[];
    for (final raw in list) {
      if (raw is! Map<String, dynamic>) continue;
      final subj = raw['subject'];
      if (subj is! Map<String, dynamic>) continue;

      final id = (subj['id'] ?? '').toString();
      final nameCn = (subj['name_cn'] ?? '').toString().trim();
      final nameOrig = (subj['name'] ?? '').toString().trim();
      final title = nameCn.isNotEmpty ? nameCn : nameOrig;
      if (title.isEmpty || id.isEmpty) continue;

      final date = (subj['date'] ?? '').toString();
      final year = date.length >= 4 ? date.substring(0, 4) : '';
      final images = subj['images'];
      var cover = '';
      if (images is Map<String, dynamic>) {
        cover = (images['common'] ?? images['medium'] ?? images['large'] ?? '')
            .toString();
      }
      final scoreVal = subj['score'];
      final score = (scoreVal is num && scoreVal > 0)
          ? scoreVal.toStringAsFixed(1)
          : '';
      final updatedStr = (raw['updated_at'] ?? '').toString();
      final addedAt = DateTime.tryParse(updatedStr)?.millisecondsSinceEpoch ??
          DateTime.now().millisecondsSinceEpoch;

      out.add(
        RawWatchlistEntry(
          externalId: id,
          title: title,
          originalTitle: nameOrig != title ? nameOrig : '',
          year: year,
          releaseDate: date,
          coverUrl: cover,
          score: score,
          mediaType: isAnime ? 'tv' : 'movie',
          addedAt: addedAt,
        ),
      );
    }
    return out;
  }
}

/// TMDB Official API v3 适配器（支持账号 Watchlist 与公开 List: `list:<id>`）
class TmdbPlatformAdapter implements PlatformAdapter {
  TmdbPlatformAdapter({Dio? dio})
      : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 8),
                receiveTimeout: const Duration(seconds: 12),
              ),
            );

  final Dio _dio;

  @override
  MediaPlatform get platform => MediaPlatform.tmdb;

  @override
  Future<List<RawWatchlistEntry>> fetchWatchlist(
    PlatformAccount account, {
    CancelToken? cancelToken,
  }) async {
    final token = account.token.trim();
    if (token.isEmpty) throw StateError('请填写 TMDB API Token');
    final id = account.identifier.trim();
    if (id.isEmpty) throw StateError('请填写 TMDB 账号 ID 或 list:片单ID');

    final isBearer = token.length > 40;
    final headers = <String, String>{
      'Accept': 'application/json',
      if (isBearer) 'Authorization': 'Bearer $token',
    };
    final baseQp = <String, dynamic>{
      'language': 'zh-CN',
      if (!isBearer) 'api_key': token,
    };

    if (id.toLowerCase().startsWith('list:')) {
      final listId = id.substring(5).trim();
      final resp = await _dio.get<dynamic>(
        'https://api.themoviedb.org/3/list/$listId',
        queryParameters: baseQp,
        cancelToken: cancelToken,
        options: Options(headers: headers),
      );
      if (resp.data is Map<String, dynamic>) {
        return parseTmdbItems(
          (resp.data as Map<String, dynamic>)['items'] as List<dynamic>? ??
              const [],
        );
      }
      return const [];
    }

    final collected = <RawWatchlistEntry>[];
    for (final kind in const ['movies', 'tv']) {
      try {
        final resp = await _dio.get<dynamic>(
          'https://api.themoviedb.org/3/account/$id/watchlist/$kind',
          queryParameters: {...baseQp, 'sort_by': 'created_at.desc'},
          cancelToken: cancelToken,
          options: Options(headers: headers),
        );
        if (resp.data is Map<String, dynamic>) {
          collected.addAll(
            parseTmdbItems(
              (resp.data as Map<String, dynamic>)['results'] as List<dynamic>? ??
                  const [],
              fallbackMediaType: kind == 'tv' ? 'tv' : 'movie',
            ),
          );
        }
      } catch (_) {}
    }
    return collected;
  }

  static List<RawWatchlistEntry> parseTmdbItems(
    List<dynamic> list, {
    String fallbackMediaType = 'movie',
  }) {
    final out = <RawWatchlistEntry>[];
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final raw in list) {
      if (raw is! Map<String, dynamic>) continue;
      final id = (raw['id'] ?? '').toString();
      final title = (raw['title'] ?? raw['name'] ?? '').toString().trim();
      final orig =
          (raw['original_title'] ?? raw['original_name'] ?? '').toString().trim();
      if (title.isEmpty || id.isEmpty) continue;

      final date =
          (raw['release_date'] ?? raw['first_air_date'] ?? '').toString();
      final year = date.length >= 4 ? date.substring(0, 4) : '';
      final posterPath = (raw['poster_path'] ?? '').toString();
      final cover = posterPath.isNotEmpty
          ? 'https://image.tmdb.org/t/p/w342$posterPath'
          : '';
      final vote = raw['vote_average'];
      final score = (vote is num && vote > 0) ? vote.toStringAsFixed(1) : '';
      final mediaType =
          (raw['media_type'] ?? fallbackMediaType).toString() == 'tv'
              ? 'tv'
              : 'movie';

      out.add(
        RawWatchlistEntry(
          externalId: '$mediaType:$id',
          title: title,
          originalTitle: orig != title ? orig : '',
          year: year,
          releaseDate: date,
          coverUrl: cover,
          score: score,
          mediaType: mediaType,
          addedAt: now,
        ),
      );
    }
    return out;
  }
}

/// Trakt Official API v2 适配器
class TraktPlatformAdapter implements PlatformAdapter {
  TraktPlatformAdapter({Dio? dio})
      : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 8),
                receiveTimeout: const Duration(seconds: 12),
              ),
            );

  final Dio _dio;

  @override
  MediaPlatform get platform => MediaPlatform.trakt;

  @override
  Future<List<RawWatchlistEntry>> fetchWatchlist(
    PlatformAccount account, {
    CancelToken? cancelToken,
  }) async {
    final user = account.identifier.trim();
    final clientId = account.token.trim();
    if (user.isEmpty || clientId.isEmpty) {
      throw StateError('请填写 Trakt 用户名与 Client ID');
    }

    final resp = await _dio.get<dynamic>(
      'https://api.trakt.tv/users/$user/watchlist',
      cancelToken: cancelToken,
      options: Options(
        headers: {
          'Content-Type': 'application/json',
          'trakt-api-version': '2',
          'trakt-api-key': clientId,
        },
      ),
    );
    if (resp.data is List) {
      return parseTraktWatchlist(resp.data as List<dynamic>);
    }
    return const [];
  }

  static List<RawWatchlistEntry> parseTraktWatchlist(List<dynamic> list) {
    final out = <RawWatchlistEntry>[];
    for (final raw in list) {
      if (raw is! Map<String, dynamic>) continue;
      final type = (raw['type'] ?? 'movie').toString();
      final body = (raw['movie'] ?? raw['show']) as Map<String, dynamic>?;
      if (body == null) continue;
      final title = (body['title'] ?? '').toString().trim();
      if (title.isEmpty) continue;
      final ids = body['ids'] as Map<String, dynamic>? ?? const {};
      final extId = (ids['trakt'] ?? ids['imdb'] ?? title).toString();
      final year = (body['year'] ?? '').toString();
      final listedAt = (raw['listed_at'] ?? '').toString();
      final addedAt = DateTime.tryParse(listedAt)?.millisecondsSinceEpoch ??
          DateTime.now().millisecondsSinceEpoch;

      out.add(
        RawWatchlistEntry(
          externalId: '$type:$extId',
          title: title,
          year: year,
          mediaType: type == 'show' ? 'tv' : 'movie',
          addedAt: addedAt,
        ),
      );
    }
    return out;
  }
}

/// Letterboxd 公开 RSS Watchlist 适配器
class LetterboxdPlatformAdapter implements PlatformAdapter {
  LetterboxdPlatformAdapter({Dio? dio})
      : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 8),
                receiveTimeout: const Duration(seconds: 12),
              ),
            );

  final Dio _dio;

  @override
  MediaPlatform get platform => MediaPlatform.letterboxd;

  @override
  Future<List<RawWatchlistEntry>> fetchWatchlist(
    PlatformAccount account, {
    CancelToken? cancelToken,
  }) async {
    final user = account.identifier.trim().replaceAll('/', '');
    if (user.isEmpty) throw StateError('无效的 Letterboxd 用户名');

    for (final url in [
      'https://letterboxd.com/$user/watchlist/rss/',
      'https://letterboxd.com/$user/rss/',
    ]) {
      try {
        final resp = await _dio.get<String>(
          url,
          cancelToken: cancelToken,
          options: Options(responseType: ResponseType.plain),
        );
        final parsed = parseLetterboxdRss(resp.data ?? '');
        if (parsed.isNotEmpty) return parsed;
      } catch (_) {}
    }
    return const [];
  }

  static List<RawWatchlistEntry> parseLetterboxdRss(String xmlText) {
    if (xmlText.trim().isEmpty) return const [];
    final doc = XmlDocument.parse(xmlText);
    final out = <RawWatchlistEntry>[];
    final now = DateTime.now().millisecondsSinceEpoch;

    for (final item in doc.findAllElements('item')) {
      String byLocalName(String local) {
        for (final el in item.childElements) {
          if (el.name.local == local) return el.innerText.trim();
        }
        return '';
      }

      final filmTitle = byLocalName('filmTitle');
      final fallbackTitle =
          item.findElements('title').firstOrNull?.innerText.trim() ?? '';
      final title = filmTitle.isNotEmpty ? filmTitle : fallbackTitle;
      if (title.isEmpty) continue;

      final year = byLocalName('filmYear');
      final guid = item.findElements('guid').firstOrNull?.innerText.trim() ??
          '$title-$year';
      final desc = item.findElements('description').firstOrNull?.innerText ?? '';
      final imgMatch = RegExp(r'<img[^>]+src="([^"]+)"').firstMatch(desc);

      out.add(
        RawWatchlistEntry(
          externalId: guid,
          title: title,
          year: year,
          coverUrl: imgMatch?.group(1) ?? '',
          addedAt: now,
        ),
      );
    }
    return out;
  }
}
