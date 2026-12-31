import 'dart:async';

import 'package:dio/dio.dart';

import '../data/db/app_database.dart';
import '../data/models/chart_models.dart';
import '../data/models/source_models.dart';
import '../data/models/video_models.dart';
import 'maccms_client.dart';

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
    required this.fromLocalCache,
    required this.relevanceScore,
  });

  final VideoItem video;
  final List<String> sourceNames;
  final Map<String, int> sourceLatencies;
  final bool fromLocalCache;
  final int relevanceScore;
}

class SearchProgressEvent {
  const SearchProgressEvent({
    required this.keyword,
    required this.hits,
    required this.sourceStatuses,
    required this.isSearching,
    required this.savedCount,
  });

  final String keyword;
  final List<SearchHit> hits;
  final List<SourceSearchStatus> sourceStatuses;
  final bool isSearching;
  final int savedCount;
}

class MultiSourceSearchEngine {
  MultiSourceSearchEngine({
    AppDatabase? db,
    MacCmsClient? client,
  })  : _db = db ?? AppDatabase.instance,
        _client = client ?? MacCmsClient();

  final AppDatabase _db;
  final MacCmsClient _client;

  /// 多线程并发极速搜索 + 即搜即存：
  /// 1) 毫秒级返回本地 SQLite 命中；
  /// 2) 并发请求全部已启用自定义资源站，每返回一个源立即流式合并并推送 UI；
  /// 3) 每个结果附带来源站名与耗时，并异步落库至 SQLite（即搜即存）。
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
            savedCount: 0,
          ),
        );
        await controller.close();
        return;
      }

      unawaited(_db.addSearchHistory(keyword));

      final mergedByKey = <String, _MutableHit>{};
      final normQuery = TextNormalizer.normalize(keyword);
      var savedCount = 0;

      // 阶段 1：秒级本地数据库检索
      final localVideos = await _db.searchLocalVideos(keyword, limit: 60);
      for (final v in localVideos) {
        final key = v.normalizedKey.isNotEmpty
            ? v.normalizedKey
            : TextNormalizer.canonicalTitleKey(v.title);
        mergedByKey[key] = _MutableHit(
          video: v,
          sourceNames: v.uniqueSourceNames.toSet(),
          sourceLatencies: {},
          fromLocalCache: true,
          relevance: _computeRelevance(normQuery, v),
        );
      }

      final sources = localOnly
          ? const <CollectSource>[]
          : await _db.getCollectSources(onlyEnabled: true);

      final statuses = <String, SourceSearchStatus>{
        if (localVideos.isNotEmpty)
          '本地库': SourceSearchStatus(
            sourceName: '本地库',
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
            savedCount: savedCount,
          ),
        );
      }

      emit(isSearching: sources.isNotEmpty);

      if (sources.isEmpty) {
        await controller.close();
        return;
      }

      // 阶段 2：多线程（Isolate 解析 + 并发网络）全源同时搜索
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

            final toPersist = <(VideoItem, List<VideoSourceLine>)>[];
            for (final rec in pageRes.records) {
              toPersist.add((rec.video, rec.lines));
              final key = rec.video.normalizedKey;
              final existing = mergedByKey[key];
              if (existing == null) {
                mergedByKey[key] = _MutableHit(
                  video: rec.video.copyWith(sources: rec.lines),
                  sourceNames: {src.name},
                  sourceLatencies: {src.name: pageRes.latencyMs},
                  fromLocalCache: false,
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

            // 即搜即存：后台批量写入本地 SQLite，并更新源延迟
            if (toPersist.isNotEmpty) {
              await _db.upsertVideosBatch(toPersist);
              savedCount += toPersist.length;
              // 回填数据库 ID 以便点击直接命中本地详情
              for (final rec in pageRes.records) {
                final stored = await _db.findVideoByTitleOrDouban(
                  title: rec.video.title,
                  doubanId: rec.video.doubanId,
                );
                if (stored != null) {
                  final hit = mergedByKey[rec.video.normalizedKey];
                  if (hit != null) {
                    hit.video = stored;
                    hit.sourceNames.addAll(stored.uniqueSourceNames);
                  }
                }
              }
            }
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
          } catch (e) {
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

  /// 为榜单影片快速并发检索全源片源，自动入库并返回最匹配结果
  Future<VideoItem?> resolvePlayableForChartEntry(
    ChartEntry entry, {
    CancelToken? cancelToken,
  }) async {
    final existing = await _db.findVideoByTitleOrDouban(
      title: entry.title,
      doubanId: entry.doubanId,
    );
    if (existing != null && existing.sources.isNotEmpty) {
      return existing;
    }

    final queryCandidates = <String>[entry.title];
    if (entry.title.contains('：')) {
      queryCandidates.add(entry.title.split('：').first.trim());
    } else if (entry.title.contains(':')) {
      queryCandidates.add(entry.title.split(':').first.trim());
    }

    final targetNorm = TextNormalizer.canonicalTitleKey(entry.title);
    VideoItem? bestMatch;
    var bestScore = -1;

    for (final q in queryCandidates.toSet()) {
      await for (final event in search(q, cancelToken: cancelToken)) {
        if (!event.isSearching) {
          for (final hit in event.hits) {
            final v = hit.video;
            if (v.sources.isEmpty) continue;
            final candNorm = TextNormalizer.canonicalTitleKey(v.title);
            var pts = 0;
            if (candNorm == targetNorm) {
              pts += 120;
            } else if (candNorm.startsWith(targetNorm) ||
                targetNorm.startsWith(candNorm)) {
              pts += 75;
            } else if (candNorm.contains(targetNorm)) {
              pts += 45;
            } else {
              continue;
            }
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

    // 合并豆瓣权威元数据（封面、评分、导演、主演、上映日期、简介）入本地库
    if (bestMatch != null) {
      final enriched = bestMatch.copyWith(
        doubanId: entry.doubanId.isNotEmpty ? entry.doubanId : bestMatch.doubanId,
        score: entry.score.isNotEmpty ? entry.score : bestMatch.score,
        year: entry.year.isNotEmpty ? entry.year : bestMatch.year,
        releaseDate: entry.releaseDate.isNotEmpty
            ? entry.releaseDate
            : bestMatch.releaseDate,
        director: entry.director.isNotEmpty ? entry.director : bestMatch.director,
        actors: entry.actors.isNotEmpty ? entry.actors : bestMatch.actors,
        area: entry.region.isNotEmpty ? entry.region : bestMatch.area,
        coverUrl: bestMatch.coverUrl.isNotEmpty ? bestMatch.coverUrl : entry.coverUrl,
      );
      return _db.upsertVideoWithSources(enriched, bestMatch.sources);
    }

    return existing;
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
    } else if (normDirector.contains(normQuery) || normActors.contains(normQuery)) {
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
    required this.fromLocalCache,
    required this.relevance,
  });

  VideoItem video;
  final Set<String> sourceNames;
  final Map<String, int> sourceLatencies;
  bool fromLocalCache;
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
    final combinedLines = [
      ...video.sources,
      ...incomingLines.where(
        (l) => !existingKeys.contains('${l.sourceName}|${l.playFrom}'),
      ),
    ];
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
        fromLocalCache: fromLocalCache,
        relevanceScore: relevance,
      );
}
