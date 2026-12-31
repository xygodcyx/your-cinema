import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';

import '../data/db/app_database.dart';
import '../data/models/chart_models.dart';
import '../data/models/source_models.dart';
import '../data/models/video_models.dart';
import 'hot_search_service.dart';
import 'local_search_index.dart';
import 'maccms_client.dart';
import 'stream_speed_tester.dart';

enum SourceQueryState { searching, done, error }

class SourceSearchStatus {
  const SourceSearchStatus({
    required this.sourceName,
    required this.state,
    this.hitCount = 0,
    this.latencyMs,
    this.error = '',
  });

  final String sourceName;
  final SourceQueryState state;
  final int hitCount;
  final int? latencyMs;
  final String error;
}

class SearchHit {
  const SearchHit({
    required this.video,
    required this.sourceNames,
    required this.sourceLatencies,
    required this.isInLibrary,
    required this.relevanceScore,
    this.popularityScore = 0,
  });

  final VideoItem video;
  final List<String> sourceNames;
  final Map<String, int> sourceLatencies;
  final bool isInLibrary;
  final int relevanceScore;
  final int popularityScore;

  /// 关键词相关度（主权重）+ 热度（次主权重）基础分
  int get combinedRankScore =>
      (relevanceScore * 1.2).round() + popularityScore;

  VideoSourceLine? get fastestLine =>
      video.sources.isNotEmpty ? video.sources.first : null;

  bool get hasSpeedTested => video.sources.any((s) => s.hasSpeedResult);

  int get bestSpeedSortScore =>
      fastestLine != null ? fastestLine!.speedSortScore : -999999;

  /// 测速次要加权分（有界 -35..+45）：
  /// 仅在测速后生效，采用饱和曲线微调相近候选顺序，避免快但不相关/冷门结果反超精准高热影片。
  int get speedWeightBonus {
    if (!hasSpeedTested) return 0;
    final best = fastestLine;
    if (best == null || best.isFailedSpeed) return -35;
    if (!best.hasSpeedResult) return 0;
    final kbps = (best.speedKbps ?? 0).clamp(0, 4096);
    final latMs = (best.speedLatencyMs ?? 4000).clamp(0, 4000);
    final bwBonus = (math.sqrt(kbps / 4096.0) * 30).round();
    final latBonus = ((1.0 - latMs / 4000.0) * 15).round();
    return bwBonus + latBonus;
  }

  /// 综合加权排序分：相关度（主） + 热度（次主） + 测速流畅度（次要）
  int get weightedRankScore => combinedRankScore + speedWeightBonus;

  static int compareWeighted(SearchHit a, SearchHit b) {
    final cmp = b.weightedRankScore.compareTo(a.weightedRankScore);
    if (cmp != 0) return cmp;
    final relCmp = b.relevanceScore.compareTo(a.relevanceScore);
    if (relCmp != 0) return relCmp;
    final popCmp = b.popularityScore.compareTo(a.popularityScore);
    if (popCmp != 0) return popCmp;
    final spdCmp = b.bestSpeedSortScore.compareTo(a.bestSpeedSortScore);
    if (spdCmp != 0) return spdCmp;
    return b.sourceNames.length.compareTo(a.sourceNames.length);
  }

  SearchHit copyWith({
    VideoItem? video,
    List<String>? sourceNames,
    Map<String, int>? sourceLatencies,
    bool? isInLibrary,
    int? relevanceScore,
    int? popularityScore,
  }) {
    return SearchHit(
      video: video ?? this.video,
      sourceNames: sourceNames ?? this.sourceNames,
      sourceLatencies: sourceLatencies ?? this.sourceLatencies,
      isInLibrary: isInLibrary ?? this.isInLibrary,
      relevanceScore: relevanceScore ?? this.relevanceScore,
      popularityScore: popularityScore ?? this.popularityScore,
    );
  }
}

class SearchProgressEvent {
  const SearchProgressEvent({
    required this.keyword,
    required this.hits,
    required this.sourceStatuses,
    required this.isSearching,
    this.resolvedQueries = const [],
  });

  final String keyword;
  final List<SearchHit> hits;
  final List<SourceSearchStatus> sourceStatuses;
  final bool isSearching;
  final List<String> resolvedQueries;
}

class MultiSourceSearchEngine {
  MultiSourceSearchEngine({
    AppDatabase? db,
    MacCmsClient? client,
    StreamSpeedTester? speedTester,
    LocalSearchIndex? localIndex,
    HotSearchService? hotSearchService,
  })  : _db = db ?? AppDatabase.instance,
        _client = client ?? MacCmsClient(),
        _speedTester = speedTester ?? StreamSpeedTester(),
        _localIndex = localIndex ?? LocalSearchIndex(db: db),
        _hotSearchService = hotSearchService ?? HotSearchService();

  final AppDatabase _db;
  final MacCmsClient _client;
  final StreamSpeedTester _speedTester;
  final LocalSearchIndex _localIndex;
  final HotSearchService _hotSearchService;

  StreamSpeedTester get speedTester => _speedTester;
  LocalSearchIndex get localIndex => _localIndex;
  HotSearchService get hotSearchService => _hotSearchService;

