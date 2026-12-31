import 'package:dio/dio.dart';

import '../data/models/celebrity_models.dart';
import '../data/models/chart_models.dart';
import '../data/models/video_models.dart';

class CelebrityWorksPage {
  const CelebrityWorksPage({
    required this.works,
    required this.total,
    required this.start,
  });

  final List<CelebrityWork> works;
  final int total;
  final int start;

  bool get hasMore => start + works.length < total;
}

class CelebrityProfileBundle {
  const CelebrityProfileBundle({
    required this.detail,
    required this.worksPage,
  });

  final CelebrityDetail detail;
  final CelebrityWorksPage worksPage;
}

/// 豆瓣公开影人资料服务：
/// - 拉取影片演职员表（含真实头像、饰演角色、影人 ID）；
/// - 并行拉取影人详细资料与作品列表；
/// - 离线/接口失败时配合本地片库与内置榜单数据生成影人作品与分类索引。
class CelebrityService {
  CelebrityService({Dio? dio})
      : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 6),
                receiveTimeout: const Duration(seconds: 8),
                headers: const {
                  'User-Agent':
                      'Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148',
                  'Referer': 'https://m.douban.com/movie/',
                },
              ),
            );

  final Dio _dio;
  final Map<String, List<CelebrityCredit>> _creditsCache = {};
  final Map<String, CelebrityDetail> _detailCache = {};
  final Map<String, CelebrityWorksPage> _worksCache = {};
  final Map<String, CelebrityCredit> _nameCreditCache = {};
  final Map<String, Future<CelebrityCredit?>> _nameResolving = {};
  final Map<String, Future<List<CelebrityCredit>>> _creditsLoading = {};

  CelebrityCredit? cachedCelebrityByName(String name) =>
      _nameCreditCache[TextNormalizer.normalize(name)];

  static Map<String, dynamic> _asMap(dynamic value) {
    if (value is Map<String, dynamic>) return value;
    if (value is Map) return value.map((k, v) => MapEntry(k.toString(), v));
    return const {};
  }

  static String _firstNonEmpty(List<dynamic> values) {
    for (final v in values) {
      final s = (v ?? '').toString().trim();
      if (s.isNotEmpty) return s;
    }
    return '';
  }

  static String _mapUrl(dynamic node, [List<String> keys = const ['normal', 'large', 'url']]) {
    if (node is String) return node.trim();
    if (node is! Map) return '';
    for (final key in keys) {
      final v = node[key];
      if (v is String && v.trim().isNotEmpty) return v.trim();
      if (v is Map) {
        final nested = _mapUrl(v, const ['url', 'large', 'normal']);
        if (nested.isNotEmpty) return nested;
      }
    }
    return '';
  }

  static List<String> _stringList(dynamic raw) {
    if (raw is! List) return const [];
    return [
      for (final item in raw)
        if (item != null && item.toString().trim().isNotEmpty)
          item.toString().trim(),
    ];
  }

  Future<String?> resolveSubjectId(
    String title, {
    CancelToken? cancelToken,
  }) async {
    final clean = title.trim();
    if (clean.isEmpty) return null;
    try {
      final resp = await _dio.get<dynamic>(
        'https://m.douban.com/rexxar/api/v2/search/movie',
        queryParameters: {'q': clean, 'count': 5},
        cancelToken: cancelToken,
        options: Options(
          headers: const {'Referer': 'https://m.douban.com/search/'},
        ),
      );
      final data = _asMap(resp.data);
      final items = data['items'];
      if (items is! List) return null;
      final target = TextNormalizer.canonicalTitleKey(clean);
      String? fallback;
      for (final raw in items) {
        if (raw is! Map) continue;
        final targetMap = _asMap(raw['target']);
        final id = (targetMap['id'] ?? raw['target_id'] ?? '').toString().trim();
        final name = (targetMap['title'] ?? '').toString().trim();
        if (id.isEmpty || name.isEmpty) continue;
        fallback ??= id;
        if (TextNormalizer.canonicalTitleKey(name) == target) return id;
      }
      return fallback;
    } catch (_) {
      return null;
    }
  }

  Future<CelebrityCredit?> resolveCelebrityByName(
    String name, {
    String subjectDoubanId = '',
    CancelToken? cancelToken,
  }) async {
    final clean = name.trim();
    final key = TextNormalizer.normalize(clean);
    if (key.isEmpty) return null;
    final cached = _nameCreditCache[key];
    if (cached != null) return cached;
    final inFlight = _nameResolving[key];
    if (inFlight != null) return inFlight;
    final future = _resolveCelebrityByNameInternal(
      clean,
      key,
      subjectDoubanId: subjectDoubanId,
      cancelToken: cancelToken,
    );
    _nameResolving[key] = future;
    try {
      return await future;
    } finally {
      if (identical(_nameResolving[key], future)) {
        _nameResolving.remove(key);
      }
    }
  }

  Future<CelebrityCredit?> _resolveCelebrityByNameInternal(
    String name,
    String normKey, {
    String subjectDoubanId = '',
    CancelToken? cancelToken,
  }) async {
    // 1) 优先复用已知作品条目的演职员表（带真实头像与影人 ID，且结果会被缓存）
    final subjectId = subjectDoubanId.trim();
    if (subjectId.isNotEmpty) {
      final credits = await fetchVideoCredits(
        doubanId: subjectId,
        cancelToken: cancelToken,
      );
      for (final credit in credits) {
        if (TextNormalizer.normalize(credit.name) == normKey) {
          if (credit.avatarUrl.isNotEmpty || credit.id.isNotEmpty) {
            _nameCreditCache[normKey] = credit;
          }
          return credit;
        }
      }
    }

    // 2) 回退豆瓣联想搜索接口（返回影人头像、影人 ID 与外文名）
    try {
      final resp = await _dio.get<dynamic>(
        'https://movie.douban.com/j/subject_suggest',
        queryParameters: {'q': name},
        cancelToken: cancelToken,
        options: Options(
          headers: const {
            'User-Agent':
                'Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148',
            'Referer': 'https://movie.douban.com/',
          },
        ),
      );
      final data = resp.data;
      if (data is List) {
        for (final raw in data) {
          if (raw is! Map) continue;
          if ((raw['type'] ?? '').toString() != 'celebrity') continue;
          final title = (raw['title'] ?? '').toString().trim();
          final id = (raw['id'] ?? '').toString().trim();
          if (id.isEmpty) continue;
          if (title.isNotEmpty &&
              TextNormalizer.normalize(title) != normKey) {
            continue;
          }
          final credit = CelebrityCredit(
            id: id,
            name: title.isNotEmpty ? title : name,
            latinName: (raw['sub_title'] ?? '').toString().trim(),
            avatarUrl: (raw['img'] ?? '').toString().trim(),
          );
          if (credit.avatarUrl.isNotEmpty || credit.id.isNotEmpty) {
            _nameCreditCache[normKey] = credit;
          }
          return credit;
        }
      }
    } catch (_) {}
    return null;
  }

  Future<List<CelebrityCredit>> fetchVideoCredits({
    String doubanId = '',
    String title = '',
    CancelToken? cancelToken,
  }) async {
    var sid = doubanId.trim();
    if (sid.isEmpty && title.trim().isNotEmpty) {
      sid = await resolveSubjectId(title, cancelToken: cancelToken) ?? '';
    }
    if (sid.isEmpty) return const [];
    final cached = _creditsCache[sid];
    if (cached != null) return cached;
    final loading = _creditsLoading[sid];
    if (loading != null) return loading;
    final future = _fetchVideoCreditsBySubjectId(sid, cancelToken: cancelToken);
    _creditsLoading[sid] = future;
    try {
      return await future;
    } finally {
      if (identical(_creditsLoading[sid], future)) {
        _creditsLoading.remove(sid);
      }
    }
  }

  Future<List<CelebrityCredit>> _fetchVideoCreditsBySubjectId(
    String sid, {
    CancelToken? cancelToken,
  }) async {
    try {
      final resp = await _dio.get<dynamic>(
        'https://m.douban.com/rexxar/api/v2/movie/$sid/credits',
        cancelToken: cancelToken,
        options: Options(
          headers: {'Referer': 'https://m.douban.com/movie/subject/$sid/'},
        ),
      );
      final parsed = parseCreditsResponse(_asMap(resp.data));
      if (parsed.isNotEmpty) _creditsCache[sid] = parsed;
      return parsed;
    } catch (_) {
      return const [];
    }
  }

  static List<CelebrityCredit> parseCreditsResponse(Map<String, dynamic> data) {
    final items = data['items'];
    if (items is! List) return const [];
    final out = <CelebrityCredit>[];
    for (final raw in items) {
      if (raw is! Map) continue;
      final name = (raw['name'] ?? '').toString().trim();
      if (name.isEmpty) continue;
      final character = (raw['character'] ?? '').toString().trim();
      final simpleCharacter = (raw['simple_character'] ?? '').toString().trim();
      var category = (raw['category'] ?? '').toString().trim();
      if (category.isEmpty) {
        if (character.contains('导演') || simpleCharacter.contains('导演')) {
          category = '导演';
        } else if (character.contains('演员') ||
            character.contains('饰') ||
            simpleCharacter.contains('饰')) {
          category = '演员';
        }
      }
      out.add(
        CelebrityCredit(
          id: (raw['id'] ?? '').toString().trim(),
          name: name,
          latinName: (raw['latin_name'] ?? '').toString().trim(),
          avatarUrl: _mapUrl(raw['avatar']),
          character: character,
          simpleCharacter: simpleCharacter,
          roles: _stringList(raw['roles']),
          category: category,
          title: (raw['title'] ?? '').toString().trim(),
        ),
      );
    }
    return out;
  }

  Future<CelebrityProfileBundle?> fetchCelebrityProfile(
    String celebrityId, {
    int start = 0,
    int count = 30,
    CancelToken? cancelToken,
  }) async {
    final id = celebrityId.trim();
    if (id.isEmpty) return null;
    final results = await Future.wait<dynamic>([
      fetchCelebrityDetail(id, cancelToken: cancelToken),
      fetchCelebrityWorks(
        id,
        start: start,
        count: count,
        cancelToken: cancelToken,
      ),
    ]);
    final detail = results[0] as CelebrityDetail?;
    final worksPage = results[1] as CelebrityWorksPage;
    if (detail == null && worksPage.works.isEmpty) return null;
    return CelebrityProfileBundle(
      detail: detail ??
          CelebrityDetail(
            id: id,
            name: '',
          ),
      worksPage: worksPage,
    );
  }

  Future<CelebrityDetail?> fetchCelebrityDetail(
    String celebrityId, {
    CancelToken? cancelToken,
  }) async {
    final id = celebrityId.trim();
    if (id.isEmpty) return null;
    final cached = _detailCache[id];
    if (cached != null) return cached;
    try {
      final resp = await _dio.get<dynamic>(
        'https://m.douban.com/rexxar/api/v2/celebrity/$id',
        cancelToken: cancelToken,
        options: Options(
          headers: {'Referer': 'https://m.douban.com/movie/'},
        ),
      );
      final parsed = parseCelebrityDetail(_asMap(resp.data), fallbackId: id);
      if (parsed != null) _detailCache[id] = parsed;
      return parsed;
    } catch (_) {
      return null;
    }
  }

  static CelebrityDetail? parseCelebrityDetail(
    Map<String, dynamic> data, {
    String fallbackId = '',
  }) {
    final name = (data['title'] ?? '').toString().trim();
    if (name.isEmpty && data.isEmpty) return null;
    final extra = _asMap(data['extra']);
    final shortInfo = (extra['short_info'] ?? '').toString().trim();
    final rolesRaw = shortInfo.contains('/')
        ? shortInfo.split('/').first.trim()
        : '';
    final roles = rolesRaw.isEmpty
        ? const <String>[]
        : rolesRaw.split(RegExp(r'\s+')).where((e) => e.isNotEmpty).toList();
    final info = <CelebrityInfoItem>[];
    final rawInfo = extra['info'];
    if (rawInfo is List) {
      for (final row in rawInfo) {
        if (row is! List || row.length < 2) continue;
        final label = (row[0] ?? '').toString().trim();
        final value = (row[1] ?? '').toString().trim();
        if (label.isNotEmpty && value.isNotEmpty) {
          info.add(CelebrityInfoItem(label: label, value: value));
        }
      }
    }
    final avatarUrl = _firstNonEmpty([
      _mapUrl(data['cover_img'], const ['url', 'large', 'normal']),
      _mapUrl(data['cover'], const ['large', 'normal', 'url']),
    ]);
    return CelebrityDetail(
      id: fallbackId.trim().isNotEmpty
          ? fallbackId.trim()
          : (data['id'] ?? '').toString().trim(),
      name: name,
      latinName: (data['latin_title'] ?? data['latin_name'] ?? '')
          .toString()
          .trim(),
      avatarUrl: avatarUrl,
      shortInfo: shortInfo,
      url: (data['url'] ?? data['sharing_url'] ?? '').toString().trim(),
      roles: roles,
      info: info,
    );
  }

  Future<CelebrityWorksPage> fetchCelebrityWorks(
    String celebrityId, {
    int start = 0,
    int count = 30,
    CancelToken? cancelToken,
  }) async {
    final id = celebrityId.trim();
    if (id.isEmpty) {
      return const CelebrityWorksPage(works: [], total: 0, start: 0);
    }
    if (start == 0) {
      final cached = _worksCache[id];
      if (cached != null) return cached;
    }
    try {
      final resp = await _dio.get<dynamic>(
        'https://m.douban.com/rexxar/api/v2/celebrity/$id/works',
        queryParameters: {'start': start, 'count': count},
        cancelToken: cancelToken,
        options: Options(
          headers: {'Referer': 'https://m.douban.com/movie/'},
        ),
      );
      final page = parseWorksResponse(_asMap(resp.data), start: start);
      if (start == 0 && page.works.isNotEmpty) {
        _worksCache[id] = page;
      }
      return page;
    } catch (_) {
      return CelebrityWorksPage(works: const [], total: 0, start: start);
    }
  }

  static CelebrityWorksPage parseWorksResponse(
    Map<String, dynamic> data, {
    int start = 0,
  }) {
    final rawWorks = data['works'];
    final works = <CelebrityWork>[];
    if (rawWorks is List) {
      for (final entry in rawWorks) {
        if (entry is! Map) continue;
        final workMap = _asMap(entry['work']);
        if (workMap.isEmpty) continue;
        final work = _parseWork(workMap, roles: _stringList(entry['roles']));
        if (work != null) works.add(work);
      }
    }
    final total = (data['total'] as num?)?.toInt() ??
        ((data['start'] as num?)?.toInt() ?? start) + works.length;
    return CelebrityWorksPage(
      works: works,
      total: total < works.length ? works.length : total,
      start: start,
    );
  }

  static CelebrityWork? _parseWork(
    Map<String, dynamic> work, {
    List<String> roles = const [],
  }) {
    final title = (work['title'] ?? '').toString().trim();
    if (title.isEmpty) return null;
    final rating = _asMap(work['rating']);
    final ratingValue = (rating['value'] as num?)?.toDouble() ?? 0;
    final cardSubtitle = (work['card_subtitle'] ?? '').toString().trim();
    final parsedSubtitle = _parseCardSubtitle(cardSubtitle);
    final yearRaw = (work['year'] ?? '').toString().trim();
    final year = yearRaw.isNotEmpty ? yearRaw : parsedSubtitle.year;
    final directors = <String>[];
    if (work['directors'] is List) {
      for (final d in work['directors'] as List) {
        if (d is Map) {
          final n = (d['name'] ?? '').toString().trim();
          if (n.isNotEmpty) directors.add(n);
        }
      }
    }
    final actors = <String>[];
    if (work['actors'] is List) {
      for (final a in work['actors'] as List) {
        if (a is Map) {
          final n = (a['name'] ?? '').toString().trim();
          if (n.isNotEmpty) actors.add(n);
        }
        if (actors.length >= 8) break;
      }
    }
    final genresRaw = work['genres'];
    final genres = genresRaw is List
        ? genresRaw
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .join(' ')
        : '';
    final coverUrl = _firstNonEmpty([
      _mapUrl(work['pic'], const ['normal', 'large', 'url']),
      (work['cover_url'] ?? '').toString(),
    ]);
    final subtitleParts = cardSubtitle
        .split('/')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    final directorText = directors.isNotEmpty
        ? directors.join(' / ')
        : parsedSubtitle.director;
    final actorText = actors.isNotEmpty
        ? actors.join(' / ')
        : parsedSubtitle.actors;
    final typeRaw = (work['subtype'] ?? work['type'] ?? '').toString();
    return CelebrityWork(
      doubanId: (work['id'] ?? '').toString().trim(),
      title: title,
      coverUrl: coverUrl,
      score: ratingValue > 0 ? ratingValue.toStringAsFixed(1) : '',
      year: year,
      region: parsedSubtitle.region.isNotEmpty
          ? parsedSubtitle.region
          : (subtitleParts.length > 1 ? subtitleParts[1] : ''),
      genres: genres.isNotEmpty ? genres : parsedSubtitle.genres,
      director: directorText,
      actors: actorText,
      mediaType: typeRaw.toLowerCase().contains('tv') ? 'tv' : 'movie',
      roles: roles,
      cardSubtitle: cardSubtitle,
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
    if (parts.length < 3) {
      return (
        year: '',
        region: '',
        genres: '',
        director: '',
        actors: '',
      );
    }
    var idx = 0;
    var year = '';
    var region = '';
    var genres = '';
    var director = '';
    var actors = '';
    final yearMatch = RegExp(r'^(\d{4})').firstMatch(parts[0]);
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

  static CelebrityWork workFromChartEntry(
    ChartEntry entry, {
    List<String> roles = const [],
    int? localVideoId,
  }) {
    return CelebrityWork(
      doubanId: entry.doubanId,
      title: entry.title,
      coverUrl: entry.coverUrl,
      score: entry.score,
      year: entry.year,
      releaseDate: entry.releaseDate,
      region: entry.region,
      genres: entry.genres,
      director: entry.director,
      actors: entry.actors,
      mediaType: entry.mediaType,
      roles: roles,
      localVideoId: localVideoId,
      cardSubtitle: [
        if (entry.displayDate.isNotEmpty) entry.displayDate,
        if (entry.region.isNotEmpty) entry.region,
        if (entry.genres.isNotEmpty) entry.genres,
        if (entry.director.isNotEmpty) entry.director,
        if (entry.actors.isNotEmpty) entry.actors,
      ].join(' / '),
    );
  }

  static CelebrityWork workFromVideoItem(
    VideoItem video, {
    List<String> roles = const [],
  }) {
    return CelebrityWork(
      doubanId: video.doubanId,
      title: video.title,
      coverUrl: video.coverUrl,
      score: video.score,
      year: video.year,
      releaseDate: video.releaseDate,
      region: video.area,
      genres: video.typeName,
      director: video.director,
      actors: video.actors,
      mediaType: video.typeName.contains('剧') ? 'tv' : 'movie',
      roles: roles,
      localVideoId: video.id,
      cardSubtitle: [
        if (video.displayDate.isNotEmpty) video.displayDate,
        if (video.area.isNotEmpty) video.area,
        if (video.typeName.isNotEmpty) video.typeName,
        if (video.director.isNotEmpty) video.director,
        if (video.actors.isNotEmpty) video.actors,
      ].join(' / '),
    );
  }

  static void _addWorkWithRole(
    Map<String, CelebrityWork> map,
    CelebrityWork work,
    String role,
  ) {
    final key = work.dedupeKey;
    final existing = map[key];
    if (existing == null) {
      map[key] = work.copyWith(roles: [role]);
      return;
    }
    final mergedRoles = <String>[...existing.roles];
    if (!mergedRoles.any((r) => r == role)) mergedRoles.add(role);
    map[key] = existing.copyWith(
      roles: mergedRoles,
      localVideoId: existing.localVideoId ?? work.localVideoId,
    );
  }

  static List<CelebrityWork> collectWorksForPerson({
    required String personName,
    required Iterable<ChartEntry> chartEntries,
    required Iterable<VideoItem> libraryVideos,
  }) {
    final map = <String, CelebrityWork>{};
    for (final entry in chartEntries) {
      if (PersonNameUtils.matchesPerson(entry.director, personName)) {
        _addWorkWithRole(
          map,
          workFromChartEntry(entry),
          '导演',
        );
      }
      if (PersonNameUtils.matchesPerson(entry.actors, personName)) {
        _addWorkWithRole(
          map,
          workFromChartEntry(entry),
          '演员',
        );
      }
    }
    for (final video in libraryVideos) {
      if (PersonNameUtils.matchesPerson(video.director, personName)) {
        _addWorkWithRole(
          map,
          workFromVideoItem(video),
          '导演',
        );
      }
      if (PersonNameUtils.matchesPerson(video.actors, personName)) {
        _addWorkWithRole(
          map,
          workFromVideoItem(video),
          '演员',
        );
      }
    }
    final out = map.values.toList();
    out.sort((a, b) {
      final byYear = b.year.compareTo(a.year);
      if (byYear != 0) return byYear;
      return b.title.compareTo(a.title);
    });
    return out;
  }

  static List<CelebrityPersonSummary> buildPeopleIndex({
    required Iterable<ChartEntry> chartEntries,
    required Iterable<VideoItem> libraryVideos,
  }) {
    final people = <String, _PersonAccumulator>{};
    void addPerson(String name, String role, CelebrityWork work) {
      final clean = name.trim();
      if (clean.isEmpty) return;
      final key = TextNormalizer.normalize(clean);
      if (key.isEmpty) return;
      final acc = people.putIfAbsent(key, () => _PersonAccumulator(clean));
      if (role == '导演') {
        acc.isDirector = true;
        _addWorkWithRole(acc.works, work, '导演');
      } else {
        acc.isActor = true;
        _addWorkWithRole(acc.works, work, '演员');
      }
    }

    for (final entry in chartEntries) {
      final base = workFromChartEntry(entry);
      for (final name in PersonNameUtils.splitNames(entry.director)) {
        addPerson(name, '导演', base);
      }
      for (final name in PersonNameUtils.splitNames(entry.actors)) {
        addPerson(name, '演员', base);
      }
    }
    for (final video in libraryVideos) {
      final base = workFromVideoItem(video);
      for (final name in PersonNameUtils.splitNames(video.director)) {
        addPerson(name, '导演', base);
      }
      for (final name in PersonNameUtils.splitNames(video.actors)) {
        addPerson(name, '演员', base);
      }
    }
    final out = people.values
        .map(
          (acc) => CelebrityPersonSummary(
            name: acc.name,
            works: acc.works.values.toList()
              ..sort((a, b) {
                final byYear = b.year.compareTo(a.year);
                if (byYear != 0) return byYear;
                return b.title.compareTo(a.title);
              }),
            isActor: acc.isActor,
            isDirector: acc.isDirector,
          ),
        )
        .toList()
      ..sort((a, b) {
        final byCount = b.workCount.compareTo(a.workCount);
        if (byCount != 0) return byCount;
        return a.name.compareTo(b.name);
      });
    return out;
  }

  static List<CelebrityWork> mergeWorks(
    Iterable<CelebrityWork> primary,
    Iterable<CelebrityWork> fallback,
  ) {
    final map = <String, CelebrityWork>{};
    void add(CelebrityWork work) {
      final key = work.dedupeKey;
      final existing = map[key];
      if (existing == null) {
        map[key] = work;
        return;
      }
      map[key] = existing.copyWith(
        roles: {...existing.roles, ...work.roles}.toList(),
        localVideoId: existing.localVideoId ?? work.localVideoId,
      );
    }

    for (final work in primary) {
      add(work);
    }
    for (final work in fallback) {
      add(work);
    }
    return map.values.toList();
  }
}

class _PersonAccumulator {
  _PersonAccumulator(this.name);

  final String name;
  bool isActor = false;
  bool isDirector = false;
  final Map<String, CelebrityWork> works = {};
}
