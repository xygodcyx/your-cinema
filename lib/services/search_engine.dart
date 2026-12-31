import 'dart:async';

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

  int get combinedRankScore => relevanceScore + popularityScore;

  VideoSourceLine? get fastestLine =>
      video.sources.isNotEmpty ? video.sources.first : null;

  bool get hasSpeedTested => video.sources.any((s) => s.hasSpeedResult);

  int get bestSpeedSortScore =>
      fastestLine != null ? fastestLine!.speedSortScore : -999999;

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

      unawaited(_db.addSearchHistory(keyword));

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
        mergedByKey[key] = _MutableHit(
          video: v,
          sourceNames: v.uniqueSourceNames.toSet(),
          sourceLatencies: {},
          isInLibrary: libraryKeys.contains(key),
          relevance: _computeRelevance(normQuery, v),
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
          ..sort((a, b) {
            final cmp = b.combinedRankScore.compareTo(a.combinedRankScore);
            if (cmp != 0) return cmp;
            return b.sourceNames.length.compareTo(a.sourceNames.length);
          });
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
              totalHitsForSrc += pageRes.records.length;

              for (final rec in pageRes.records) {
                final key = rec.video.normalizedKey;
                final pop = _localIndex.popularityFor(
                  rec.video.title,
                  year: rec.video.year,
                  score: rec.video.score,
                );
                var bestRel = 0;
                for (final mn in matchNorms) {
                  final r = _computeRelevance(mn, rec.video);
                  if (r > bestRel) bestRel = r;
                }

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
  }) async {
    if (hits.isEmpty) return const [];
    final updated = List<SearchHit>.from(hits);
    final count = hits.length < maxHitsToTest ? hits.length : maxHitsToTest;

    List<SearchHit> sortedSnapshot() {
      final copy = List<SearchHit>.from(updated);
      copy.sort((a, b) {
        final aTested = a.hasSpeedTested ? 1 : 0;
        final bTested = b.hasSpeedTested ? 1 : 0;
        if (aTested != bTested) return bTested.compareTo(aTested);
        final aValid = a.bestSpeedSortScore > -50000 ? 1 : 0;
        final bValid = b.bestSpeedSortScore > -50000 ? 1 : 0;
        if (aValid != bValid) return bValid.compareTo(aValid);
        final spd = b.bestSpeedSortScore.compareTo(a.bestSpeedSortScore);
        if (spd != 0) return spd;
        return b.combinedRankScore.compareTo(a.combinedRankScore);
      });
      return copy;
    }

    var nextIdx = 0;
    Future<void> worker() async {
      while (!(cancelToken?.isCancelled ?? false)) {
        final idx = nextIdx++;
        if (idx >= count) break;
        final hit = updated[idx];
        if (hit.video.sources.isEmpty) continue;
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
        onProgress?.call(sortedSnapshot());
      }
    }

    await Future.wait(List.generate(3, (_) => worker()));
    return sortedSnapshot();
  }

  Future<VideoItem?> resolvePlayableForChartEntry(
    ChartEntry entry, {
    CancelToken? cancelToken,
    bool autoSave = false,
    bool autoSpeedTest = true,
    List<String> extraSearchTerms = const [],
  }) async {
    final existing = await _db.findVideoByTitleOrDouban(
      title: entry.title,
      doubanId: entry.doubanId,
    );
    if (existing != null && existing.sources.isNotEmpty) {
      if (autoSpeedTest && !existing.sources.any((s) => s.hasSpeedResult)) {
        final tested = await _speedTester.testAndSortLines(
          existing.sources,
          cancelToken: cancelToken,
        );
        if (existing.id != null) {
          await _db.updateVideoSourcesSpeed(existing.id!, tested);
        }
        return existing.copyWith(sources: tested);
      }
      return existing;
    }

    final queryCandidates = <String>[entry.title, ...extraSearchTerms];
    if (entry.title.contains('：')) {
      queryCandidates.add(entry.title.split('：').first.trim());
    } else if (entry.title.contains(':')) {
      queryCandidates.add(entry.title.split(':').first.trim());
    }

    final targetNorms = {
      TextNormalizer.canonicalTitleKey(entry.title),
      ...extraSearchTerms
          .map(TextNormalizer.canonicalTitleKey)
          .where((e) => e.isNotEmpty),
    };

    VideoItem? bestMatch;
    var bestScore = -1;

    for (final q in queryCandidates.where((s) => s.trim().isNotEmpty).toSet()) {
      if (cancelToken?.isCancelled ?? false) break;
      await for (final event in search(q, cancelToken: cancelToken)) {
        if (!event.isSearching) {
          for (final hit in event.hits) {
            final v = hit.video;
            if (v.sources.isEmpty) continue;
            final candNorm = TextNormalizer.canonicalTitleKey(v.title);
            var pts = -1;
            for (final t in targetNorms) {
              if (candNorm == t) {
                pts = pts < 120 ? 120 : pts;
              } else if (candNorm.startsWith(t) || t.startsWith(candNorm)) {
                pts = pts < 75 ? 75 : pts;
              } else if (candNorm.contains(t)) {
                pts = pts < 45 ? 45 : pts;
              }
            }
            if (pts < 0) continue;
            if (entry.year.isNotEmpty && v.year == entry.year) pts += 30;
            pts += v.sources.length * 4;
            if (pts > bestScore) {
              bestScore = pts;
              bestMatch = v;
            }
          }
        }
      }
      if (bestMatch != null && bestScore >= 120) break;
    }

    if (bestMatch == null) return existing;

    var finalLines = bestMatch.sources;
    if (autoSpeedTest && finalLines.isNotEmpty) {
      finalLines = await _speedTester.testAndSortLines(
        finalLines,
        cancelToken: cancelToken,
      );
    }

    final enriched = bestMatch.copyWith(
      doubanId:
          entry.doubanId.isNotEmpty ? entry.doubanId : bestMatch.doubanId,
      score: entry.score.isNotEmpty ? entry.score : bestMatch.score,
      year: entry.year.isNotEmpty ? entry.year : bestMatch.year,
      releaseDate: entry.releaseDate.isNotEmpty
          ? entry.releaseDate
          : bestMatch.releaseDate,
      director: entry.director.isNotEmpty ? entry.director : bestMatch.director,
      actors: entry.actors.isNotEmpty ? entry.actors : bestMatch.actors,
      area: entry.region.isNotEmpty ? entry.region : bestMatch.area,
      coverUrl:
          bestMatch.coverUrl.isNotEmpty ? bestMatch.coverUrl : entry.coverUrl,
      primarySourceName: finalLines.isNotEmpty
          ? finalLines.first.sourceName
          : bestMatch.primarySourceName,
      sources: finalLines,
    );

    if (autoSave) {
      return _db.upsertVideoWithSources(enriched, finalLines, inLibrary: true);
    }
    return enriched;
  }

  static int _computeRelevance(String normQuery, VideoItem v) {
    final normTitle = TextNormalizer.normalize(v.title);
    final normSub = TextNormalizer.normalize(v.subtitle);
    final normDirector = TextNormalizer.normalize(v.director);
    final normActors = TextNormalizer.normalize(v.actors);

    if (normTitle == normQuery) return 220;
    if (normTitle.startsWith(normQuery)) {
      return 165 - (normTitle.length - normQuery.length).clamp(0, 24);
    }
    if (normTitle.contains(normQuery)) return 120;
    if (normSub.contains(normQuery)) return 95;
    if (normDirector.contains(normQuery) || normActors.contains(normQuery)) {
      return 80;
    }
    return 45;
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

  void mergeRemote(
    VideoItem incoming,
    List<VideoSourceLine> incomingLines,
    String sourceName,
    int latencyMs,
    int incomingRel,
    int incomingPop,
  ) {
    sourceNames.add(sourceName);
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
    // 多源覆盖率轻微加权，热门影片通常覆盖源更多
    popularity += 4;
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