  /// 输入联想：结合本地 Isolate 拼音/模糊索引 + 远端实时联想（不卡顿）
  Future<List<String>> suggest(
    String rawQuery, {
    CancelToken? cancelToken,
  }) async {
    final q = rawQuery.trim();
    if (q.isEmpty) return const [];

    final localFuture = _localIndex.search(q, limit: 8);
    final remoteFuture = q.length >= 2
        ? _hotSearchService.resolveRemoteKeywords(q, cancelToken: cancelToken)
        : Future.value(const <String>[]);

    final results = await Future.wait([localFuture, remoteFuture]);
    final localMatches = results[0] as List<LocalSearchMatch>;
    final remoteMatches = results[1] as List<String>;

    final seen = <String>{};
    final out = <String>[];
    for (final m in localMatches) {
      if (seen.add(m.doc.title)) out.add(m.doc.title);
    }
    for (final r in remoteMatches) {
      if (seen.add(r)) out.add(r);
    }
    return out.take(10).toList();
  }

  /// 高级多源并发搜索：
  /// 1) 本地 Isolate 模糊/拼音索引毫秒级命中（含手动片库与后台预采缓存）；
  /// 2) 当输入为拼音/首字母/错字时，自动通过本地索引 + 外部联想展开为标准中文片名再请求远端源站，
  ///    彻底解决拼音搜不到远端资源的问题；
  /// 3) 默认按「热度优先 + 相关性」智能排序，热门大片优先靠前；
  /// 4) 不自动写入片库，由用户手动点击加入片库。
  Stream<SearchProgressEvent> search(
    String rawKeyword, {
    CancelToken? cancelToken,
    bool localOnly = false,
    bool recordHistory = true,
  }) {
    final controller = StreamController<SearchProgressEvent>();
    final keyword = rawKeyword.trim();

    () async {
      if (keyword.isEmpty) {
        controller.add(
          const SearchProgressEvent(
            keyword: '',
            hits: [],
            sourceStatuses: [],
            isSearching: false,
          ),
        );
        await controller.close();
        return;
      }

      if (recordHistory) {
        unawaited(_db.addSearchHistory(keyword));
      }

      final mergedByKey = <String, _MutableHit>{};
      final normQuery = TextNormalizer.normalize(keyword);
      final libraryKeys = await _db.getLibraryNormalizedKeys();
      final isAsciiQuery = RegExp(r'^[a-zA-Z0-9\s]+$').hasMatch(keyword);

      // 阶段 1：本地高性能拼音 / 模糊索引检索（Isolate 执行，不阻塞 UI）
      final indexMatches = await _localIndex.search(keyword, limit: 30);
      final localDirect = await _db.searchLocalVideos(keyword, limit: 30);

      for (final v in localDirect) {
        final key = v.normalizedKey.isNotEmpty
            ? v.normalizedKey
            : TextNormalizer.canonicalTitleKey(v.title);
        if (v.sources.isEmpty && !v.inLibrary) continue;
        final rel = computeRelevance(normQuery, v);
        mergedByKey[key] = _MutableHit(
          video: v,
          sourceNames: v.uniqueSourceNames.toSet(),
          sourceLatencies: {},
          isInLibrary: libraryKeys.contains(key),
          relevance: rel > 0 ? rel : 35,
          popularity: _localIndex.popularityFor(
            v.title,
            year: v.year,
            score: v.score,
          ),
        );
      }

      // 将本地模糊/拼音命中的已缓存片源也立即展示出来
      for (final m in indexMatches) {
        final vid = m.doc.videoId;
        if (vid == null || mergedByKey.containsKey(m.doc.normalizedKey)) {
          continue;
        }
        final stored = await _db.getVideoById(vid);
        if (stored == null || (stored.sources.isEmpty && !stored.inLibrary)) {
          continue;
        }
        mergedByKey[m.doc.normalizedKey] = _MutableHit(
          video: stored,
          sourceNames: stored.uniqueSourceNames.toSet(),
          sourceLatencies: {},
          isInLibrary: libraryKeys.contains(m.doc.normalizedKey),
          relevance: m.matchScore,
          popularity: m.doc.popularity,
        );
      }

      // 阶段 2：拼音 / 错字自动解析为标准中文片名，供远端资源站精准爬取
      final resolvedTerms = <String>[];
      final resolvedSeen = <String>{};
      void addResolved(String t) {
        final clean = t.trim();
        if (clean.isEmpty ||
            TextNormalizer.normalize(clean) == normQuery ||
            !resolvedSeen.add(clean)) {
          return;
        }
        resolvedTerms.add(clean);
      }

      // 优先取本地索引的高置信拼音/错字匹配（例如 qyqx -> 千与千寻、肖神克 -> 肖申克的救赎）
      for (final m in indexMatches.take(2)) {
        if (m.matchKind == 'pinyin' ||
            m.matchKind == 'initials' ||
            m.matchKind == 'fuzzy') {
          addResolved(m.doc.title);
        }
      }

      final token = cancelToken ?? CancelToken();

      // 若是拼音输入或本地无精确命中，并发向外部联想补齐标准中文片名
      if (!localOnly &&
          (isAsciiQuery ||
              indexMatches.isEmpty ||
              indexMatches.first.matchKind == 'fuzzy' ||
              indexMatches.first.matchKind == 'pinyin')) {
        final remoteResolved = await _hotSearchService.resolveRemoteKeywords(
          keyword,
          cancelToken: token,
        );
        for (final t in remoteResolved.take(2)) {
          addResolved(t);
        }
      }

      // 远端检索词列表：纯拼音优先用解析出的中文名，避免远端接口搜拼音返回空
      final remoteQueries = <String>{
        if (isAsciiQuery && resolvedTerms.isNotEmpty)
          ...resolvedTerms.take(2)
        else ...[
          keyword,
          if (resolvedTerms.isNotEmpty) resolvedTerms.first,
        ],
      }.toList();

      final sources = localOnly
          ? const <CollectSource>[]
          : await _db.getCollectSources(onlyEnabled: true);

      final statuses = <String, SourceSearchStatus>{
        if (mergedByKey.isNotEmpty)
          '本地': SourceSearchStatus(
            sourceName: '本地',
            state: SourceQueryState.done,
            hitCount: mergedByKey.length,
            latencyMs: 1,
          ),
        for (final s in sources)
          s.name: SourceSearchStatus(
            sourceName: s.name,
            state: SourceQueryState.searching,
          ),
      };

      void emit({required bool isSearching}) {
        if (controller.isClosed) return;
        final list = mergedByKey.values.map((m) => m.toImmutable()).toList()
          ..sort(SearchHit.compareWeighted);
        controller.add(
          SearchProgressEvent(
            keyword: keyword,
            hits: list,
            sourceStatuses: statuses.values.toList(),
            isSearching: isSearching,
            resolvedQueries: resolvedTerms.take(3).toList(),
          ),
        );
      }

      emit(isSearching: sources.isNotEmpty);

      if (sources.isEmpty) {
        await controller.close();
        return;
      }

      final matchNorms = {
        normQuery,
        ...remoteQueries.map(TextNormalizer.normalize).where((e) => e.isNotEmpty),
      };

      // 阶段 3：多源并发检索（使用展开后的标准中文关键词，仅内存合并，不自动入库）
      await Future.wait(
        sources.map((src) async {
          try {
            var totalHitsForSrc = 0;
            int? bestLatency;

            for (final rq in remoteQueries) {
              if (token.isCancelled) return;
              final pageRes = await _client.fetchPage(
                src,
                keyword: rq,
                page: 1,
                cancelToken: token,
              );
              bestLatency ??= pageRes.latencyMs;

              var hitThisQuery = 0;
              for (final rec in pageRes.records) {
                var bestRel = 0;
                for (final mn in matchNorms) {
                  final r = computeRelevance(mn, rec.video);
                  if (r > bestRel) bestRel = r;
                }
                // 过滤源站忽略搜索词时返回的无关默认列表
                if (bestRel <= 0) continue;
                totalHitsForSrc++;
                hitThisQuery++;

                final key = rec.video.normalizedKey;
                final pop = _localIndex.popularityFor(
                  rec.video.title,
                  year: rec.video.year,
                  score: rec.video.score,
                );

                final existing = mergedByKey[key];
                if (existing == null) {
                  mergedByKey[key] = _MutableHit(
                    video: rec.video.copyWith(sources: rec.lines),
                    sourceNames: {src.name},
                    sourceLatencies: {src.name: pageRes.latencyMs},
                    isInLibrary: libraryKeys.contains(key),
                    relevance: bestRel,
                    popularity: pop,
                  );
                } else {
                  existing.mergeRemote(
                    rec.video,
                    rec.lines,
                    src.name,
                    pageRes.latencyMs,
                    bestRel,
                    pop,
                  );
                }
              }
              if (hitThisQuery > 0 && remoteQueries.length > 1) {
                // 首词已有命中时立刻增量推送，不等该源第二词结束
                emit(isSearching: true);
              }
            }

            statuses[src.name] = SourceSearchStatus(
              sourceName: src.name,
              state: SourceQueryState.done,
              hitCount: totalHitsForSrc,
              latencyMs: bestLatency,
            );

            if (src.id != null && bestLatency != null) {
              unawaited(
                _db.updateCollectSourceStatus(
                  id: src.id!,
                  latencyMs: bestLatency,
                  lastStatus: '$bestLatency ms',
                ),
              );
            }

            emit(isSearching: true);
          } catch (_) {
            if (token.isCancelled) return;
            statuses[src.name] = SourceSearchStatus(
              sourceName: src.name,
              state: SourceQueryState.error,
              error: '不可用',
            );
            emit(isSearching: true);
          }
        }),
      );

      emit(isSearching: false);
      await controller.close();
    }();

    return controller.stream;
  }

