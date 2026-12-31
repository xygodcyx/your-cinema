import '../data/db/app_database.dart';
import '../data/models/chart_models.dart';
import '../data/models/video_models.dart';
import 'douban_chart_service.dart';
import 'local_search_index.dart';

class GuessRecommendation {
  const GuessRecommendation({
    required this.title,
    required this.score,
    required this.year,
    required this.genres,
    required this.coverUrl,
    required this.rankScore,
  });

  final String title;
  final String score;
  final String year;
  final String genres;
  final String coverUrl;
  final int rankScore;
}

/// 「猜你想看」本地推荐引擎：
/// - 根据最近搜索记录（以及观影历史/片库辅助）提取导演、主演、类型、地区与同榜关联；
/// - 从真实榜单与本地片库中计算相关性排序，支持按页刷新「换一批」，无虚构片名。
class GuessYouLikeService {
  GuessYouLikeService({
    AppDatabase? db,
    LocalSearchIndex? searchIndex,
    DoubanChartService? chartService,
  })  : _db = db ?? AppDatabase.instance,
        _chartService = chartService ?? DoubanChartService(),
        _searchIndex = searchIndex ??
            LocalSearchIndex(db: db, chartService: chartService);

  final AppDatabase _db;
  final DoubanChartService _chartService;
  final LocalSearchIndex _searchIndex;

  List<GuessRecommendation> _pool = const [];
  String _lastSeedSignature = '';
  int _pageIndex = 0;

  Future<List<GuessRecommendation>> getRecommendations({
    required List<String> recentSearches,
    bool nextBatch = false,
    int pageSize = 6,
  }) async {
    final sig = recentSearches.take(10).join('|');
    if (_pool.isEmpty || sig != _lastSeedSignature) {
      _lastSeedSignature = sig;
      _pageIndex = 0;
      _pool = await _buildPool(recentSearches);
    } else if (nextBatch && _pool.isNotEmpty) {
      final totalPages = (_pool.length / pageSize).ceil().clamp(1, 999);
      _pageIndex = (_pageIndex + 1) % totalPages;
    }

    if (_pool.isEmpty) return const [];
    final start = (_pageIndex * pageSize) % _pool.length;
    final out = <GuessRecommendation>[];
    for (var i = 0; i < pageSize && i < _pool.length; i++) {
      out.add(_pool[(start + i) % _pool.length]);
    }
    return out;
  }

  Future<List<GuessRecommendation>> _buildPool(
    List<String> recentSearches,
  ) async {
    final allCharts = await _chartService.loadAllStaticEntries();
    if (allCharts.isEmpty) return const [];

    final history = await _db.getWatchHistory(limit: 10);
    final seedTerms = <String>[
      ...recentSearches.take(10),
      ...history.take(5).map((h) => h.videoTitle),
    ];

    // 通过本地搜索引擎找到最近搜索对应的真实影片，构建偏好画像
    final matchedKeys = <String, int>{};
    for (var i = 0; i < seedTerms.length; i++) {
      final term = seedTerms[i].trim();
      if (term.isEmpty) continue;
      final weight = (12 - i).clamp(2, 12);
      final exactKey = TextNormalizer.canonicalTitleKey(term);
      if (exactKey.isNotEmpty) {
        matchedKeys[exactKey] = (matchedKeys[exactKey] ?? 0) + weight;
      }
      final hits = await _searchIndex.search(term, limit: 3);
      for (final h in hits) {
        matchedKeys[h.doc.normalizedKey] =
            (matchedKeys[h.doc.normalizedKey] ?? 0) + weight;
      }
    }

    return rankCandidates(
      allCharts: allCharts,
      seedKeywords: recentSearches,
      matchedKeyWeights: matchedKeys,
    );
  }

