import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:dio/dio.dart';
import 'package:xml/xml.dart';

import '../data/db/app_database.dart';
import '../data/models/community_models.dart';
import '../data/models/video_models.dart';
import 'danmaku_episode_matcher.dart';

class _CrossPlatformAlbum {
  const _CrossPlatformAlbum({
    required this.siteId,
    required this.albumTitle,
    required this.score,
    required this.isParentContainer,
    required this.episodes,
    this.albumId = '',
  });

  final String siteId; // iqiyi | qq | imgo
  final String albumTitle;
  final int score;
  final bool isParentContainer;
  final List<PlatformEpisode> episodes;
  final String albumId;
}

class _IqiyiCrossDiscovery {
  _CrossPlatformAlbum? iqiyi;
  _CrossPlatformAlbum? qq;
  _CrossPlatformAlbum? imgo;

  void consider(_CrossPlatformAlbum candidate) {
    switch (candidate.siteId) {
      case 'iqiyi':
        if (iqiyi == null || candidate.score > iqiyi!.score) {
          iqiyi = candidate;
        }
      case 'qq':
        if (qq == null || candidate.score > qq!.score) {
          qq = candidate;
        }
      case 'imgo':
        if (imgo == null || candidate.score > imgo!.score) {
          imgo = candidate;
        }
    }
  }
}

class _BiliSearchCandidate {
  const _BiliSearchCandidate({
    required this.seasonId,
    required this.title,
    required this.score,
    required this.isParentContainer,
  });

  final int seasonId;
  final String title;
  final int score;
  final bool isParentContainer;
}

class _PlatformFetchResult {
  const _PlatformFetchResult({
    required this.items,
    this.matched,
  });

  static const _PlatformFetchResult empty = _PlatformFetchResult(items: []);

  final List<DanmakuItem> items;
  final ResolvedEpisodeMatch? matched;
}