  /// 手动将影片及其全部来源线路写入本地片库
  Future<VideoItem> saveVideoToLibrary(VideoItem video) async {
    final sortedLines = StreamSpeedTester.sortLinesBySpeed(video.sources);
    final saved = await _db.upsertVideoWithSources(
      video,
      sortedLines,
      inLibrary: true,
    );
    unawaited(_localIndex.ensureBuilt(force: true));
    return saved;
  }

  Future<List<SearchHit>> speedTestHits(
    List<SearchHit> hits, {
    int maxHitsToTest = 20,
    CancelToken? cancelToken,
    void Function(List<SearchHit> updated)? onProgress,
    void Function(int done, int total)? onStep,
  }) async {
    if (hits.isEmpty) return const [];
    final updated = List<SearchHit>.from(hits);
    final count = hits.length < maxHitsToTest ? hits.length : maxHitsToTest;
    var doneCount = 0;
    onStep?.call(0, count);

    List<SearchHit> sortedSnapshot() {
      final copy = List<SearchHit>.from(updated);
      // 每部影片内部线路已按实测速度从快到慢排列；
      // 搜索结果列表仍以「关键词相关度 + 热度」为主权重，速度作为次要加权微调。
      copy.sort(SearchHit.compareWeighted);
      return copy;
    }

    var nextIdx = 0;
    Future<void> worker() async {
      while (!(cancelToken?.isCancelled ?? false)) {
        final idx = nextIdx++;
        if (idx >= count) break;
        final hit = updated[idx];
        if (hit.video.sources.isEmpty) {
          doneCount++;
          onStep?.call(doneCount, count);
          continue;
        }
        final testedLines = await _speedTester.testAndSortLines(
          hit.video.sources,
          concurrency: 3,
          cancelToken: cancelToken,
        );
        if (cancelToken?.isCancelled ?? false) break;

        final nextVideo = hit.video.copyWith(sources: testedLines);
        if (hit.isInLibrary && nextVideo.id != null) {
          unawaited(_db.updateVideoSourcesSpeed(nextVideo.id!, testedLines));
        }
        updated[idx] = hit.copyWith(
          video: nextVideo,
          sourceNames: nextVideo.uniqueSourceNames,
        );
        doneCount++;
        onStep?.call(doneCount, count);
        onProgress?.call(sortedSnapshot());
      }
    }

    await Future.wait(List.generate(3, (_) => worker()));
    return sortedSnapshot();
  }

