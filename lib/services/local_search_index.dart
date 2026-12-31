import 'dart:isolate';

import 'package:pinyin/pinyin.dart';

import '../data/db/app_database.dart';
import '../data/models/chart_models.dart';
import '../data/models/video_models.dart';
import 'douban_chart_service.dart';

class IndexedMediaDoc {
  const IndexedMediaDoc({
    required this.normalizedKey,
    required this.title,
    required this.normTitle,
    required this.fullPinyin,
    required this.initials,
    required this.peoplePinyin,
    required this.peopleText,
    required this.year,
    required this.score,
    required this.coverUrl,
    required this.region,
    required this.genres,
    required this.director,
    required this.actors,
    required this.popularity,
    this.videoId,
    this.inLibrary = false,
  });

  final String normalizedKey;
  final String title;
  final String normTitle;
  final String fullPinyin;
  final String initials;
  final String peoplePinyin;
  final String peopleText;
  final String year;
  final String score;
  final String coverUrl;
  final String region;
  final String genres;
  final String director;
  final String actors;
  final int popularity;
  final int? videoId;
  final bool inLibrary;
}

class LocalSearchMatch {
  const LocalSearchMatch({
    required this.doc,
    required this.matchScore,
    required this.totalScore,
    required this.matchKind,
  });

  final IndexedMediaDoc doc;
  final int matchScore;
  final int totalScore;
  final String matchKind; // exact | prefix | contains | pinyin | initials | fuzzy
}

class _RawDocSeed {
  const _RawDocSeed({
    required this.normalizedKey,
    required this.title,
    required this.subtitle,
    required this.director,
    required this.actors,
    required this.year,
    required this.score,
    required this.coverUrl,
    required this.region,
    required this.genres,
    required this.popularity,
    this.videoId,
    this.inLibrary = false,
  });

  final String normalizedKey;
  final String title;
  final String subtitle;
  final String director;
  final String actors;
  final String year;
  final String score;
  final String coverUrl;
  final String region;
  final String genres;
  final int popularity;
  final int? videoId;
  final bool inLibrary;
}

/// 本地高性能搜索引擎（Isolate 后台构建与评分，不阻塞 UI）：
/// - 支持全拼（liulangdiqiu）、首字母缩写（qyqx / xskdjs）、同音错字（肖神克的救赎）、
///   跳字子序列（流浪球）与编辑距离容错（哈利伯特）；
/// - 融合实时热榜/豆瓣高分/上映年份的热度优先智能排序。
class LocalSearchIndex {
  LocalSearchIndex({
    AppDatabase? db,
    DoubanChartService? chartService,
  })  : _db = db ?? AppDatabase.instance,
        _chartService = chartService ?? DoubanChartService();

  final AppDatabase _db;
  final DoubanChartService _chartService;

  List<IndexedMediaDoc> _docs = const [];
  final Map<String, int> _popularityByKey = {};
  int _builtAtMs = 0;
  Future<void>? _building;

  bool get isReady => _docs.isNotEmpty;

  /// 将外部实时热搜词注入热度表，确保最热词条排在最前
  void boostHotKeywords(List<String> hotTitles) {
    for (var i = 0; i < hotTitles.length; i++) {
      final key = TextNormalizer.canonicalTitleKey(hotTitles[i]);
      if (key.isEmpty) continue;
      final boost = (130 - i * 4).clamp(60, 130);
      final prev = _popularityByKey[key] ?? 0;
      if (boost > prev) _popularityByKey[key] = boost;
    }
  }

  /// 查询某部影片的热度加权值（用于给远端搜索结果做热度优先智能排序）
  int popularityFor(String title, {String year = '', String score = ''}) {
    final key = TextNormalizer.canonicalTitleKey(title);
    var pop = _popularityByKey[key] ?? 0;

    final y = int.tryParse(year.length >= 4 ? year.substring(0, 4) : year) ?? 0;
    if (y >= 2025) {
      pop += 28;
    } else if (y >= 2023) {
      pop += 16;
    } else if (y >= 2020) {
      pop += 8;
    }

    final sc = double.tryParse(score) ?? 0;
    if (sc > 0) pop += (sc * 2.5).round();
    return pop;
  }

  Future<void> ensureBuilt({bool force = false}) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (!force && _docs.isNotEmpty && now - _builtAtMs < 5 * 60 * 1000) {
      return;
    }
    if (_building != null && !force) {
      await _building;
      return;
    }

