import 'dart:async';

import 'package:dio/dio.dart';

import '../data/db/app_database.dart';
import '../data/models/chart_models.dart';
import '../data/models/source_models.dart';
import '../data/models/video_models.dart';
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
  });

  final VideoItem video;
  final List<String> sourceNames;
  final Map<String, int> sourceLatencies;
  final bool isInLibrary;
  final int relevanceScore;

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
  }) {
    return SearchHit(
      video: video ?? this.video,
      sourceNames: sourceNames ?? this.sourceNames,
      sourceLatencies: sourceLatencies ?? this.sourceLatencies,
      isInLibrary: isInLibrary ?? this.isInLibrary,
      relevanceScore: relevanceScore ?? this.relevanceScore,
    );
  }
}

class SearchProgressEvent {
  const SearchProgressEvent({
    required this.keyword,
    required this.hits,
    required this.sourceStatuses,
    required this.isSearching,
  });

  final String keyword;
  final List<SearchHit> hits;
  final List<SourceSearchStatus> sourceStatuses;
  final bool isSearching;
}

class MultiSourceSearchEngine {
  MultiSourceSearchEngine({
    AppDatabase? db,
    MacCmsClient? client,
    StreamSpeedTester? speedTester,
  })  : _db = db ?? AppDatabase.instance,
        _client = client ?? MacCmsClient(),
        _speedTester = speedTester ?? StreamSpeedTester();

  final AppDatabase _db;
  final MacCmsClient _client;
  final StreamSpeedTester _speedTester;

  StreamSpeedTester get speedTester => _speedTester;

  /// 多线程并发极速搜索（不再自动落库，由用户手动加入片库）：
  /// 1) 毫秒级匹配本地片库已有条目并标记 `isInLibrary = true`；
  /// 2) 并发请求全部已启用资源站，Isolate 解析并流式推送命中结果及来源耗时。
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

      // 阶段 1：本地片库检索
      final localVideos = await _db.searchLocalVideos(keyword, limit: 60);
      for (final v in localVideos) {
        final key = v.normalizedKey.isNotEmpty
            ? v.normalizedKey
            : TextNormalizer.canonicalTitleKey(v.title);
        mergedByKey[key] = _MutableHit(
          video: v,
          sourceNames: v.uniqueSourceNames.toSet(),
          sourceLatencies: {},
          isInLibrary: true,
          relevance: _computeRelevance(normQuery, v),
        );
      }

      final sources = localOnly
          ? const <CollectSource>[]
          : await _db.getCollectSources(onlyEnabled: true);

      final statuses = <String, SourceSearchStatus>{
        if (localVideos.isNotEmpty)
          '本地片库': SourceSearchStatus(
            sourceName: '本地片库',
            state: SourceQueryState.done,
            hitCount: localVideos.length,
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
            final rel = b.relevanceScore.compareTo(a.relevanceScore);
            if (rel != 0) return rel;
            return b.sourceNames.length.compareTo(a.sourceNames.length);
          });
        controller.add(
          SearchProgressEvent(
            keyword: keyword,
            hits: list,
            sourceStatuses: statuses.values.toList(),
            isSearching: isSearching,
          ),
        );
      }

      emit(isSearching: sources.isNotEmpty);

      if (sources.isEmpty) {
        await controller.close();
        return;
      }

      // 阶段 2：全源并发搜索（仅内存聚合，不自动入库）
      final token = cancelToken ?? CancelToken();
      await Future.wait(
        sources.map((src) async {
          try {
            final pageRes = await _client.fetchPage(
              src,
              keyword: keyword,
              page: 1,
              cancelToken: token,
            );
            if (token.isCancelled) return;

            for (final rec in pageRes.records) {
              final key = rec.video.normalizedKey;
              final existing = mergedByKey[key];
              if (existing == null) {
                mergedByKey[key] = _MutableHit(
                  video: rec.video.copyWith(sources: rec.lines),
                  sourceNames: {src.name},
                  sourceLatencies: {src.name: pageRes.latencyMs},
                  isInLibrary: libraryKeys.contains(key),
                  relevance: _computeRelevance(normQuery, rec.video),
                );
              } else {
                existing.mergeRemote(
                  rec.video,
                  rec.lines,
                  src.name,
                  pageRes.latencyMs,
                  normQuery,
                );
              }
            }

            statuses[src.name] = SourceSearchStatus(
              sourceName: src.name,
              state: SourceQueryState.done,
              hitCount: pageRes.records.length,
              latencyMs: pageRes.latencyMs,
            );

            if (src.id != null) {
              unawaited(
                _db.updateCollectSourceStatus(
                  id: src.id!,
                  latencyMs: pageRes.latencyMs,
                  lastStatus: '正常 · ${pageRes.latencyMs}ms',
                ),
              );
            }

            emit(isSearching: true);
          } catch (_) {
            if (token.isCancelled) return;
            statuses[src.name] = SourceSearchStatus(
              sourceName: src.name,
              state: SourceQueryState.error,
              error: '超时或不可用',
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

  /// 手动将影片及其全部来源线路写入本地 SQLite 片库
  Future<VideoItem> saveVideoToLibrary(VideoItem video) async {
    final sortedLines = StreamSpeedTester.sortLinesBySpeed(video.sources);
    return _db.upsertVideoWithSources(video, sortedLines, inLibrary: true);
  }

  /// 对搜索命中的多个结果并发测速：
  /// - 每个结果内部按最快、最不易卡顿的线路排最前；
  /// - 外部列表也将高速流畅、高相关度的结果排到前面。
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
        return b.relevanceScore.compareTo(a.relevanceScore);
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
          unawaited(
            _db.updateVideoSourcesSpeed(nextVideo.id!, testedLines),
          );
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

  /// 为榜单或平台「想看」条目并发匹配全部资源站片源；
  /// - `autoSpeedTest`: 自动对所有命中的线路进行真实流测速并按最快排序；
  /// - `autoSave`: 平台「想看」自动同步时为 true（自动入库），普通浏览时为 false（手动加入片库）。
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

    var score = 0;
    if (normTitle == normQuery) {
      score = 200;
    } else if (normTitle.startsWith(normQuery)) {
      score = 150 - (normTitle.length - normQuery.length).clamp(0, 20);
    } else if (normTitle.contains(normQuery)) {
      score = 110;
    } else if (normSub.contains(normQuery)) {
      score = 90;
    } else if (normDirector.contains(normQuery) ||
        normActors.contains(normQuery)) {
      score = 75;
    } else {
      score = 40;
    }

    final doubanScore = double.tryParse(v.score) ?? 0;
    score += doubanScore.round();
    return score;
  }
}

class _MutableHit {
  _MutableHit({
    required this.video,
    required this.sourceNames,
    required this.sourceLatencies,
    required this.isInLibrary,
    required this.relevance,
  });

  VideoItem video;
  final Set<String> sourceNames;
  final Map<String, int> sourceLatencies;
  bool isInLibrary;
  int relevance;

  void mergeRemote(
    VideoItem incoming,
    List<VideoSourceLine> incomingLines,
    String sourceName,
    int latencyMs,
    String normQuery,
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
    final newRel = MultiSourceSearchEngine._computeRelevance(normQuery, video);
    if (newRel > relevance) relevance = newRel;
  }

  SearchHit toImmutable() => SearchHit(
        video: video,
        sourceNames: sourceNames.toList(),
        sourceLatencies: Map.unmodifiable(sourceLatencies),
        isInLibrary: isInLibrary,
        relevanceScore: relevance,
      );
}