  static final RegExp _fourDigitYearRegex = RegExp(r'(19|20)\d{2}');
  static final RegExp _installmentNumRegex = RegExp(
    r'(?:第\s*([0-9一二三四五六七八九十]+)\s*[季部集]|([0-9]+)$|\s+(II|III|IV|V|VI)$)',
    caseSensitive: false,
  );

  static int? _extractYearInt(String primary, [String fallback = '']) {
    final m1 = _fourDigitYearRegex.firstMatch(primary);
    if (m1 != null) return int.tryParse(m1.group(0)!);
    if (fallback.isNotEmpty) {
      final m2 = _fourDigitYearRegex.firstMatch(fallback);
      if (m2 != null) return int.tryParse(m2.group(0)!);
    }
    return null;
  }

  static int? _extractInstallmentNumber(String rawTitle) {
    final cleaned = rawTitle
        .replaceAll(
          RegExp(
            r'[（(][^）)]*(国语|粤语|英语|中字|HD|BD|4K|1080P|修复|未删减|加长|蓝光|抢先|20\d{2}|19\d{2})[^）)]*[）)]',
            caseSensitive: false,
          ),
          '',
        )
        .replaceAll(RegExp(r'\b(19|20)\d{2}\b'), '')
        .trim();
    if (cleaned.isEmpty) return null;
    final m = _installmentNumRegex.firstMatch(cleaned);
    if (m == null) return null;
    final g1 = m.group(1);
    final g2 = m.group(2);
    final g3 = m.group(3)?.toUpperCase();
    if (g2 != null) {
      final v = int.tryParse(g2);
      if (v != null && v >= 1 && v <= 20) return v;
    }
    if (g1 != null) {
      final v = int.tryParse(g1);
      if (v != null && v >= 1 && v <= 20) return v;
      const cnMap = {
        '一': 1,
        '二': 2,
        '三': 3,
        '四': 4,
        '五': 5,
        '六': 6,
        '七': 7,
        '八': 8,
        '九': 9,
        '十': 10,
      };
      return cnMap[g1];
    }
    if (g3 != null) {
      const roman = {'II': 2, 'III': 3, 'IV': 4, 'V': 5, 'VI': 6};
      return roman[g3];
    }
    return null;
  }

  static Set<String> _splitPersonNames(String raw) {
    if (raw.trim().isEmpty) return const {};
    return raw
        .split(RegExp(r'[/,，、\s|]+'))
        .map((s) => TextNormalizer.normalize(s))
        .where((s) => s.length >= 2)
        .toSet();
  }

  static int _countOverlap(Set<String> a, Set<String> b) {
    if (a.isEmpty || b.isEmpty) return 0;
    var count = 0;
    for (final x in a) {
      if (b.contains(x)) count++;
    }
    return count;
  }