/// 全平台公开弹幕聚合引擎（B站 + 爱奇艺 + 腾讯视频 + 芒果TV）：
/// 1) 并发检索豆瓣（官方 vendor 起点 ID + 别名全局集数区间）、Bangumi（本地集数 <-> 全局累计集数与时长映射）、
///    爱奇艺跨站索引与 B站 PGC 检索，严格过滤动态漫/有声剧/解说/合集/异季衍生剧；
/// 2) 过滤各平台预告/花絮/彩蛋后，通过自适应集数匹配器综合篇章副标题、官方起点锚点、全局区间、
///    Bangumi 映射与视频时长自动对齐跨季/分系列剧集（如《凡人修仙传 慕兰之战 第30集》-> 第206话）；
/// 3) 并发拉取各平台全时段弹幕分片，在后台 Isolate 中清洗、跨平台去重、合并并按时间轴排序；
/// 4) 默认在线播放实时获取不落盘，仅离线下载视频按需保存与读取离线弹幕。
class DanmakuService {
  DanmakuService({AppDatabase? db, Dio? dio})
      : _db = db ?? AppDatabase.instance,
        _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 5),
                receiveTimeout: const Duration(seconds: 8),
                headers: const {
                  'User-Agent':
                      'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36',
                },
              ),
            );

  static const int _maxMergedCount = 24000;

  final AppDatabase _db;
  final Dio _dio;
  String? _biliCookie;

  static int resolveEpisodeNumber({
    required String episodeTitle,
    required int episodeIndex,
  }) {
    return DanmakuEpisodeMatcher.parseEpisodeTitle(
      episodeTitle,
      episodeIndex,
    ).episodeNumber;
  }

  static String buildCacheKey({
    required String title,
    required int episodeNumber,
  }) {
    final key = TextNormalizer.canonicalTitleKey(_cleanTitle(title));
    return '$key#ep$episodeNumber';
  }

  Future<DanmakuBundle> loadMergedDanmaku({
    required String title,
    int episodeIndex = 0,
    String episodeTitle = '',
    String doubanId = '',
    String year = '',
    String subtitle = '',
    String remarks = '',
    int? totalEpisodes,
    List<String> episodeTitles = const [],
    int? durationSeconds,
    int manualEpisodeOffset = 0,
    bool forceRefresh = false,
    bool useOfflineCache = false,
    bool saveForOffline = false,
    CancelToken? cancelToken,
  }) async {
    final cleanTitle = _cleanTitle(title);
    final videoKey = TextNormalizer.canonicalTitleKey(cleanTitle);
    final parsedTitle = DanmakuEpisodeMatcher.parseMediaTitle(cleanTitle);
    final parsedEp = DanmakuEpisodeMatcher.parseEpisodeTitle(
      episodeTitle,
      episodeIndex,
    );
    final epNum = parsedEp.episodeNumber;
    final cacheKey = '$videoKey#ep$epNum';
    final now = DateTime.now().millisecondsSinceEpoch;

    if (videoKey.isEmpty) {
      return DanmakuBundle(
        cacheKey: cacheKey,
        items: const [],
        sourceCounts: const {},
        updatedAt: now,
      );
    }

    // 1. 仅离线下载播放时按需读取本地离线弹幕；在线播放始终实时拉取
    DanmakuBundle? offlineBackup;
    if (useOfflineCache && manualEpisodeOffset == 0) {
      offlineBackup = await _db.getCachedDanmaku(cacheKey);
      if (!forceRefresh &&
          offlineBackup != null &&
          offlineBackup.items.isNotEmpty) {
        return offlineBackup;
      }
    }

    final sourceStats = SourceLineEpisodeStats.fromEpisodeTitles(
      episodeTitles: episodeTitles,
      currentIndex: episodeIndex,
      explicitTotalEpisodes: totalEpisodes,
    );
    final shouldQueryBangumi = (sourceStats.totalEpisodes ?? 2) > 1 ||
        parsedTitle.hasSeriesQualifier ||
        epNum > 1;

    // 2. 并发发现豆瓣锚点 / Bangumi 映射 / 爱奇艺跨站索引 / B站 PGC 候选（不可变结果，彻底杜绝竞态）
    final discoveryFutures = await Future.wait<dynamic>([
      _discoverDoubanAnchor(
        target: parsedTitle,
        cleanTitle: cleanTitle,
        doubanId: doubanId,
        targetYear: year,
        targetEpisodeCount: sourceStats.totalEpisodes,
        cancelToken: cancelToken,
      ),
      shouldQueryBangumi
          ? _discoverBangumiAnchor(
              target: parsedTitle,
              cleanTitle: cleanTitle,
              targetYear: year,
              targetEpisodeCount: sourceStats.totalEpisodes,
              localPos: sourceStats.localPosition1Based ?? epNum,
              cancelToken: cancelToken,
            )
          : Future<BangumiEpisodeAnchor?>.value(null),
      _discoverIqiyiCrossCandidates(
        target: parsedTitle,
        cleanTitle: cleanTitle,
        targetYear: year,
        targetEpisodeCount: sourceStats.totalEpisodes,
        cancelToken: cancelToken,
      ),
      _discoverBilibiliCandidate(
        target: parsedTitle,
        cleanTitle: cleanTitle,
        targetYear: year,
        targetEpisodeCount: sourceStats.totalEpisodes,
        cancelToken: cancelToken,
      ),
    ]);

    if (cancelToken?.isCancelled ?? false) {
      return offlineBackup ??
          DanmakuBundle(
            cacheKey: cacheKey,
            items: const [],
            sourceCounts: const {},
            updatedAt: now,
          );
    }

    final douban = discoveryFutures[0] as DoubanAnchorInfo?;
    final bangumi = discoveryFutures[1] as BangumiEpisodeAnchor?;
    final cross = discoveryFutures[2] as _IqiyiCrossDiscovery;
    final biliCand = discoveryFutures[3] as _BiliSearchCandidate?;

    final adaptiveCtx = AdaptiveEpisodeContext(
      userTitle: parsedTitle,
      userEpisode: parsedEp,
      sourceStats: sourceStats,
      year: year.isNotEmpty ? year : (douban?.year ?? ''),
      subtitle: subtitle,
      playingDurationSec:
          (durationSeconds != null && durationSeconds > 30) ? durationSeconds : null,
      manualEpisodeOffset: manualEpisodeOffset,
      douban: douban,
      bangumi: bangumi,
    );

    // 若目标为子篇章/年番且爱奇艺跨站未命中腾讯/爱奇艺（例如搜 `斗破苍穹 年番4` 未直接返回 `斗破苍穹年番`），
    // 在已有豆瓣区间或 Bangumi 全局映射时，补充用根剧名/年番名查找母合集容器。
    if (parsedTitle.isSubArcOrLaterSeason &&
        cross.qq == null &&
        cross.iqiyi == null &&
        (douban?.qqCid == null && douban?.iqiyiAid == null) &&
        ((douban?.rangeHints.isNotEmpty ?? false) || bangumi != null)) {
      final fallbackQueries = <String>[
        if (parsedTitle.isNianfan) '${parsedTitle.baseTitle}年番',
        parsedTitle.baseTitle,
      ];
      for (final fq in fallbackQueries) {
        if (fq == cleanTitle) continue;
        await _queryIqiyiCrossOnce(
          query: fq,
          target: parsedTitle,
          targetYear: adaptiveCtx.year,
          targetEpisodeCount: sourceStats.totalEpisodes,
          out: cross,
          cancelToken: cancelToken,
        );
        if (cross.qq != null || cross.iqiyi != null) break;
      }
    }

    if (cancelToken?.isCancelled ?? false) {
      return offlineBackup ??
          DanmakuBundle(
            cacheKey: cacheKey,
            items: const [],
            sourceCounts: const {},
            updatedAt: now,
          );
    }

    // 3. 并发自适应解析分集并拉取四大平台全量弹幕
    final targetDurationSec = (durationSeconds != null && durationSeconds > 60)
        ? durationSeconds
        : 7200; // 默认按 120 分钟覆盖电影/长剧全片

    final results = await Future.wait<_PlatformFetchResult>([
      _fetchBilibiliDanmaku(
        douban: douban,
        searchCand: biliCand,
        context: adaptiveCtx,
        cancelToken: cancelToken,
      ),
      _fetchIqiyiDanmaku(
        douban: douban,
        crossAlbum: cross.iqiyi,
        context: adaptiveCtx,
        durationSeconds: targetDurationSec,
        cancelToken: cancelToken,
      ),
      _fetchTencentDanmaku(
        douban: douban,
        crossAlbum: cross.qq,
        context: adaptiveCtx,
        cancelToken: cancelToken,
      ),
      _fetchMangoDanmaku(
        crossAlbum: cross.imgo,
        context: adaptiveCtx,
        durationSeconds: targetDurationSec,
        cancelToken: cancelToken,
      ),
    ]);

    if (cancelToken?.isCancelled ?? false) {
      return offlineBackup ??
          DanmakuBundle(
            cacheKey: cacheKey,
            items: const [],
            sourceCounts: const {},
            updatedAt: now,
          );
    }

    final batches = results.map((r) => r.items).toList(growable: false);

    // 选出贡献弹幕最多（且匹配分最高）的平台所对应的分集标签，用于播放器内透明展示
    ResolvedEpisodeMatch? primaryMatch;
    var bestMatchWeight = -1;
    for (final r in results) {
      if (r.items.isEmpty || r.matched == null) continue;
      final weight = r.matched!.score * 100 + r.items.length.clamp(0, 5000);
      if (weight > bestMatchWeight) {
        bestMatchWeight = weight;
        primaryMatch = r.matched;
      }
    }

    // 4. 在 Isolate 中合并、去重、按时间轴排序，避免阻塞主线程播放
    final merged = await Isolate.run(
      () => mergeAndDeduplicate(batches, maxCount: _maxMergedCount),
    );

    if (merged.items.isEmpty) {
      return offlineBackup ??
          DanmakuBundle(
            cacheKey: cacheKey,
            items: const [],
            sourceCounts: const {},
            updatedAt: now,
            matchedEpisodeLabel: primaryMatch?.episode.displayLabel ?? '',
            matchedEpisodeNumber: primaryMatch?.episode.epNumber,
          );
    }

    final bundle = DanmakuBundle(
      cacheKey: cacheKey,
      items: merged.items,
      sourceCounts: merged.sourceCounts,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
      matchedEpisodeLabel: primaryMatch?.episode.displayLabel ?? '',
      matchedEpisodeNumber: primaryMatch?.episode.epNumber,
    );

    // 5. 仅离线下载保存时写入本地 SQLite 离线弹幕备份
    if (saveForOffline && manualEpisodeOffset == 0) {
      await _db.saveCachedDanmaku(
        cacheKey: cacheKey,
        videoKey: videoKey,
        episodeIndex: epNum,
        bundle: bundle,
      );
    }
    return bundle;
  }

  // ==================== 阶段 A：多源元数据与锚点发现 ====================

  Future<DoubanAnchorInfo?> _discoverDoubanAnchor({
    required ParsedMediaTitle target,
    required String cleanTitle,
    required String doubanId,
    required String targetYear,
    required int? targetEpisodeCount,
    CancelToken? cancelToken,
  }) async {
    try {
      var sid = doubanId.trim();
      var mediaType = (targetEpisodeCount != null && targetEpisodeCount > 1)
          ? 'tv'
          : 'movie';
      var matchedViaSeasonAlias = false;

      if (sid.isEmpty) {
        final searchResp = await _dio.get<dynamic>(
          'https://m.douban.com/rexxar/api/v2/search/movie',
          queryParameters: {'q': cleanTitle, 'count': 6},
          cancelToken: cancelToken,
          options: Options(
            headers: const {'Referer': 'https://m.douban.com/search/'},
          ),
        );
        final items = _asMap(searchResp.data)['items'];
        if (items is List) {
          var bestScore = -10000;
          for (var rank = 0; rank < items.length; rank++) {
            final raw = items[rank];
            if (raw is! Map) continue;
            final tt = (raw['target_type'] ?? '').toString();
            if (tt != 'movie' && tt != 'tv') continue;
            final tMap = raw['target'];
            if (tMap is! Map) continue;
            final candId = (tMap['id'] ?? '').toString().trim();
            final candTitle = (tMap['title'] ?? '').toString().trim();
            final candYear = (tMap['year'] ?? '').toString().trim();
            if (candId.isEmpty || candTitle.isEmpty) continue;

            final match = DanmakuEpisodeMatcher.scoreCandidateTitle(
              target: target,
              candidateTitle: candTitle,
              candidateYear: candYear,
              targetYear: targetYear,
              allowDoubanSeasonAlias: true,
            );
            if (!match.accepted) continue;
            var score = match.score - rank * 15;
            if (targetEpisodeCount != null && targetEpisodeCount > 1) {
              if (tt == 'tv') score += 40;
              if (tt == 'movie') score -= 40;
            }
            if (score > bestScore) {
              bestScore = score;
              sid = candId;
              mediaType = tt;
              matchedViaSeasonAlias =
                  match.score < 850 && !match.isParentContainer;
            }
          }
        }
      }
      if (sid.isEmpty) return null;

      Map<String, dynamic> detail = const {};
      for (final typ in {mediaType, mediaType == 'movie' ? 'tv' : 'movie'}) {
        try {
          final resp = await _dio.get<dynamic>(
            'https://m.douban.com/rexxar/api/v2/$typ/$sid',
            cancelToken: cancelToken,
            options: Options(
              headers: {'Referer': 'https://m.douban.com/movie/subject/$sid/'},
            ),
          );
          final m = _asMap(resp.data);
          if (m['id'] != null || m['vendors'] is List) {
            detail = m;
            break;
          }
        } catch (_) {}
      }
      if (detail.isEmpty) return null;

      final detailTitle = (detail['title'] ?? '').toString().trim();
      final detailYear = (detail['year'] ?? '').toString().trim();
      final intro = (detail['intro'] ?? '').toString();
      final epCount = int.tryParse('${detail['episodes_count'] ?? ''}');
      final akas = <String>[];
      if (detail['aka'] is List) {
        for (final a in detail['aka'] as List) {
          final s = a.toString().trim();
          if (s.isNotEmpty) akas.add(s);
        }
      }

      // 若源站传入了错误的旧季 doubanId（如第 2 季附带了第 1 季 ID），回退按真实剧名重新检索豆瓣
      if (doubanId.trim().isNotEmpty && detailTitle.isNotEmpty) {
        final verify = DanmakuEpisodeMatcher.scoreCandidateTitle(
          target: target,
          candidateTitle: detailTitle,
          candidateAliases: akas,
          candidateYear: detailYear,
          targetYear: targetYear,
          allowDoubanSeasonAlias: true,
        );
        if (!verify.accepted ||
            (verify.isParentContainer && target.isSubArcOrLaterSeason)) {
          return await _discoverDoubanAnchor(
            target: target,
            cleanTitle: cleanTitle,
            doubanId: '',
            targetYear: targetYear,
            targetEpisodeCount: targetEpisodeCount,
            cancelToken: cancelToken,
          );
        }
      }

      // 若仅通过「年番/季号模糊别名」命中（如搜 `凡人修仙传 慕兰之战` -> `凡人修仙传 年番4`），
      // 检查简介/别名是否吻合篇章关键词或至少不含冲突篇章名
      if (matchedViaSeasonAlias && target.arcCore.isNotEmpty) {
        final detailParsed = DanmakuEpisodeMatcher.parseMediaTitle(detailTitle);
        if (detailParsed.arcCore.isNotEmpty &&
            detailParsed.arcCore != target.arcCore) {
          return null;
        }
        final combinedText =
            TextNormalizer.normalize('$detailTitle ${akas.join(' ')} $intro');
        final keyPrefix = target.arcCore.length >= 2
            ? target.arcCore.substring(0, 2)
            : target.arcCore;
        if (!combinedText.contains(keyPrefix) &&
            targetYear.isNotEmpty &&
            detailYear.isNotEmpty &&
            targetYear != detailYear) {
          return null;
        }
      }

      final rangeHints = DanmakuEpisodeMatcher.parseEpisodeRangeHints([
        ...akas,
        detailTitle,
      ]);

      int? biliSeasonId;
      int? biliStartEpId;
      String? iqiyiAid;
      String? iqiyiStartTvid;
      String? qqCid;
      String? qqStartVid;

      final vendors = detail['vendors'];
      if (vendors is List) {
        for (final v in vendors) {
          if (v is! Map) continue;
          final uri = (v['uri'] ?? '').toString();
          final url = (v['url'] ?? '').toString();
          final combined = '$uri $url';
          if (combined.trim().isEmpty) continue;

          final biliSeasonM =
              RegExp(r'bilibili://pgc/season/(\d+)').firstMatch(combined);
          if (biliSeasonM != null) {
            biliSeasonId ??= int.tryParse(biliSeasonM.group(1)!);
          }
          final biliEpM =
              RegExp(r'bangumi/play/ep(\d+)').firstMatch(combined);
          if (biliEpM != null) {
            biliStartEpId ??= int.tryParse(biliEpM.group(1)!);
          }

          if (uri.startsWith('iqiyi://') || combined.contains('iqiyi.com')) {
            final aidM = RegExp(r'[?&]aid=(\d+)').firstMatch(combined);
            final tvidM = RegExp(r'[?&]tvid=(\d+)').firstMatch(combined);
            if (aidM != null) iqiyiAid ??= aidM.group(1);
            if (tvidM != null) iqiyiStartTvid ??= tvidM.group(1);
          }

          if (uri.startsWith('txvideo://') || combined.contains('cid=')) {
            final cidM =
                RegExp(r'[?&]cid=([a-zA-Z0-9]{8,20})').firstMatch(combined);
            final vidM =
                RegExp(r'[?&]vid=([a-zA-Z0-9]{11})').firstMatch(combined);
            if (cidM != null && (uri.startsWith('txvideo://') || combined.contains('preload_play'))) {
              qqCid ??= cidM.group(1);
            }
            if (vidM != null && (uri.startsWith('txvideo://') || combined.contains('preload_play'))) {
              qqStartVid ??= vidM.group(1);
            }
          }
        }
      }

      return DoubanAnchorInfo(
        doubanId: sid,
        title: detailTitle,
        year: detailYear,
        episodesCount: (epCount != null && epCount > 0) ? epCount : null,
        akas: akas,
        rangeHints: rangeHints,
        biliSeasonId: biliSeasonId,
        biliStartEpId: biliStartEpId,
        iqiyiAid: iqiyiAid,
        iqiyiStartTvid: iqiyiStartTvid,
        qqCid: qqCid,
        qqStartVid: qqStartVid,
      );
    } catch (_) {
      return null;
    }
  }

  Future<BangumiEpisodeAnchor?> _discoverBangumiAnchor({
    required ParsedMediaTitle target,
    required String cleanTitle,
    required String targetYear,
    required int? targetEpisodeCount,
    required int localPos,
    CancelToken? cancelToken,
  }) async {
    try {
      final resp = await _dio.post<dynamic>(
        'https://api.bgm.tv/v0/search/subjects',
        queryParameters: const {'limit': 5},
        data: {
          'keyword': cleanTitle,
          'filter': const {
            'type': [2, 6], // 仅匹配动画(2)与三次元影视剧(6)，排除小说/漫画(1)
          },
        },
        cancelToken: cancelToken,
        options: Options(
          sendTimeout: const Duration(seconds: 4),
          receiveTimeout: const Duration(seconds: 5),
          headers: const {
            'User-Agent': 'xygodcyx/your-cinema (open-source)',
            'Content-Type': 'application/json',
          },
        ),
      );
      final data = _asMap(resp.data)['data'];
      if (data is! List || data.isEmpty) return null;

      int? bestSubjectId;
      String bestTitle = '';
      int? bestEps;
      List<String> bestAliases = const [];
      var bestScore = -10000;

      for (final raw in data) {
        if (raw is! Map) continue;
        final id = int.tryParse('${raw['id'] ?? ''}');
        if (id == null || id <= 0) continue;
        final nameCn = (raw['name_cn'] ?? '').toString().trim();
        final nameRaw = (raw['name'] ?? '').toString().trim();
        final candTitle = nameCn.isNotEmpty ? nameCn : nameRaw;
        if (candTitle.isEmpty) continue;
        final dateStr = (raw['date'] ?? '').toString();
        final epsVal = int.tryParse('${raw['eps'] ?? raw['total_episodes'] ?? ''}');

        final aliases = <String>[];
        if (nameRaw.isNotEmpty && nameRaw != candTitle) aliases.add(nameRaw);
        final infobox = raw['infobox'];
        if (infobox is List) {
          for (final entry in infobox) {
            if (entry is! Map) continue;
            if ((entry['key'] ?? '').toString() != '别名') continue;
            final val = entry['value'];
            if (val is String && val.trim().isNotEmpty) {
              aliases.add(val.trim());
            } else if (val is List) {
              for (final item in val) {
                if (item is Map && item['v'] != null) {
                  final v = item['v'].toString().trim();
                  if (v.isNotEmpty) aliases.add(v);
                }
              }
            }
          }
        }

        final match = DanmakuEpisodeMatcher.scoreCandidateTitle(
          target: target,
          candidateTitle: candTitle,
          candidateAliases: aliases,
          candidateYear: dateStr,
          targetYear: targetYear,
          candidateEpisodeCount: epsVal,
          targetEpisodeCount: targetEpisodeCount,
        );
        // 仅接受高置信精确/别名命中，避免把 Bangumi 母合集或短序章当成本季映射
        if (!match.accepted || match.isParentContainer || match.score < 700) {
          continue;
        }
        var score = match.score;
        if (epsVal != null &&
            epsVal > 0 &&
            targetEpisodeCount != null &&
            targetEpisodeCount > 10 &&
            epsVal <= 6) {
          // 惩罚 4 集短序章（如 `星海飞驰篇 序章`）当源站实际是 48/52 集正篇时
          score -= 150;
        }
        if (score > bestScore) {
          bestScore = score;
          bestSubjectId = id;
          bestTitle = candTitle;
          bestEps = (epsVal != null && epsVal > 0) ? epsVal : null;
          bestAliases = aliases;
        }
      }

      if (bestSubjectId == null) return null;

      final offset = localPos > 100 ? ((localPos - 1) ~/ 100) * 100 : 0;
      final epResp = await _dio.get<dynamic>(
        'https://api.bgm.tv/v0/episodes',
        queryParameters: {
          'subject_id': bestSubjectId,
          'type': 0,
          'limit': 100,
          'offset': offset,
        },
        cancelToken: cancelToken,
        options: Options(
          receiveTimeout: const Duration(seconds: 5),
          headers: const {'User-Agent': 'xygodcyx/your-cinema (open-source)'},
        ),
      );
      final epList = _asMap(epResp.data)['data'];
      if (epList is! List || epList.isEmpty) return null;

      final epToSort = <int, int>{};
      final sortToEp = <int, int>{};
      final epToName = <int, String>{};
      final epToDuration = <int, int>{};
      int? firstSort;

      for (final raw in epList) {
        if (raw is! Map) continue;
        final ep = num.tryParse('${raw['ep'] ?? 0}')?.round() ?? 0;
        final sort = num.tryParse('${raw['sort'] ?? 0}')?.round() ?? 0;
        if (ep <= 0 || sort <= 0) continue;
        epToSort[ep] = sort;
        sortToEp[sort] = ep;
        if (ep == 1) firstSort = sort;
        final name = (raw['name_cn'] ?? '').toString().trim().isNotEmpty
            ? raw['name_cn'].toString().trim()
            : (raw['name'] ?? '').toString().trim();
        if (name.isNotEmpty) epToName[ep] = name;
        final durSec = _parseDurationString((raw['duration'] ?? '').toString());
        if (durSec != null && durSec > 30) epToDuration[ep] = durSec;
      }

      if (epToSort.isEmpty) return null;
      return BangumiEpisodeAnchor(
        subjectId: bestSubjectId,
        subjectTitle: bestTitle,
        totalEpisodes: bestEps ?? epToSort.length,
        firstSort: firstSort,
        epToSort: epToSort,
        sortToEp: sortToEp,
        epToName: epToName,
        epToDurationSec: epToDuration,
        aliases: bestAliases,
      );
    } catch (_) {
      return null;
    }
  }

  Future<_IqiyiCrossDiscovery> _discoverIqiyiCrossCandidates({
    required ParsedMediaTitle target,
    required String cleanTitle,
    required String targetYear,
    required int? targetEpisodeCount,
    CancelToken? cancelToken,
  }) async {
    final discovery = _IqiyiCrossDiscovery();
    await _queryIqiyiCrossOnce(
      query: cleanTitle,
      target: target,
      targetYear: targetYear,
      targetEpisodeCount: targetEpisodeCount,
      out: discovery,
      cancelToken: cancelToken,
    );
    return discovery;
  }

  Future<void> _queryIqiyiCrossOnce({
    required String query,
    required ParsedMediaTitle target,
    required String targetYear,
    required int? targetEpisodeCount,
    required _IqiyiCrossDiscovery out,
    CancelToken? cancelToken,
  }) async {
    try {
      final resp = await _dio.get<dynamic>(
        'https://mesh.if.iqiyi.com/portal/lw/search/homePageV3',
        queryParameters: {'key': query, 'pageNum': 1, 'pageSize': 6},
        cancelToken: cancelToken,
      );
      final templates = _asMap(_asMap(resp.data)['data'])['templates'];
      if (templates is! List) return;

      for (final raw in templates) {
        if (raw is! Map) continue;
        final ai = raw['albumInfo'];
        if (ai is! Map) continue;
        final aTitle = HtmlCleaner.strip((ai['title'] ?? '').toString());
        if (aTitle.isEmpty) continue;

        final siteId = (ai['siteId'] ?? '').toString().toLowerCase();
        if (siteId != 'iqiyi' && siteId != 'qq' && siteId != 'imgo') continue;

        final videos = ai['videos'];
        if (videos is! List || videos.isEmpty) continue;

        final yearObj = ai['year'];
        final candYear = yearObj is Map
            ? (yearObj['value'] ?? '').toString()
            : (yearObj ?? '').toString();

        final parsedEps = _parseIqiyiCrossVideos(siteId, videos);
        if (parsedEps.isEmpty) continue;

        final match = DanmakuEpisodeMatcher.scoreCandidateTitle(
          target: target,
          candidateTitle: aTitle,
          candidateYear: candYear,
          targetYear: targetYear,
          candidateEpisodeCount: parsedEps.length,
          targetEpisodeCount: targetEpisodeCount,
        );
        if (!match.accepted) continue;

        var albumId = '${ai['qipuId'] ?? ''}'.trim();
        if (siteId == 'qq' && parsedEps.isNotEmpty) {
          // 从腾讯链接提取专辑 cid，以便必要时拉取全量分集
          for (final v in videos) {
            if (v is! Map) continue;
            final rawUrl = Uri.decodeFull((v['pageUrl'] ?? '').toString());
            final cm = RegExp(r'v\.qq\.com/x/cover/([a-zA-Z0-9]+)/').firstMatch(rawUrl);
            if (cm != null) {
              albumId = cm.group(1)!;
              break;
            }
          }
        }

        out.consider(
          _CrossPlatformAlbum(
            siteId: siteId,
            albumTitle: aTitle,
            score: match.score,
            isParentContainer: match.isParentContainer,
            episodes: parsedEps,
            albumId: albumId,
          ),
        );
      }
    } catch (_) {}
  }

  static List<PlatformEpisode> _parseIqiyiCrossVideos(
    String siteId,
    List<dynamic> videos,
  ) {
    final out = <PlatformEpisode>[];
    for (final v in videos) {
      if (v is! Map) continue;
      final numRaw = (v['number'] ?? v['order'] ?? '').toString().trim();
      final vTitle = HtmlCleaner.strip((v['title'] ?? '').toString());
      final vSub = HtmlCleaner.strip((v['subTitle'] ?? v['shortTitle'] ?? '').toString());

      // 过滤爱奇艺跨站列表中的专访/花絮/预告/彩蛋
      final isExtra = DanmakuEpisodeMatcher.isExtraEpisode(
        title: '$numRaw $vTitle',
        longTitle: vSub,
      );
      if (isExtra) continue;

      String? epId;
      if (siteId == 'iqiyi') {
        final qid = '${v['qipuId'] ?? ''}'.trim();
        if (qid.length >= 6 && qid != '0') epId = qid;
      } else if (siteId == 'qq') {
        final rawUrl = Uri.decodeFull((v['pageUrl'] ?? '').toString());
        final m = RegExp(r'v\.qq\.com/x/cover/[a-zA-Z0-9]+/([a-zA-Z0-9]{11})\.html')
            .firstMatch(rawUrl);
        if (m != null) epId = m.group(1);
      } else if (siteId == 'imgo') {
        final rawUrl = Uri.decodeFull((v['pageUrl'] ?? '').toString());
        final m = RegExp(r'mgtv\.com/b/(\d+)/(\d+)\.html').firstMatch(rawUrl);
        if (m != null) epId = '${m.group(1)!}:${m.group(2)!}';
      }
      if (epId == null || epId.isEmpty) continue;

      int? epNumber = int.tryParse(numRaw);
      if (epNumber == null && vTitle.isNotEmpty) {
        final p = DanmakuEpisodeMatcher.parseEpisodeTitle(vTitle, out.length);
        if (p.hasExplicitNumber && !p.isSpecial) epNumber = p.episodeNumber;
      }

      out.add(
        PlatformEpisode(
          id: epId,
          anchorId: epId,
          index: out.length,
          epNumber: epNumber,
          title: vTitle,
          longTitle: vSub,
        ),
      );
    }
    return out;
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

  Future<_BiliSearchCandidate?> _discoverBilibiliCandidate({
    required ParsedMediaTitle target,
    required String cleanTitle,
    required String targetYear,
    required int? targetEpisodeCount,
    CancelToken? cancelToken,
  }) async {
    try {
      final cookie = await _ensureBiliCookie(cancelToken);
      _BiliSearchCandidate? best;

      Future<void> searchKeyword(String keyword) async {
        for (final stype in const ['media_bangumi', 'media_ft']) {
          final resp = await _dio.get<dynamic>(
            'https://api.bilibili.com/x/web-interface/search/type',
            queryParameters: {'search_type': stype, 'keyword': keyword},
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
          for (final raw in list.take(6)) {
            if (raw is! Map) continue;
            final candTitle = HtmlCleaner.strip((raw['title'] ?? '').toString());
            final sid = int.tryParse('${raw['season_id'] ?? ''}');
            if (candTitle.isEmpty || sid == null || sid <= 0) continue;

            final epSize = int.tryParse('${raw['ep_size'] ?? ''}');
            final pubSec = int.tryParse('${raw['pubtime'] ?? ''}');
            final candYear = (pubSec != null && pubSec > 0)
                ? DateTime.fromMillisecondsSinceEpoch(pubSec * 1000)
                    .year
                    .toString()
                : '';

            final match = DanmakuEpisodeMatcher.scoreCandidateTitle(
              target: target,
              candidateTitle: candTitle,
              candidateYear: candYear,
              targetYear: targetYear,
              candidateEpisodeCount: epSize,
              targetEpisodeCount: targetEpisodeCount,
            );
            if (!match.accepted) continue;
            if (best == null || match.score > best!.score) {
              best = _BiliSearchCandidate(
                seasonId: sid,
                title: candTitle,
                score: match.score,
                isParentContainer: match.isParentContainer,
              );
            }
          }
        }
      }

      await searchKeyword(cleanTitle);
      // 若子篇章/分季名在 B站搜不到独立条目，回退用根剧名检索连续母合集
      if (best == null &&
          target.isSubArcOrLaterSeason &&
          target.baseTitle.isNotEmpty &&
          target.baseTitle != cleanTitle) {
        await searchKeyword(target.baseTitle);
      }
      return best;
    } catch (_) {
      return null;
    }
  }

  // ==================== 阶段 B：四大平台精确选集与弹幕拉取 ====================

  Future<_PlatformFetchResult> _fetchBilibiliDanmaku({
    required DoubanAnchorInfo? douban,
    required _BiliSearchCandidate? searchCand,
    required AdaptiveEpisodeContext context,
    CancelToken? cancelToken,
  }) async {
    int? seasonId;
    int? startEpId = douban?.biliStartEpId;
    var isParentContainer = false;

    // 优先级：精确非母合集检索结果与豆瓣官方直链结合（豆瓣直链带精准 startEpId 时始终优先）
    if (douban?.biliSeasonId != null) {
      seasonId = douban!.biliSeasonId;
      isParentContainer =
          (searchCand?.seasonId == seasonId && searchCand!.isParentContainer) ||
              (startEpId != null && context.userTitle.hasSeriesQualifier);
    } else if (searchCand != null) {
      seasonId = searchCand.seasonId;
      isParentContainer = searchCand.isParentContainer;
    }

    if (seasonId == null && startEpId == null) {
      return _PlatformFetchResult.empty;
    }

    try {
      final cookie = await _ensureBiliCookie(cancelToken);
      Map<String, dynamic> seasonResult = await _fetchBiliSeasonDetail(
        seasonId: seasonId,
        epId: seasonId == null ? startEpId : null,
        cookie: cookie,
        cancelToken: cancelToken,
      );
      if (seasonResult.isEmpty) return _PlatformFetchResult.empty;

      // 多季番剧跳转（如 B站 `鬼灭之刃` 将各篇章拆成多个 sibling seasons）
      if (startEpId == null && context.userTitle.hasSeriesQualifier) {
        final jumpedId = _findBetterBiliSiblingSeason(
          seasonResult: seasonResult,
          target: context.userTitle,
          currentSeasonId: seasonId,
        );
        if (jumpedId != null && jumpedId != seasonId) {
          final jumped = await _fetchBiliSeasonDetail(
            seasonId: jumpedId,
            cookie: cookie,
            cancelToken: cancelToken,
          );
          if (jumped.isNotEmpty) {
            seasonResult = jumped;
            isParentContainer = false;
          }
        }
      }

      final albumTitle = (seasonResult['title'] ??
              seasonResult['season_title'] ??
              searchCand?.title ??
              '')
          .toString()
          .trim();
      final rawEps = seasonResult['episodes'];
      if (rawEps is! List || rawEps.isEmpty) return _PlatformFetchResult.empty;

      final realEps = parseBilibiliEpisodes(rawEps);
      if (realEps.isEmpty) return _PlatformFetchResult.empty;

      // 检查专辑本身与目标标题的关系（例如豆瓣直链 `season/28747` 标题是 `凡人修仙传`）
      final albumMatch = DanmakuEpisodeMatcher.scoreCandidateTitle(
        target: context.userTitle,
        candidateTitle: albumTitle,
      );
      final effectiveParent = isParentContainer || albumMatch.isParentContainer;

      final resolved = DanmakuEpisodeMatcher.resolveEpisodeInList(
        episodes: realEps,
        context: context,
        isParentContainer: effectiveParent,
        platformAlbumTitle: albumTitle,
        platformAnchorId: startEpId?.toString(),
      );
      if (resolved == null) return _PlatformFetchResult.empty;

      final cid = int.tryParse(resolved.episode.id);
      if (cid == null || cid <= 0) return _PlatformFetchResult.empty;

      final xmlResp = await _dio.get<List<int>>(
        'https://comment.bilibili.com/$cid.xml',
        cancelToken: cancelToken,
        options: Options(responseType: ResponseType.bytes),
      );
      final rawBytes = xmlResp.data ?? const <int>[];
      if (rawBytes.isEmpty) return _PlatformFetchResult.empty;
      String xmlStr;
      try {
        xmlStr = utf8.decode(
          ZLibCodec(raw: true).decode(rawBytes),
          allowMalformed: true,
        );
      } catch (_) {
        xmlStr = utf8.decode(rawBytes, allowMalformed: true);
      }
      return _PlatformFetchResult(
        items: parseBilibiliXml(xmlStr),
        matched: resolved,
      );
    } catch (_) {
      return _PlatformFetchResult.empty;
    }
  }

  Future<Map<String, dynamic>> _fetchBiliSeasonDetail({
    int? seasonId,
    int? epId,
    required String cookie,
    CancelToken? cancelToken,
  }) async {
    final qp = <String, dynamic>{};
    if (seasonId != null) {
      qp['season_id'] = seasonId;
    } else if (epId != null) {
      qp['ep_id'] = epId;
    }
    if (qp.isEmpty) return const {};
    final resp = await _dio.get<dynamic>(
      'https://api.bilibili.com/pgc/view/web/season',
      queryParameters: qp,
      cancelToken: cancelToken,
      options: Options(
        headers: {
          'Referer': 'https://www.bilibili.com/',
          'Cookie': cookie,
        },
      ),
    );
    return _asMap(_asMap(resp.data)['result']);
  }

  static int? _findBetterBiliSiblingSeason({
    required Map<String, dynamic> seasonResult,
    required ParsedMediaTitle target,
    required int? currentSeasonId,
  }) {
    final seasons = seasonResult['seasons'];
    if (seasons is! List || seasons.length <= 1) return null;

    final curTitle = (seasonResult['season_title'] ?? '').toString().trim();
    final curFull = '${target.baseTitle} $curTitle'.trim();
    final curMatch = DanmakuEpisodeMatcher.scoreCandidateTitle(
      target: target,
      candidateTitle: curFull,
    );
    if (curMatch.accepted && !curMatch.isParentContainer && curMatch.score >= 900) {
      return null;
    }

    int? bestId;
    var bestScore = curMatch.accepted ? curMatch.score : -1000;
    for (final raw in seasons) {
      if (raw is! Map) continue;
      final sid = int.tryParse('${raw['season_id'] ?? ''}');
      final sTitle = (raw['season_title'] ?? '').toString().trim();
      if (sid == null || sid <= 0 || sTitle.isEmpty) continue;
      final combined = sTitle.contains(target.baseTitle)
          ? sTitle
          : '${target.baseTitle} $sTitle';
      final m = DanmakuEpisodeMatcher.scoreCandidateTitle(
        target: target,
        candidateTitle: combined,
      );
      if (m.accepted && !m.isParentContainer && m.score > bestScore) {
        bestScore = m.score;
        bestId = sid;
      }
    }
    return bestId != currentSeasonId ? bestId : null;
  }

  /// 解析 B站 `result['episodes']`，严格过滤 `section_type != 0`、`badge == 预告` 与 `pv == 1` 等预告分片。
  static List<PlatformEpisode> parseBilibiliEpisodes(List<dynamic> rawEps) {
    final out = <PlatformEpisode>[];
    for (final raw in rawEps) {
      if (raw is! Map) continue;
      final sectionType = int.tryParse('${raw['section_type'] ?? 0}') ?? 0;
      final pv = int.tryParse('${raw['pv'] ?? 0}') ?? 0;
      final badge = (raw['badge'] ?? '').toString().trim();
      final epTitle = (raw['title'] ?? '').toString().trim();
      final longTitle = (raw['long_title'] ?? '').toString().trim();
      final showTitle = (raw['show_title'] ?? '').toString().trim();

      if (DanmakuEpisodeMatcher.isExtraEpisode(
        title: showTitle.isNotEmpty ? showTitle : epTitle,
        longTitle: longTitle,
        badge: badge,
        sectionType: sectionType,
        isTrailer: pv == 1,
      )) {
        continue;
      }

      final cid = int.tryParse('${raw['cid'] ?? ''}');
      if (cid == null || cid <= 0) continue;
      final epId = '${raw['id'] ?? raw['ep_id'] ?? ''}'.trim();
      final durMs = int.tryParse('${raw['duration'] ?? ''}');
      final durSec = (durMs != null && durMs > 0)
          ? (durMs > 10000 ? (durMs / 1000).round() : durMs)
          : null;

      int? epNum = int.tryParse(epTitle);
      if (epNum == null && showTitle.isNotEmpty) {
        final p = DanmakuEpisodeMatcher.parseEpisodeTitle(showTitle, out.length);
        if (p.hasExplicitNumber && !p.isSpecial) epNum = p.episodeNumber;
      }

      out.add(
        PlatformEpisode(
          id: '$cid',
          anchorId: epId,
          index: out.length,
          epNumber: epNum,
          title: showTitle.isNotEmpty ? showTitle : epTitle,
          longTitle: longTitle,
          durationSec: durSec,
        ),
      );
    }
    return out;
  }

  Future<_PlatformFetchResult> _fetchIqiyiDanmaku({
    required DoubanAnchorInfo? douban,
    required _CrossPlatformAlbum? crossAlbum,
    required AdaptiveEpisodeContext context,
    required int durationSeconds,
    CancelToken? cancelToken,
  }) async {
    try {
      ResolvedEpisodeMatch? resolved;

      // 1. 优先尝试从爱奇艺跨站搜索结果中精确解析分集
      if (crossAlbum != null && crossAlbum.episodes.isNotEmpty) {
        resolved = DanmakuEpisodeMatcher.resolveEpisodeInList(
          episodes: crossAlbum.episodes,
          context: context,
          isParentContainer: crossAlbum.isParentContainer,
          platformAlbumTitle: crossAlbum.albumTitle,
          platformAnchorId: douban?.iqiyiStartTvid,
        );
      }

      // 2. 若未命中（例如集数 > 100 或跨站未返回），通过豆瓣官方 `iqiyiAid` 分页拉取精确分集
      final aid = douban?.iqiyiAid ??
          (crossAlbum != null && crossAlbum.albumId.length >= 6
              ? crossAlbum.albumId
              : null);
      if (resolved == null && aid != null && aid.isNotEmpty) {
        final albumTitle = crossAlbum?.albumTitle ?? douban?.title ?? '';
        final isParent = crossAlbum?.isParentContainer ?? false;
        final predictedEp = DanmakuEpisodeMatcher.predictTargetEpisodeNumber(
          context: context,
          isParentContainer: isParent,
          platformAlbumTitle: albumTitle,
        );
        if (predictedEp != null && predictedEp > 0) {
          final targetPage = ((predictedEp - 1) ~/ 100) + 1;
          final pageEps = await _fetchIqiyiAvListPage(
            aid: aid,
            page: targetPage,
            cancelToken: cancelToken,
          );
          if (pageEps.isNotEmpty) {
            resolved = DanmakuEpisodeMatcher.resolveEpisodeInList(
              episodes: pageEps,
              context: context,
              isParentContainer: isParent,
              platformAlbumTitle: albumTitle,
              platformAnchorId: douban?.iqiyiStartTvid,
            );
          }
        } else if (douban?.iqiyiStartTvid != null &&
            context.userEpisode.episodeNumber == 1 &&
            context.manualEpisodeOffset == 0) {
          resolved = ResolvedEpisodeMatch(
            episode: PlatformEpisode(
              id: douban!.iqiyiStartTvid!,
              anchorId: douban.iqiyiStartTvid!,
              index: 0,
              epNumber: 1,
            ),
            score: 85,
            strategy: 'douban_iqiyi_ep1',
          );
        }
      }

      final tvid = resolved?.episode.id;
      if (tvid == null || tvid.length < 4) return _PlatformFetchResult.empty;
      final p1 = tvid.substring(tvid.length - 4, tvid.length - 2);
      final p2 = tvid.substring(tvid.length - 2);

      // 每片 300 秒（5 分钟），并发拉取覆盖全片（最多 28 片 = 140 分钟）
      final totalParts = ((durationSeconds / 300).ceil()).clamp(6, 28);
      final all = <DanmakuItem>[];
      var nextPart = 1;
      var consecutiveMiss = 0;

      Future<void> worker() async {
        while (!(cancelToken?.isCancelled ?? false)) {
          final part = nextPart++;
          if (part > totalParts || consecutiveMiss >= 3) break;
          final url =
              'https://cmts.iqiyi.com/bullet/$p1/$p2/${tvid}_300_$part.z';
          try {
            final resp = await _dio.get<List<int>>(
              url,
              cancelToken: cancelToken,
              options: Options(responseType: ResponseType.bytes),
            );
            final raw = resp.data ?? const <int>[];
            if (raw.isEmpty) {
              consecutiveMiss++;
              continue;
            }
            consecutiveMiss = 0;
            final xmlStr = utf8.decode(
              zlib.decode(raw),
              allowMalformed: true,
            );
            all.addAll(parseIqiyiBulletXml(xmlStr));
          } catch (_) {
            consecutiveMiss++;
          }
        }
      }

      await Future.wait(List.generate(4, (_) => worker()));
      return _PlatformFetchResult(items: all, matched: resolved);
    } catch (_) {
      return _PlatformFetchResult.empty;
    }
  }

  Future<List<PlatformEpisode>> _fetchIqiyiAvListPage({
    required String aid,
    required int page,
    CancelToken? cancelToken,
  }) async {
    try {
      final resp = await _dio.get<dynamic>(
        'https://pcw-api.iqiyi.com/albums/album/avlistinfo',
        queryParameters: {'aid': aid, 'page': page, 'size': 100},
        cancelToken: cancelToken,
      );
      final eps = _asMap(_asMap(resp.data)['data'])['epsodelist'];
      if (eps is! List || eps.isEmpty) return const [];
      final out = <PlatformEpisode>[];
      for (final raw in eps) {
        if (raw is! Map) continue;
        final contentType = int.tryParse('${raw['contentType'] ?? 1}') ?? 1;
        if (contentType != 1) continue; // 仅保留正片
        final tvid = '${raw['tvId'] ?? ''}'.trim();
        if (tvid.length < 6) continue;
        final order = int.tryParse('${raw['order'] ?? raw['pd'] ?? ''}');
        final name = HtmlCleaner.strip((raw['name'] ?? raw['shortTitle'] ?? '').toString());
        final sub = HtmlCleaner.strip((raw['subtitle'] ?? '').toString());
        if (DanmakuEpisodeMatcher.isExtraEpisode(title: name, longTitle: sub)) {
          continue;
        }
        final dur = int.tryParse('${raw['timeLength'] ?? ''}');
        out.add(
          PlatformEpisode(
            id: tvid,
            anchorId: tvid,
            index: out.length,
            epNumber: order,
            title: name,
            longTitle: sub,
            durationSec: (dur != null && dur > 0) ? dur : null,
          ),
        );
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  Future<_PlatformFetchResult> _fetchTencentDanmaku({
    required DoubanAnchorInfo? douban,
    required _CrossPlatformAlbum? crossAlbum,
    required AdaptiveEpisodeContext context,
    CancelToken? cancelToken,
  }) async {
    try {
      ResolvedEpisodeMatch? resolved;

      // 1. 优先尝试从爱奇艺跨站索引中的腾讯分集解析
      if (crossAlbum != null && crossAlbum.episodes.isNotEmpty) {
        resolved = DanmakuEpisodeMatcher.resolveEpisodeInList(
          episodes: crossAlbum.episodes,
          context: context,
          isParentContainer: crossAlbum.isParentContainer,
          platformAlbumTitle: crossAlbum.albumTitle,
          platformAnchorId: douban?.qqStartVid,
        );
      }

      // 2. 若未命中（例如集数超出跨站列表，或仅豆瓣给出了 `qqCid`），调用腾讯 pbaccess 分集列表（支持 >100 集分页）
      final qqCid = douban?.qqCid ??
          (crossAlbum != null && crossAlbum.albumId.length >= 8
              ? crossAlbum.albumId
              : null);
      if (resolved == null && qqCid != null && qqCid.isNotEmpty) {
        final albumTitle = crossAlbum?.albumTitle ?? douban?.title ?? '';
        final isParent = crossAlbum?.isParentContainer ?? false;
        final predictedEp = DanmakuEpisodeMatcher.predictTargetEpisodeNumber(
          context: context,
          isParentContainer: isParent,
          platformAlbumTitle: albumTitle,
        );
        final qqEps = await _fetchTencentEpisodesByCid(
          cid: qqCid,
          targetEp: predictedEp,
          cancelToken: cancelToken,
        );
        if (qqEps.isNotEmpty) {
          resolved = DanmakuEpisodeMatcher.resolveEpisodeInList(
            episodes: qqEps,
            context: context,
            isParentContainer: isParent,
            platformAlbumTitle: albumTitle,
            platformAnchorId: douban?.qqStartVid,
          );
        }
      }

      // 3. 电影/单集兜底：仅当第 1 集且无手动偏移时使用豆瓣单集 vid
      if (resolved == null &&
          douban?.qqStartVid != null &&
          context.userEpisode.episodeNumber == 1 &&
          context.manualEpisodeOffset == 0 &&
          !context.userTitle.isSubArcOrLaterSeason) {
        resolved = ResolvedEpisodeMatch(
          episode: PlatformEpisode(
            id: douban!.qqStartVid!,
            anchorId: douban.qqStartVid!,
            index: 0,
            epNumber: 1,
          ),
          score: 85,
          strategy: 'douban_qq_ep1',
        );
      }

      final vid = resolved?.episode.id;
      if (vid == null || vid.isEmpty) return _PlatformFetchResult.empty;

      final baseResp = await _dio.get<dynamic>(
        'https://dm.video.qq.com/barrage/base/$vid',
        cancelToken: cancelToken,
      );
      final segIndex = _asMap(baseResp.data)['segment_index'];
      if (segIndex is! Map || segIndex.isEmpty) return _PlatformFetchResult.empty;

      final segNames = <String>[];
      final sortedKeys = segIndex.keys
          .map((k) => int.tryParse('$k') ?? 0)
          .toList()
        ..sort();
      for (final k in sortedKeys) {
        final v = segIndex['$k'];
        if (v is Map && v['segment_name'] != null) {
          segNames.add(v['segment_name'].toString());
        }
      }
      if (segNames.isEmpty) return _PlatformFetchResult.empty;

      // 若分片数极多（如 2.5h 电影有 300 段），均匀采样最多 45 段覆盖全片（已达 10,000+ 条）
      final selectedSegs = <String>[];
      const maxSegs = 45;
      if (segNames.length <= maxSegs) {
        selectedSegs.addAll(segNames);
      } else {
        for (var i = 0; i < maxSegs; i++) {
          final idx = ((i * (segNames.length - 1)) / (maxSegs - 1)).round();
          selectedSegs.add(segNames[idx]);
        }
      }

      final all = <DanmakuItem>[];
      var nextIdx = 0;
      Future<void> worker() async {
        while (!(cancelToken?.isCancelled ?? false)) {
          final i = nextIdx++;
          if (i >= selectedSegs.length) break;
          final sname = selectedSegs[i];
          try {
            final resp = await _dio.get<dynamic>(
              'https://dm.video.qq.com/barrage/segment/$vid/$sname',
              cancelToken: cancelToken,
            );
            all.addAll(parseTencentSegmentJson(_asMap(resp.data)));
          } catch (_) {}
        }
      }

      await Future.wait(List.generate(5, (_) => worker()));
      return _PlatformFetchResult(items: all, matched: resolved);
    } catch (_) {
      return _PlatformFetchResult.empty;
    }
  }

  Future<List<PlatformEpisode>> _fetchTencentEpisodesByCid({
    required String cid,
    int? targetEp,
    CancelToken? cancelToken,
  }) async {
    try {
      Future<Map<String, dynamic>> queryPage(String pageContext) async {
        final resp = await _dio.post<dynamic>(
          'https://pbaccess.video.qq.com/trpc.universal_backend_service.page_server_rpc.PageServer/GetPageData',
          queryParameters: const {'video_appid': '3000010', 'vplatform': '2'},
          data: {
            'page_params': {
              'req_from': 'web_vsite',
              'page_id': 'vsite_episode_list',
              'page_type': 'detail_operation',
              'id_type': '1',
              'page_size': '100',
              'cid': cid,
              'vid': '',
              'lid': '',
              'page_num': '',
              'page_context': pageContext,
              'detail_page_type': '1',
            },
            'has_cache': 1,
          },
          cancelToken: cancelToken,
          options: Options(
            headers: const {
              'Content-Type': 'application/json',
              'Referer': 'https://v.qq.com/',
            },
          ),
        );
        return _asMap(resp.data);
      }

      final firstPage = await queryPage('');
      final firstMod = _extractTencentModuleData(firstPage);
      if (firstMod.isEmpty) return const [];

      // 若目标集数超出首百集范围，根据 `tabs` 直接跳到包含目标集数的分片页
      if (targetEp != null && targetEp > 100) {
        final tabsRaw = _asMap(firstMod['module_params'])['tabs'];
        if (tabsRaw is String && tabsRaw.trim().startsWith('[')) {
          try {
            final tabs = jsonDecode(tabsRaw);
            if (tabs is List) {
              for (final t in tabs) {
                if (t is! Map) continue;
                final begin = int.tryParse('${t['begin'] ?? 0}') ?? 0;
                final end = int.tryParse('${t['end'] ?? 0}') ?? 0;
                final ctx = (t['page_context'] ?? '').toString();
                if (ctx.isNotEmpty && targetEp >= begin && targetEp <= end) {
                  final targetPage = await queryPage(ctx);
                  final targetMod = _extractTencentModuleData(targetPage);
                  final eps = parseTencentPbAccessEpisodes(targetMod);
                  if (eps.isNotEmpty) return eps;
                  break;
                }
              }
            }
          } catch (_) {}
        }
      }

      return parseTencentPbAccessEpisodes(firstMod);
    } catch (_) {
      return const [];
    }
  }

  static Map<String, dynamic> _extractTencentModuleData(
    Map<String, dynamic> payload,
  ) {
    final mld = _asMap(payload['data'])['module_list_datas'];
    if (mld is! List || mld.isEmpty) return const {};
    final mds = _asMap(mld.first)['module_datas'];
    if (mds is! List || mds.isEmpty) return const {};
    return _asMap(mds.first);
  }

  static List<PlatformEpisode> parseTencentPbAccessEpisodes(
    Map<String, dynamic> moduleData,
  ) {
    final itemDatas = _asMap(moduleData['item_data_lists'])['item_datas'];
    if (itemDatas is! List || itemDatas.isEmpty) return const [];
    final out = <PlatformEpisode>[];
    for (final raw in itemDatas) {
      if (raw is! Map) continue;
      final ip = _asMap(raw['item_params']);
      final vid = (ip['vid'] ?? '').toString().trim();
      if (vid.isEmpty) continue;
      final isTrailer = '${ip['is_trailer'] ?? '0'}' == '1';
      final titleNum = (ip['title'] ?? '').toString().trim();
      final playTitle = (ip['play_title'] ?? '').toString().trim();
      final unionTitle = (ip['union_title'] ?? '').toString().trim();

      if (DanmakuEpisodeMatcher.isExtraEpisode(
        title: '$titleNum $playTitle',
        longTitle: unionTitle,
        isTrailer: isTrailer,
      )) {
        continue;
      }

      int? epNum = int.tryParse(titleNum);
      if (epNum == null && playTitle.isNotEmpty) {
        final p = DanmakuEpisodeMatcher.parseEpisodeTitle(playTitle, out.length);
        if (p.hasExplicitNumber && !p.isSpecial) epNum = p.episodeNumber;
      }
      final durSec = int.tryParse('${ip['duration'] ?? ''}');
      out.add(
        PlatformEpisode(
          id: vid,
          anchorId: vid,
          index: out.length,
          epNumber: epNum,
          title: playTitle.isNotEmpty ? playTitle : titleNum,
          unionTitle: unionTitle,
          durationSec: (durSec != null && durSec > 0) ? durSec : null,
        ),
      );
    }
    return out;
  }

  Future<_PlatformFetchResult> _fetchMangoDanmaku({
    required _CrossPlatformAlbum? crossAlbum,
    required AdaptiveEpisodeContext context,
    required int durationSeconds,
    CancelToken? cancelToken,
  }) async {
    try {
      if (crossAlbum == null || crossAlbum.episodes.isEmpty) {
        return _PlatformFetchResult.empty;
      }
      final resolved = DanmakuEpisodeMatcher.resolveEpisodeInList(
        episodes: crossAlbum.episodes,
        context: context,
        isParentContainer: crossAlbum.isParentContainer,
        platformAlbumTitle: crossAlbum.albumTitle,
      );
      if (resolved == null) return _PlatformFetchResult.empty;

      final parts = resolved.episode.id.split(':');
      if (parts.length != 2) return _PlatformFetchResult.empty;
      final cid = parts[0];
      final vid = parts[1];
      if (cid.isEmpty || vid.isEmpty) return _PlatformFetchResult.empty;

      final ctlResp = await _dio.get<dynamic>(
        'https://galaxy.bz.mgtv.com/getctlbarrage',
        queryParameters: {
          'version': '8.1.39',
          'abroad': 0,
          'uuid': '',
          'os': '10.3.1',
          'vst': '3.0.1',
          'vid': vid,
          'cid': cid,
        },
        cancelToken: cancelToken,
      );
      final ctlData = _asMap(_asMap(ctlResp.data)['data']);
      final cdnVer = (ctlData['cdn_version'] ?? '')
          .toString()
          .replaceFirst(RegExp(r'^/+'), '');
      final cdnList = (ctlData['cdn_list'] ?? 'bullet-ali.hitv.com').toString();
      if (cdnVer.isEmpty) return _PlatformFetchResult.empty;
      final host = cdnList.split(',').first.trim();

      final totalMins = ((durationSeconds / 60).ceil()).clamp(15, 120);
      final step = totalMins > 45 ? 2 : 1;
      final minutes = <int>[for (var m = 0; m < totalMins; m += step) m];

      final all = <DanmakuItem>[];
      var nextIdx = 0;
      var misses = 0;
      Future<void> worker() async {
        while (!(cancelToken?.isCancelled ?? false)) {
          final i = nextIdx++;
          if (i >= minutes.length || misses >= 5) break;
          final minIdx = minutes[i];
          try {
            final resp = await _dio.get<dynamic>(
              'https://$host/$cdnVer/$minIdx.json',
              cancelToken: cancelToken,
            );
            final parsed = parseMangoMinuteJson(_asMap(resp.data));
            if (parsed.isEmpty) {
              misses++;
            } else {
              misses = 0;
              all.addAll(parsed);
            }
          } catch (_) {
            misses++;
          }
        }
      }

      await Future.wait(List.generate(4, (_) => worker()));
      return _PlatformFetchResult(items: all, matched: resolved);
    } catch (_) {
      return _PlatformFetchResult.empty;
    }
  }

  // ==================== 纯函数解析器（便于单元测试） ====================

  static List<DanmakuItem> parseBilibiliXml(String xmlStr) {
    if (xmlStr.trim().isEmpty) return const [];
    try {
      final doc = XmlDocument.parse(xmlStr);
      final out = <DanmakuItem>[];
      for (final node in doc.findAllElements('d')) {
        final p = node.getAttribute('p') ?? '';
        final text = node.innerText.trim();
        if (p.isEmpty || text.isEmpty) continue;
        final parts = p.split(',');
        if (parts.length < 4) continue;
        final sec = double.tryParse(parts[0]) ?? 0;
        final modeCode = int.tryParse(parts[1]) ?? 1;
        final rgb = int.tryParse(parts[3]) ?? 0xFFFFFF;
        out.add(
          DanmakuItem(
            timeMs: (sec * 1000).round().clamp(0, 86400000),
            text: text,
            mode: DanmakuMode.fromCode(modeCode),
            colorValue: 0xFF000000 | (rgb & 0xFFFFFF),
            source: 'B站',
          ),
        );
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  static List<DanmakuItem> parseIqiyiBulletXml(String xmlStr) {
    if (xmlStr.trim().isEmpty) return const [];
    try {
      final doc = XmlDocument.parse(xmlStr);
      final out = <DanmakuItem>[];
      for (final info in doc.findAllElements('bulletInfo')) {
        final content =
            info.findElements('content').firstOrNull?.innerText.trim() ?? '';
        if (content.isEmpty) continue;
        final secStr =
            info.findElements('showTime').firstOrNull?.innerText.trim() ?? '0';
        final sec = double.tryParse(secStr) ?? 0;
        final colorStr =
            info.findElements('color').firstOrNull?.innerText.trim() ?? 'ffffff';
        final rgb = int.tryParse(colorStr.replaceFirst('#', ''), radix: 16) ??
            0xFFFFFF;
        out.add(
          DanmakuItem(
            timeMs: (sec * 1000).round().clamp(0, 86400000),
            text: content,
            mode: DanmakuMode.scroll,
            colorValue: 0xFF000000 | (rgb & 0xFFFFFF),
            source: '爱奇艺',
          ),
        );
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  static List<DanmakuItem> parseTencentSegmentJson(
    Map<String, dynamic> payload,
  ) {
    final list = payload['barrage_list'];
    if (list is! List) return const [];
    final out = <DanmakuItem>[];
    for (final raw in list) {
      if (raw is! Map) continue;
      final content = (raw['content'] ?? '').toString().trim();
      if (content.isEmpty) continue;
      final offsetMs = int.tryParse('${raw['time_offset'] ?? 0}') ?? 0;
      var colorVal = 0xFFFFFFFF;
      final styleRaw = (raw['content_style'] ?? '').toString();
      if (styleRaw.isNotEmpty) {
        final cm = RegExp(r'"color"\s*:\s*"?([0-9a-fA-F]{6})"?')
            .firstMatch(styleRaw);
        if (cm != null) {
          final rgb = int.tryParse(cm.group(1)!, radix: 16);
          if (rgb != null) colorVal = 0xFF000000 | rgb;
        }
      }
      out.add(
        DanmakuItem(
          timeMs: offsetMs.clamp(0, 86400000),
          text: content,
          mode: DanmakuMode.scroll,
          colorValue: colorVal,
          source: '腾讯',
        ),
      );
    }
    return out;
  }

  static List<DanmakuItem> parseMangoMinuteJson(Map<String, dynamic> payload) {
    final data = payload['data'];
    final items = data is Map ? data['items'] : null;
    if (items is! List) return const [];
    final out = <DanmakuItem>[];
    for (final raw in items) {
      if (raw is! Map) continue;
      final content = (raw['content'] ?? '').toString().trim();
      if (content.isEmpty) continue;
      final timeMs = int.tryParse('${raw['time'] ?? 0}') ?? 0;
      out.add(
        DanmakuItem(
          timeMs: timeMs.clamp(0, 86400000),
          text: content,
          mode: DanmakuMode.scroll,
          colorValue: 0xFFFFFFFF,
          source: '芒果',
        ),
      );
    }
    return out;
  }

  /// 多平台弹幕合并、清洗、按时间窗口去重并均匀限流
  static ({List<DanmakuItem> items, Map<String, int> sourceCounts})
      mergeAndDeduplicate(
    List<List<DanmakuItem>> batches, {
    int maxCount = _maxMergedCount,
  }) {
    final seen = <String>{};
    final combined = <DanmakuItem>[];

    for (final batch in batches) {
      for (final d in batch) {
        final clean = d.text.replaceAll(RegExp(r'\s+'), ' ').trim();
        if (clean.isEmpty || clean.length > 60) continue;
        final bucket = d.timeMs ~/ 2500;
        final fp = '$bucket|${TextNormalizer.normalize(clean)}';
        if (!seen.add(fp)) continue;
        combined.add(
          DanmakuItem(
            timeMs: d.timeMs,
            text: clean,
            mode: d.mode,
            colorValue: d.colorValue,
            source: d.source,
          ),
        );
      }
    }

    combined.sort((a, b) => a.timeMs.compareTo(b.timeMs));

    List<DanmakuItem> finalList = combined;
    if (combined.length > maxCount && maxCount > 0) {
      // 按时间均匀采样，保证全片首尾都有高密度弹幕
      finalList = <DanmakuItem>[];
      final step = combined.length / maxCount;
      for (var i = 0; i < maxCount; i++) {
        finalList.add(
          combined[(i * step).floor().clamp(0, combined.length - 1)],
        );
      }
    }

    final counts = <String, int>{};
    for (final d in finalList) {
      if (d.source.isNotEmpty) {
        counts[d.source] = (counts[d.source] ?? 0) + 1;
      }
    }
    return (items: finalList, sourceCounts: counts);
  }

  static int? _parseDurationString(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return null;
    final hms = RegExp(r'^(\d{1,2}):(\d{2}):(\d{2})$').firstMatch(s);
    if (hms != null) {
      final h = int.parse(hms.group(1)!);
      final m = int.parse(hms.group(2)!);
      final sec = int.parse(hms.group(3)!);
      return h * 3600 + m * 60 + sec;
    }
    final ms = RegExp(r'^(\d{1,3}):(\d{2})$').firstMatch(s);
    if (ms != null) {
      final m = int.parse(ms.group(1)!);
      final sec = int.parse(ms.group(2)!);
      return m * 60 + sec;
    }
    final minOnly = RegExp(r'^(\d{1,3})\s*(?:m|min|分钟?)$', caseSensitive: false)
        .firstMatch(s);
    if (minOnly != null) {
      return int.parse(minOnly.group(1)!) * 60;
    }
    return null;
  }

  static String _cleanTitle(String raw) {
    return raw
        .replaceAll(
          RegExp(r'\b(TC|TS|HD|BD|DVD|1080P|720P|4K)\b', caseSensitive: false),
          '',
        )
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