    _building = _rebuildInternal();
    try {
      await _building;
    } finally {
      _building = null;
    }
  }

  Future<void> _rebuildInternal() async {
    final charts = await _chartService.loadAllStaticEntries();
    final videos = await _db.getLibraryVideos(limit: 2000);

    final byKey = <String, _RawDocSeed>{};

    // 1. 先载入 33 个真实榜单数据并计算热度权重
    for (final c in charts) {
      final key = TextNormalizer.canonicalTitleKey(c.title);
      if (key.isEmpty) continue;
      final pop = _chartPopularity(c);
      final prev = byKey[key];
      if (prev == null || pop > prev.popularity) {
        byKey[key] = _RawDocSeed(
          normalizedKey: key,
          title: c.title,
          subtitle: prev?.subtitle ?? '',
          director: c.director.isNotEmpty ? c.director : (prev?.director ?? ''),
          actors: c.actors.isNotEmpty ? c.actors : (prev?.actors ?? ''),
          year: c.year.isNotEmpty ? c.year : (prev?.year ?? ''),
          score: c.score.isNotEmpty ? c.score : (prev?.score ?? ''),
          coverUrl: c.coverUrl.isNotEmpty ? c.coverUrl : (prev?.coverUrl ?? ''),
          region: c.region.isNotEmpty ? c.region : (prev?.region ?? ''),
          genres: c.genres.isNotEmpty ? c.genres : (prev?.genres ?? ''),
          popularity: pop > (prev?.popularity ?? 0) ? pop : prev!.popularity,
        );
      }
    }

    // 2. 合并本地 SQLite 影片（含手动片库 + 后台静默预采）
    for (final v in videos) {
      final key = v.normalizedKey.isNotEmpty
          ? v.normalizedKey
          : TextNormalizer.canonicalTitleKey(v.title);
      if (key.isEmpty) continue;
      final prev = byKey[key];
      final basePop = prev?.popularity ?? 0;
      final extra = (v.inLibrary ? 12 : 6) + (v.sources.length * 2).clamp(0, 12);
      byKey[key] = _RawDocSeed(
        normalizedKey: key,
        title: v.title,
        subtitle: v.subtitle.isNotEmpty ? v.subtitle : (prev?.subtitle ?? ''),
        director: v.director.isNotEmpty ? v.director : (prev?.director ?? ''),
        actors: v.actors.isNotEmpty ? v.actors : (prev?.actors ?? ''),
        year: v.year.isNotEmpty ? v.year : (prev?.year ?? ''),
        score: v.score.isNotEmpty ? v.score : (prev?.score ?? ''),
        coverUrl: v.coverUrl.isNotEmpty ? v.coverUrl : (prev?.coverUrl ?? ''),
        region: v.area.isNotEmpty ? v.area : (prev?.region ?? ''),
        genres: v.typeName.isNotEmpty ? v.typeName : (prev?.genres ?? ''),
        popularity: basePop + extra,
        videoId: v.id,
        inLibrary: v.inLibrary,
      );
    }

    final seeds = byKey.values.toList();
    // 在独立 Isolate 中计算全拼与拼音首字母，避免主线程掉帧
    final built = await Isolate.run(() => _buildDocsInIsolate(seeds));
    _docs = built;
    for (final d in built) {
      final existing = _popularityByKey[d.normalizedKey] ?? 0;
      if (d.popularity > existing) {
        _popularityByKey[d.normalizedKey] = d.popularity;
      }
    }
    _builtAtMs = DateTime.now().millisecondsSinceEpoch;
  }

  static int _chartPopularity(ChartEntry c) {
    final rankBonus = (45 - c.rank).clamp(0, 45);
    final base = switch (c.chartKey) {
      'hot_movie' || 'hot_tv' => 85 + rankBonus,
      'movie_showing' || 'weekly_movie' => 80 + rankBonus,
      'chinese_tv_weekly' || 'global_tv_weekly' => 75 + rankBonus,
      'douban_top250' => 55 + ((250 - c.rank) ~/ 10),
      _ => 35 + (rankBonus ~/ 2),
    };
    final sc = double.tryParse(c.score) ?? 0;
    return base + (sc * 2).round();
  }

  static List<IndexedMediaDoc> _buildDocsInIsolate(List<_RawDocSeed> seeds) {
    final out = <IndexedMediaDoc>[];
    for (final s in seeds) {
      final normTitle = TextNormalizer.normalize(s.title);
      if (normTitle.isEmpty) continue;
      final py = computePinyinFields(s.title, subtitle: s.subtitle);
      final peopleRaw = '${s.director} ${s.actors}'.trim();
      final peopleNorm = TextNormalizer.normalize(peopleRaw);
      final peoplePy = peopleRaw.isNotEmpty
          ? computePinyinFields(peopleRaw).fullPinyin
          : '';

      out.add(
        IndexedMediaDoc(
          normalizedKey: s.normalizedKey,
          title: s.title,
          normTitle: normTitle,
          fullPinyin: py.fullPinyin,
          initials: py.initials,
          peoplePinyin: peoplePy,
          peopleText: peopleNorm,
          year: s.year,
          score: s.score,
          coverUrl: s.coverUrl,
          region: s.region,
          genres: s.genres,
          director: s.director,
          actors: s.actors,
          popularity: s.popularity,
          videoId: s.videoId,
          inLibrary: s.inLibrary,
        ),
      );
    }
    return out;
  }

  static ({String fullPinyin, String initials}) computePinyinFields(
    String text, {
    String subtitle = '',
  }) {
    final norm = TextNormalizer.normalize(text);
    if (norm.isEmpty) return (fullPinyin: '', initials: '');
    final full = PinyinHelper.getPinyinE(
      norm,
      separator: '',
      defPinyin: '',
      format: PinyinFormat.WITHOUT_TONE,
    ).toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
    final ini = PinyinHelper.getShortPinyin(norm)
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]'), '');

    if (subtitle.isNotEmpty && subtitle.length <= 24) {
      final subNorm = TextNormalizer.normalize(subtitle);
      if (subNorm.isNotEmpty && subNorm != norm) {
        final subFull = PinyinHelper.getPinyinE(
          subNorm,
          separator: '',
          defPinyin: '',
          format: PinyinFormat.WITHOUT_TONE,
        ).toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
        final subIni = PinyinHelper.getShortPinyin(subNorm)
            .toLowerCase()
            .replaceAll(RegExp(r'[^a-z0-9]'), '');
        return (
          fullPinyin: subFull.isNotEmpty ? '$full|$subFull' : full,
          initials: subIni.isNotEmpty ? '$ini|$subIni' : ini,
        );
      }
    }
    return (fullPinyin: full, initials: ini);
  }

  Future<List<LocalSearchMatch>> search(
    String rawQuery, {
    int limit = 24,
  }) async {
    await ensureBuilt();
    final q = rawQuery.trim();
    if (q.isEmpty || _docs.isEmpty) return const [];
    final docs = _docs;
    final popOverrides = Map<String, int>.from(_popularityByKey);
    return Isolate.run(
      () => scoreDocsInIsolate(
        docs: docs,
        rawQuery: q,
        popularityOverrides: popOverrides,
        limit: limit,
      ),
    );
  }

  /// 纯函数评分（供 Isolate 与单元测试复用）
  static List<LocalSearchMatch> scoreDocsInIsolate({
    required List<IndexedMediaDoc> docs,
    required String rawQuery,
    Map<String, int> popularityOverrides = const {},
    int limit = 24,
  }) {
    final qNorm = TextNormalizer.normalize(rawQuery);
    if (qNorm.isEmpty) return const [];

    final isPureAscii = RegExp(r'^[a-z0-9]+$').hasMatch(qNorm);
    final hasCjk = RegExp(r'[\u4E00-\u9FA5]').hasMatch(qNorm);
    final qPinyin = hasCjk ? computePinyinFields(qNorm).fullPinyin : qNorm;

    final hits = <LocalSearchMatch>[];

    for (final d in docs) {
      var matchScore = 0;
      var kind = 'fuzzy';

      // 1. 直接标题匹配
      if (d.normTitle == qNorm) {
        matchScore = 240;
        kind = 'exact';
      } else if (d.normTitle.startsWith(qNorm)) {
        matchScore = 180 - (d.normTitle.length - qNorm.length).clamp(0, 24);
        kind = 'prefix';
      } else {
        final pos = d.normTitle.indexOf(qNorm);
        if (pos >= 0) {
          matchScore = 135 - (pos * 3).clamp(0, 25);
          kind = 'contains';
        } else if (d.peopleText.contains(qNorm)) {
          matchScore = 95;
          kind = 'contains';
        }
      }

      // 2. 纯拼音 / 字母首字母缩写匹配（如 qyqx / liulangdiqiu / xskdjs）
      if (matchScore == 0 && isPureAscii && qNorm.length >= 2) {
        final mainPy = d.fullPinyin.split('|').first;
        final mainIni = d.initials.split('|').first;

        if (mainPy == qNorm) {
          matchScore = 185;
          kind = 'pinyin';
        } else if (mainIni == qNorm) {
          matchScore = 175;
          kind = 'initials';
        } else if (mainPy.startsWith(qNorm)) {
          matchScore = 140 - (mainPy.length - qNorm.length).clamp(0, 20);
          kind = 'pinyin';
        } else if (mainIni.startsWith(qNorm)) {
          matchScore = 132 - (mainIni.length - qNorm.length).clamp(0, 18);
          kind = 'initials';
        } else if (qNorm.length >= 3 && d.fullPinyin.contains(qNorm)) {
          matchScore = 96;
          kind = 'pinyin';
        } else if (qNorm.length >= 3 && d.initials.contains(qNorm)) {
          matchScore = 88;
          kind = 'initials';
        } else if (qNorm.length >= 3 && d.peoplePinyin.contains(qNorm)) {
          matchScore = 78;
          kind = 'pinyin';
        } else if (qNorm.length >= 2 && qNorm.length <= 10) {
          final subIni = _subsequenceScore(qNorm, mainIni);
          if (subIni > 0) {
            matchScore = subIni;
            kind = 'initials';
          }
        }

        // 拼音轻度拼错容错（如 liulangdiqi -> liulangdiqiu）
        if (matchScore == 0 &&
            qNorm.length >= 5 &&
            mainPy.length >= 4 &&
            mainPy[0] == qNorm[0]) {
          final maxDist = qNorm.length >= 8 ? 2 : 1;
          final dist = _boundedEditDistance(qNorm, mainPy, maxDist);
          if (dist <= maxDist) {
            matchScore = 82 - dist * 16;
            kind = 'fuzzy';
          }
        }
      }

      // 3. 中文 / 混合查询：同音错别字 + 跳字子序列 + 编辑距离容错
      if (matchScore == 0 && !isPureAscii) {
        if (hasCjk && qPinyin.length >= 4 && d.fullPinyin.isNotEmpty) {
          final mainPy = d.fullPinyin.split('|').first;
          if (mainPy == qPinyin) {
            matchScore = 152;
            kind = 'pinyin';
          } else if (mainPy.startsWith(qPinyin)) {
            matchScore = 112;
            kind = 'pinyin';
          } else if (qPinyin.length >= 6 && mainPy.contains(qPinyin)) {
            matchScore = 86;
            kind = 'pinyin';
          }
        }

        if (matchScore == 0 && qNorm.length >= 2) {
          final sub = _subsequenceScore(qNorm, d.normTitle);
          if (sub > 0) {
            matchScore = sub;
            kind = 'fuzzy';
          }
        }

        if (matchScore == 0 && qNorm.length >= 3 && d.normTitle.length >= 2) {
          final maxDist = qNorm.length >= 5 ? 2 : 1;
          if ((d.normTitle.length - qNorm.length).abs() <= maxDist) {
            final dist = _boundedEditDistance(qNorm, d.normTitle, maxDist);
            if (dist <= maxDist) {
              matchScore = 80 - dist * 18;
              kind = 'fuzzy';
            }
          }
        }
      }

      if (matchScore > 0) {
        final pop = popularityOverrides[d.normalizedKey] ?? d.popularity;
        final total = matchScore + (pop * 1.15).round();
        hits.add(
          LocalSearchMatch(
            doc: d,
            matchScore: matchScore,
            totalScore: total,
            matchKind: kind,
          ),
        );
      }
    }

    hits.sort((a, b) => b.totalScore.compareTo(a.totalScore));
    return hits.take(limit).toList();
  }

  static int _subsequenceScore(String needle, String haystack) {
    if (needle.isEmpty || haystack.isEmpty || needle.length > haystack.length) {
      return 0;
    }
    var ni = 0;
    var first = -1;
    var last = -1;
    for (var hi = 0; hi < haystack.length && ni < needle.length; hi++) {
      if (haystack[hi] == needle[ni]) {
        if (first == -1) first = hi;
        last = hi;
        ni++;
      }
    }
    if (ni != needle.length) return 0;
    final span = (last - first + 1).clamp(1, 999);
    final density = needle.length / span;
    return (54 + density * 28 - first.clamp(0, 12)).round();
  }

  static int _boundedEditDistance(String a, String b, int maxDist) {
    final m = a.length;
    final n = b.length;
    if ((m - n).abs() > maxDist) return maxDist + 1;
    if (m == 0) return n;
    if (n == 0) return m;

    var prev = List<int>.generate(n + 1, (j) => j);
    var curr = List<int>.filled(n + 1, 0);

    for (var i = 1; i <= m; i++) {
      curr[0] = i;
      var rowMin = curr[0];
      final ca = a.codeUnitAt(i - 1);
      for (var j = 1; j <= n; j++) {
        final cost = ca == b.codeUnitAt(j - 1) ? 0 : 1;
        var v = prev[j] + 1;
        final ins = curr[j - 1] + 1;
        final sub = prev[j - 1] + cost;
        if (ins < v) v = ins;
        if (sub < v) v = sub;
        curr[j] = v;
        if (v < rowMin) rowMin = v;
      }
      if (rowMin > maxDist) return maxDist + 1;
      final tmp = prev;
      prev = curr;
      curr = tmp;
    }
    return prev[n];
  }
}