  /// 严格校验远端候选片源是否与目标榜单条目为同一作品：
  /// 返回 `-1` 表示不匹配（宁可提示「暂未找到可播片源」，也绝不张冠李戴成同名老片/其他续集）。
  static int scoreChartCandidateMatch(
    ChartEntry entry,
    VideoItem candidate, {
    List<String> extraAliases = const [],
  }) {
    final entryDouban = entry.doubanId.trim();
    final candDouban = candidate.doubanId.trim();

    // 1. 双方都有豆瓣 ID 时，直接作为权威同一性依据
    if (entryDouban.isNotEmpty && candDouban.isNotEmpty) {
      if (entryDouban != candDouban) return -1;
      return 320 + candidate.sources.length * 4;
    }

    // 2. 年份强校验（防止 2026 新片误配成 1958 老片或 2001 老版）
    final entryYear = _extractYearInt(entry.year, entry.releaseDate);
    final candYear = _extractYearInt(candidate.year, candidate.releaseDate);
    final entryDirs = _splitPersonNames(entry.director);
    final candDirs = _splitPersonNames(candidate.director);
    final entryActors = _splitPersonNames(entry.actors);
    final candActors = _splitPersonNames(candidate.actors);
    final dirOverlap = _countOverlap(entryDirs, candDirs);
    final actorOverlap = _countOverlap(entryActors, candActors);
    final hasCastMatch = dirOverlap > 0 || actorOverlap > 0;

    var yearBonus = 0;
    if (entryYear != null && candYear != null) {
      final diff = (entryYear - candYear).abs();
      if (diff == 0) {
        yearBonus = 40;
      } else if (diff == 1) {
        yearBonus = 15;
      } else if (diff == 2 && hasCastMatch) {
        yearBonus = -10;
      } else {
        // 超过 2 年且无同主创证据，必定不是同一部作品
        return -1;
      }
    }

    // 3. 续集/季数编号冲突拦截（如 疯狂动物城2 绝不误配 疯狂动物城）
    final entryInst = _extractInstallmentNumber(entry.title);
    final candInst = _extractInstallmentNumber(candidate.title);
    if (entryInst != candInst) {
      // 允许 "第1部/1" 与无编号等价，但不允许 2/3/4 与无编号或不同编号混配
      final oneVsNone = (entryInst == 1 && candInst == null) ||
          (entryInst == null && candInst == 1);
      if (!oneVsNone) return -1;
    }

    // 4. 片名与别名严格匹配
    final targetKeys = <String>{
      TextNormalizer.canonicalTitleKey(entry.title),
      ...extraAliases
          .map(TextNormalizer.canonicalTitleKey)
          .where((e) => e.isNotEmpty),
    }..removeWhere((e) => e.isEmpty);

    final candTitleKey = TextNormalizer.canonicalTitleKey(candidate.title);
    final candAliasKeys = <String>{
      if (candTitleKey.isNotEmpty) candTitleKey,
      ...candidate.subtitle
          .split(RegExp(r'[/,，|]+'))
          .map(TextNormalizer.canonicalTitleKey)
          .where((e) => e.isNotEmpty),
    };

    var titlePts = -1;
    for (final t in targetKeys) {
      if (candTitleKey == t) {
        titlePts = math.max(titlePts, 140);
        continue;
      }
      if (candAliasKeys.contains(t)) {
        titlePts = math.max(titlePts, 130);
        continue;
      }
      // 候选片名仅在目标完整片名后附加极短后缀（如年份/版别），且未改副标题
      if (candTitleKey.startsWith(t) &&
          candTitleKey.length <= t.length + 4 &&
          t.length >= 2) {
        titlePts = math.max(titlePts, 105);
        continue;
      }
      // 带冒号副标题的新片（如 林冲：风雪山神庙）绝不允许无主创+年份佐证地降级匹配成单前缀（如 林冲）
      final colonIdx = entry.title.indexOf(RegExp(r'[：:]'));
      if (colonIdx > 0) {
        final subPart =
            TextNormalizer.canonicalTitleKey(entry.title.substring(colonIdx + 1));
        if (subPart.length >= 3 &&
            (candTitleKey == subPart || candAliasKeys.contains(subPart))) {
          if (yearBonus > 0 || hasCastMatch) {
            titlePts = math.max(titlePts, 110);
          }
          continue;
        }
      }
      // 若候选名严格比目标名短（如 目标=林冲风雪山神庙，候选=林冲），仅当同年且主创吻合才允许
      if (t.startsWith(candTitleKey) && candTitleKey.length >= 2) {
        if (entryYear != null &&
            candYear != null &&
            (entryYear - candYear).abs() <= 1 &&
            hasCastMatch) {
          titlePts = math.max(titlePts, 95);
        }
        continue;
      }
    }

    if (titlePts < 0) return -1;

    // 5. 若年份缺失且并非完全同名，必须有主创佐证才放行
    if (candYear == null && entryYear != null && titlePts < 130 && !hasCastMatch) {
      return -1;
    }

    // 6. 同名翻拍/短名撞车保护：若双方都有导演和演员信息，但完全无交集且年份不匹配/缺失，拒绝误配
    if (entryDirs.isNotEmpty &&
        candDirs.isNotEmpty &&
        entryActors.isNotEmpty &&
        candActors.isNotEmpty &&
        !hasCastMatch &&
        yearBonus <= 0) {
      return -1;
    }

    final castBonus = dirOverlap * 50 + (actorOverlap * 30).clamp(0, 60);
    return titlePts + yearBonus + castBonus + candidate.sources.length * 4;
  }