  /// 纯函数推荐打分（便于单元测试验证）
  static List<GuessRecommendation> rankCandidates({
    required List<ChartEntry> allCharts,
    required List<String> seedKeywords,
    required Map<String, int> matchedKeyWeights,
    int maxPool = 36,
  }) {
    final excludedKeys = seedKeywords
        .map(TextNormalizer.canonicalTitleKey)
        .where((e) => e.isNotEmpty)
        .toSet();

    // 聚合同影片在多个榜单的出现信息
    final chartKeysByItem = <String, Set<String>>{};
    final bestEntryByKey = <String, ChartEntry>{};

    for (final e in allCharts) {
      final k = TextNormalizer.canonicalTitleKey(e.title);
      if (k.isEmpty) continue;
      chartKeysByItem.putIfAbsent(k, () => <String>{}).add(e.chartKey);
      final prev = bestEntryByKey[k];
      if (prev == null ||
          (e.genres.length + e.director.length) >
              (prev.genres.length + prev.director.length)) {
        bestEntryByKey[k] = e;
      }
    }

    final preferredCharts = <String, int>{};
    final preferredGenres = <String, int>{};
    final preferredDirectors = <String, int>{};
    final preferredActors = <String, int>{};
    final preferredRegions = <String, int>{};
    final preferredMediaTypes = <String, int>{};

    for (final kv in matchedKeyWeights.entries) {
      final entry = bestEntryByKey[kv.key];
      if (entry == null) continue;
      final w = kv.value;

      for (final ck in chartKeysByItem[kv.key] ?? const <String>{}) {
        // 榜单同现权重：专属风格榜比泛榜单更具区分度
        final factor = ck == 'douban_top250' ? 1 : 2;
        preferredCharts[ck] = (preferredCharts[ck] ?? 0) + w * factor;
      }
      for (final g in _splitTokens(entry.genres)) {
        preferredGenres[g] = (preferredGenres[g] ?? 0) + w;
      }
      for (final d in _splitTokens(entry.director)) {
        preferredDirectors[d] = (preferredDirectors[d] ?? 0) + w;
      }
      for (final a in _splitTokens(entry.actors)) {
        preferredActors[a] = (preferredActors[a] ?? 0) + w;
      }
      for (final r in _splitTokens(entry.region)) {
        preferredRegions[r] = (preferredRegions[r] ?? 0) + w;
      }
      preferredMediaTypes[entry.mediaType] =
          (preferredMediaTypes[entry.mediaType] ?? 0) + w;
    }

    final hasProfile = preferredCharts.isNotEmpty || preferredGenres.isNotEmpty;
    final scored = <GuessRecommendation>[];

    for (final kv in bestEntryByKey.entries) {
      final k = kv.key;
      final e = kv.value;
      if (excludedKeys.contains(k)) continue;

      var pts = 0;
      if (hasProfile) {
        for (final ck in chartKeysByItem[k] ?? const <String>{}) {
          pts += (preferredCharts[ck] ?? 0) * 5;
        }
        for (final g in _splitTokens(e.genres)) {
          pts += (preferredGenres[g] ?? 0) * 4;
        }
        for (final d in _splitTokens(e.director)) {
          pts += (preferredDirectors[d] ?? 0) * 14;
        }
        for (final a in _splitTokens(e.actors)) {
          pts += (preferredActors[a] ?? 0) * 8;
        }
        for (final r in _splitTokens(e.region)) {
          pts += (preferredRegions[r] ?? 0) * 2;
        }
        pts += (preferredMediaTypes[e.mediaType] ?? 0) * 2;
      } else {
        // 无搜索历史时优先推荐豆瓣高分经典与口碑新作
        final charts = chartKeysByItem[k] ?? const <String>{};
        if (charts.contains('weekly_movie') || charts.contains('hot_movie')) {
          pts += 40;
        }
        if (charts.contains('douban_top250')) pts += 30;
      }

      final doubanScore = double.tryParse(e.score) ?? 0;
      pts += (doubanScore * 5).round();

      if (pts <= 0) continue;
      scored.add(
        GuessRecommendation(
          title: e.title,
          score: e.score,
          year: e.year,
          genres: e.genres,
          coverUrl: e.coverUrl,
          rankScore: pts,
        ),
      );
    }

    scored.sort((a, b) => b.rankScore.compareTo(a.rankScore));
    return scored.take(maxPool).toList();
  }

  static Iterable<String> _splitTokens(String raw) {
    if (raw.trim().isEmpty) return const [];
    return raw
        .split(RegExp(r'[\s/,，、]+'))
        .map((s) => s.trim())
        .where((s) => s.length >= 2);
  }
}