  Future<VideoItem?> resolvePlayableForChartEntry(
    ChartEntry entry, {
    CancelToken? cancelToken,
    bool autoSave = false,
    bool autoSpeedTest = true,
    bool probeInlineForFastSource = true,
    bool stopOnExpectedSpeed = false,
    int expectedSpeedKbps = StreamProbeResult.expectedMinSpeedKbps,
    int expectedMaxTtfbMs = StreamProbeResult.expectedMaxTtfbMs,
    int minSourcesBeforeEarlyStop = 1,
    Duration earlyStopGrace = const Duration(milliseconds: 650),
    List<String> extraSearchTerms = const [],
    void Function(int doneSources, int totalSources)? onProgress,
    void Function(VideoItem partial)? onPartial,
  }) async {
    final existing = await _db.findVideoByTitleOrDouban(
      title: entry.title,
      doubanId: entry.doubanId,
    );
    if (existing != null &&
        existing.sources.isNotEmpty &&
        scoreChartCandidateMatch(
              entry,
              existing,
              extraAliases: extraSearchTerms,
            ) >
            0) {
      if (autoSpeedTest && !existing.sources.any((s) => s.hasSpeedResult)) {
        final tested = await _speedTester.testAndSortLines(
          existing.sources,
          cancelToken: cancelToken,
          stopOnExpectedSpeed: stopOnExpectedSpeed,
          expectedSpeedKbps: expectedSpeedKbps,
          expectedMaxTtfbMs: expectedMaxTtfbMs,
        );
        if (existing.id != null) {
          await _db.updateVideoSourcesSpeed(existing.id!, tested);
        }
        final res = _mergeChartIdentity(entry, existing, tested);
        onPartial?.call(res);
        return res;
      }
      final res = _mergeChartIdentity(entry, existing, existing.sources);
      onPartial?.call(res);
      return res;
    }

    final queryCandidates = <String>[entry.title, ...extraSearchTerms];
    // 带冒号副标题的作品，仅在完整标题搜不到时尝试用副标题（如 风雪山神庙）搜，
    // 不再用过泛的主前缀（如 林冲）以免拉出大量同名老片。
    final colonIdx = entry.title.indexOf(RegExp(r'[：:]'));
    if (colonIdx > 0) {
      final sub = entry.title.substring(colonIdx + 1).trim();
      if (sub.length >= 3) {
        queryCandidates.add(sub);
      }
    }

    final searchToken = CancelToken();
    final probeToken = CancelToken();
    cancelToken?.whenCancel.then((_) {
      if (!searchToken.isCancelled) searchToken.cancel('parent');
      if (!probeToken.isCancelled) probeToken.cancel('parent');
    });

    VideoItem? bestMatch;
    var bestScore = -1;
    // LinkedHashMap 保持先返回先展示顺序，实测达标快源自动排在最前
    final lineByKey = <String, VideoSourceLine>{};
    final probedKeys = <String>{};
    final activeProbes = <Future<void>>[];
    var expectedFastFound = false;
    var activeProbeCount = 0;
    const maxInlineProbes = 6;
    const maxConcurrentInlineProbes = 4;
    Timer? earlyStopTimer;

    void cancelSearchEarly() {
      earlyStopTimer?.cancel();
      earlyStopTimer = null;
      if (!searchToken.isCancelled) searchToken.cancel('expected_speed_met');
    }

    void maybeScheduleEarlyStop() {
      if (!stopOnExpectedSpeed || !expectedFastFound) return;
      if (lineByKey.length >= minSourcesBeforeEarlyStop) {
        cancelSearchEarly();
        return;
      }
      earlyStopTimer ??= Timer(earlyStopGrace, cancelSearchEarly);
    }

    List<VideoSourceLine> buildOrderedLines() =>
        StreamSpeedTester.sortLinesBySpeed(lineByKey.values.toList());

    void emitPartial() {
      final currentMatch = bestMatch;
      if (currentMatch == null ||
          lineByKey.isEmpty ||
          (cancelToken?.isCancelled ?? false)) {
        return;
      }
      onPartial?.call(
        _mergeChartIdentity(entry, currentMatch, buildOrderedLines()),
      );
    }

    void scheduleInlineProbe(String key, VideoSourceLine line) {
      if (!(probeInlineForFastSource || autoSpeedTest)) return;
      if (expectedFastFound || probeToken.isCancelled) return;
      if (!autoSpeedTest && probedKeys.length >= maxInlineProbes) return;
      if (activeProbeCount >= maxConcurrentInlineProbes) return;
      if (!probedKeys.add(key)) return;

      activeProbeCount++;
      final fut = () async {
        try {
          final tested = await _speedTester.probeLine(
            line,
            cancelToken: probeToken,
          );
          if (cancelToken?.isCancelled ?? false) return;
          if (!lineByKey.containsKey(key)) return;
          lineByKey[key] = tested;

          if (StreamSpeedTester.lineMeetsExpectedSpeed(
            tested,
            minSpeedKbps: expectedSpeedKbps,
            maxTtfbMs: expectedMaxTtfbMs,
          )) {
            expectedFastFound = true;
            if (!probeToken.isCancelled) {
              probeToken.cancel('expected_speed_met');
            }
            maybeScheduleEarlyStop();
          }
          emitPartial();
        } catch (_) {
        } finally {
          activeProbeCount--;
        }
      }();
      activeProbes.add(fut);
    }

    try {
      for (final q
          in queryCandidates.where((s) => s.trim().isNotEmpty).toSet()) {
        if ((cancelToken?.isCancelled ?? false) || searchToken.isCancelled) {
          break;
        }
        await for (final event in search(
          q,
          cancelToken: searchToken,
          recordHistory: false,
        )) {
          final remoteStatuses = event.sourceStatuses
              .where((s) => s.sourceName != '本地')
              .toList();
          if (remoteStatuses.isNotEmpty) {
            final done = remoteStatuses
                .where((s) => s.state != SourceQueryState.searching)
                .length;
            onProgress?.call(done, remoteStatuses.length);
          }

          var changed = false;
          for (final hit in event.hits) {
            final v = hit.video;
            if (v.sources.isEmpty) continue;
            final pts = scoreChartCandidateMatch(
              entry,
              v,
              extraAliases: extraSearchTerms,
            );
            if (pts < 0) continue;

            if (pts > bestScore || bestMatch == null) {
              bestScore = pts;
              bestMatch = v;
              changed = true;
            }
            for (final line in v.sources) {
              final key = '${line.sourceName}|${line.playFrom}';
              if (!lineByKey.containsKey(key)) {
                lineByKey[key] = line;
                changed = true;
                scheduleInlineProbe(key, line);
              }
            }
          }

          if (changed) {
            emitPartial();
            maybeScheduleEarlyStop();
          }
          if (searchToken.isCancelled) break;
        }
        if (bestMatch != null &&
            lineByKey.isNotEmpty &&
            (bestScore >= 160 || expectedFastFound)) {
          break;
        }
      }
    } finally {
      earlyStopTimer?.cancel();
    }

    if (cancelToken?.isCancelled ?? false) return null;
    if (bestMatch == null || lineByKey.isEmpty) return null;

    if (expectedFastFound) {
      if (!probeToken.isCancelled) probeToken.cancel('expected_speed_met');
    } else if (activeProbes.isNotEmpty) {
      // 等待进行中的并发测速尽快收敛（不额外阻塞太久）
      await Future.wait(activeProbes)
          .timeout(
            autoSpeedTest
                ? const Duration(seconds: 6)
                : const Duration(milliseconds: 1200),
            onTimeout: () {
              if (!probeToken.isCancelled) probeToken.cancel('timeout');
              return const [];
            },
          );
    }

    var finalLines = buildOrderedLines();
    if (autoSpeedTest && !expectedFastFound && finalLines.isNotEmpty) {
      final untested = finalLines.where((l) => !l.hasSpeedResult).toList();
      if (untested.isNotEmpty) {
        final testedRest = await _speedTester.testAndSortLines(
          untested,
          cancelToken: cancelToken,
          stopOnExpectedSpeed: stopOnExpectedSpeed,
          expectedSpeedKbps: expectedSpeedKbps,
          expectedMaxTtfbMs: expectedMaxTtfbMs,
        );
        for (final t in testedRest) {
          lineByKey['${t.sourceName}|${t.playFrom}'] = t;
        }
        finalLines = buildOrderedLines();
      }
    }

    final enriched = _mergeChartIdentity(entry, bestMatch, finalLines);
    onPartial?.call(enriched);

    if (autoSave) {
      return _db.upsertVideoWithSources(enriched, finalLines, inLibrary: true);
    }
    return enriched;
  }

  /// 合并榜单权威元数据与远端片源，严格保留原榜单片名与官方海报不被远端覆盖
  static VideoItem _mergeChartIdentity(
    ChartEntry entry,
    VideoItem matched,
    List<VideoSourceLine> finalLines,
  ) {
    final canonicalKey = TextNormalizer.canonicalTitleKey(entry.title);
    return matched.copyWith(
      normalizedKey:
          canonicalKey.isNotEmpty ? canonicalKey : matched.normalizedKey,
      title: entry.title.isNotEmpty ? entry.title : matched.title,
      doubanId:
          entry.doubanId.isNotEmpty ? entry.doubanId : matched.doubanId,
      score: entry.score.isNotEmpty ? entry.score : matched.score,
      year: entry.year.isNotEmpty ? entry.year : matched.year,
      releaseDate: entry.releaseDate.isNotEmpty
          ? entry.releaseDate
          : matched.releaseDate,
      director: entry.director.isNotEmpty ? entry.director : matched.director,
      actors: entry.actors.isNotEmpty ? entry.actors : matched.actors,
      area: entry.region.isNotEmpty ? entry.region : matched.area,
      typeName: entry.genres.isNotEmpty ? entry.genres : matched.typeName,
      coverUrl:
          entry.coverUrl.isNotEmpty ? entry.coverUrl : matched.coverUrl,
      primarySourceName: finalLines.isNotEmpty
          ? finalLines.first.sourceName
          : matched.primarySourceName,
      sources: finalLines,
    );
  }

  static int computeRelevance(String normQuery, VideoItem v) {
    if (normQuery.isEmpty) return 0;
    final normTitle = TextNormalizer.normalize(v.title);
    final normSub = TextNormalizer.normalize(v.subtitle);
    final normDirector = TextNormalizer.normalize(v.director);
    final normActors = TextNormalizer.normalize(v.actors);
    final normType = TextNormalizer.normalize(v.typeName);
    final normTags = TextNormalizer.normalize(v.tags);
    final normSummary = TextNormalizer.normalize(v.summary);

    if (normTitle == normQuery) return 240;
    if (normTitle.startsWith(normQuery)) {
      return 180 - (normTitle.length - normQuery.length).clamp(0, 24);
    }
    final titleIdx = normTitle.indexOf(normQuery);
    if (titleIdx >= 0) {
      return 135 - (titleIdx * 3).clamp(0, 20);
    }
    if (normTitle.length >= 2 && normQuery.contains(normTitle)) {
      return 105;
    }
    if (normSub.contains(normQuery)) return 95;
    if (normDirector.contains(normQuery) || normActors.contains(normQuery)) {
      return 85;
    }

    // 去掉末尾数字后的系列前缀匹配（如搜 "沙丘3" 匹配 "沙丘" / "沙丘2"）
    final baseQuery = normQuery.replaceFirst(RegExp(r'\d+$'), '');
    if (baseQuery.length >= 2 && baseQuery != normQuery) {
      if (normTitle == baseQuery) return 105;
      if (normTitle.startsWith(baseQuery)) return 95;
      if (normTitle.contains(baseQuery)) return 80;
    }

    // 拼音 / 首字母 / 同音词匹配
    final isPureAscii = RegExp(r'^[a-z0-9]+$').hasMatch(normQuery);
    final hasCjk = RegExp(r'[\u4E00-\u9FA5]').hasMatch(normQuery);
    if (normTitle.isNotEmpty && normQuery.length >= 2) {
      if (isPureAscii) {
        final py = LocalSearchIndex.computePinyinFields(
          v.title,
          subtitle: v.subtitle,
        );
        final mainPy = py.fullPinyin.split('|').first;
        final mainIni = py.initials.split('|').first;
        if (mainPy == normQuery) return 180;
        if (mainIni == normQuery) return 170;
        if (mainPy.startsWith(normQuery)) return 135;
        if (mainIni.startsWith(normQuery)) return 125;
        if (normQuery.length >= 3 &&
            (py.fullPinyin.contains(normQuery) ||
                py.initials.contains(normQuery))) {
          return 90;
        }
      } else if (hasCjk) {
        final qPy = LocalSearchIndex.computePinyinFields(normQuery).fullPinyin;
        final tPy = LocalSearchIndex.computePinyinFields(v.title)
            .fullPinyin
            .split('|')
            .first;
        if (qPy.length >= 4 && tPy.isNotEmpty) {
          if (tPy == qPy) return 150;
          if (tPy.startsWith(qPy)) return 110;
          if (qPy.length >= 6 && tPy.contains(qPy)) return 85;
        }
      }
    }

    // 跳字子序列匹配（如 "流浪球" -> "流浪地球2"）
    if (normQuery.length >= 2 && _isSubsequence(normQuery, normTitle)) {
      return 70;
    }

    // 双字词元重叠（如 "沙丘第三部" -> "沙丘2"）
    if (normQuery.length >= 3 && normTitle.length >= 2) {
      var matchedBigrams = 0;
      for (var i = 0; i < normQuery.length - 1; i++) {
        final bg = normQuery.substring(i, i + 2);
        if (normTitle.contains(bg)) matchedBigrams++;
      }
      if (matchedBigrams > 0) {
        return (45 + matchedBigrams * 8).clamp(45, 75);
      }
    }

    if (normType.contains(normQuery) || normTags.contains(normQuery)) {
      return 50;
    }
    if (normSummary.contains(normQuery)) {
      return 35;
    }

    return 0;
  }

  static bool _isSubsequence(String needle, String haystack) {
    if (needle.isEmpty || haystack.isEmpty || needle.length > haystack.length) {
      return false;
    }
    var ni = 0;
    for (var hi = 0; hi < haystack.length && ni < needle.length; hi++) {
      if (haystack[hi] == needle[ni]) ni++;
    }
    return ni == needle.length;
  }
}

class _MutableHit {
  _MutableHit({
    required this.video,
    required this.sourceNames,
    required this.sourceLatencies,
    required this.isInLibrary,
    required this.relevance,
    required this.popularity,
  });

  VideoItem video;
  final Set<String> sourceNames;
  final Map<String, int> sourceLatencies;
  bool isInLibrary;
  int relevance;
  int popularity;
  int _extraSourceBonus = 0;

  void mergeRemote(
    VideoItem incoming,
    List<VideoSourceLine> incomingLines,
    String sourceName,
    int latencyMs,
    int incomingRel,
    int incomingPop,
  ) {
    final isNewSource = sourceNames.add(sourceName);
    sourceLatencies[sourceName] = latencyMs;
    final existingKeys = video.sources
        .map((s) => '${s.sourceName}|${s.playFrom}')
        .toSet();
    final combinedLines = StreamSpeedTester.sortLinesBySpeed([
      ...video.sources,
      ...incomingLines.where(
        (l) => !existingKeys.contains('${l.sourceName}|${l.playFrom}'),
      ),
    ]);
    video = video.copyWith(
      coverUrl: video.coverUrl.isNotEmpty ? video.coverUrl : incoming.coverUrl,
      score: video.score.isNotEmpty ? video.score : incoming.score,
      year: video.year.isNotEmpty ? video.year : incoming.year,
      releaseDate: video.releaseDate.isNotEmpty
          ? video.releaseDate
          : incoming.releaseDate,
      director: video.director.isNotEmpty ? video.director : incoming.director,
      actors: video.actors.isNotEmpty ? video.actors : incoming.actors,
      area: video.area.isNotEmpty ? video.area : incoming.area,
      remarks: incoming.remarks.isNotEmpty ? incoming.remarks : video.remarks,
      summary: video.summary.length >= incoming.summary.length
          ? video.summary
          : incoming.summary,
      sources: combinedLines,
    );
    if (incomingRel > relevance) relevance = incomingRel;
    if (incomingPop > popularity) popularity = incomingPop;
    // 多源覆盖率有界加权（最多 +24）
    if (isNewSource && _extraSourceBonus < 24) {
      _extraSourceBonus += 4;
      popularity += 4;
    }
  }

  SearchHit toImmutable() => SearchHit(
        video: video,
        sourceNames: sourceNames.toList(),
        sourceLatencies: Map.unmodifiable(sourceLatencies),
        isInLibrary: isInLibrary,
        relevanceScore: relevance,
        popularityScore: popularity,
      );
}
