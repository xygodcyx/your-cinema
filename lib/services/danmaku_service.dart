import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:dio/dio.dart';
import 'package:xml/xml.dart';

import '../data/db/app_database.dart';
import '../data/models/community_models.dart';
import '../data/models/video_models.dart';

class _ResolvedPlatformIds {
  int? biliSeasonId;
  String? iqiyiAid;
  String? iqiyiTvid;
  final List<String> iqiyiEpisodeTvids = [];
  String? qqVid;
  final List<String> qqEpisodeVids = [];
  String? mgtvCid;
  String? mgtvVid;
  final List<({String cid, String vid})> mgtvEpisodes = [];
}

/// 全平台公开弹幕聚合引擎（B站 + 爱奇艺 + 腾讯视频 + 芒果TV）：
/// 1) 并发解析影片在四大平台的精确剧集 ID（豆瓣 vendors + 爱奇艺跨站索引 + B站 PGC 检索）；
/// 2) 并发拉取各平台全时段弹幕分片，在后台 Isolate 中清洗、跨平台去重、合并并按时间轴排序；
/// 3) 默认在线播放实时获取不落盘，仅离线下载视频按需保存与读取离线弹幕。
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
    final m = RegExp(r'(\d+)').firstMatch(episodeTitle);
    if (m != null) {
      final n = int.tryParse(m.group(1)!);
      if (n != null && n > 0 && n <= 2000) return n;
    }
    return episodeIndex + 1;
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
    int? durationSeconds,
    bool forceRefresh = false,
    bool useOfflineCache = false,
    bool saveForOffline = false,
    CancelToken? cancelToken,
  }) async {
    final cleanTitle = _cleanTitle(title);
    final videoKey = TextNormalizer.canonicalTitleKey(cleanTitle);
    final epNum = resolveEpisodeNumber(
      episodeTitle: episodeTitle,
      episodeIndex: episodeIndex,
    );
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
    if (useOfflineCache) {
      offlineBackup = await _db.getCachedDanmaku(cacheKey);
      if (!forceRefresh &&
          offlineBackup != null &&
          offlineBackup.items.isNotEmpty) {
        return offlineBackup;
      }
    }

    // 2. 并发发现 B站 / 爱奇艺 / 腾讯 / 芒果 平台对应剧集 ID
    final ids = _ResolvedPlatformIds();
    await Future.wait([
      _discoverFromDoubanVendors(
        title: cleanTitle,
        doubanId: doubanId,
        ids: ids,
        cancelToken: cancelToken,
      ),
      _discoverFromIqiyiCrossSearch(
        title: cleanTitle,
        ids: ids,
        cancelToken: cancelToken,
      ),
      _discoverFromBilibiliSearch(
        title: cleanTitle,
        ids: ids,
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

    // 3. 并发拉取四大平台全量弹幕
    final targetDurationSec = (durationSeconds != null && durationSeconds > 60)
        ? durationSeconds
        : 7200; // 默认按 120 分钟覆盖电影/长剧全片

    final batches = await Future.wait<List<DanmakuItem>>([
      _fetchBilibiliDanmaku(
        seasonId: ids.biliSeasonId,
        epNum: epNum,
        cancelToken: cancelToken,
      ),
      _fetchIqiyiDanmaku(
        ids: ids,
        epNum: epNum,
        durationSeconds: targetDurationSec,
        cancelToken: cancelToken,
      ),
      _fetchTencentDanmaku(
        ids: ids,
        epNum: epNum,
        cancelToken: cancelToken,
      ),
      _fetchMangoDanmaku(
        ids: ids,
        epNum: epNum,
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
          );
    }

    final bundle = DanmakuBundle(
      cacheKey: cacheKey,
      items: merged.items,
      sourceCounts: merged.sourceCounts,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );

    // 5. 仅离线下载保存时写入本地 SQLite 离线弹幕备份
    if (saveForOffline) {
      await _db.saveCachedDanmaku(
        cacheKey: cacheKey,
        videoKey: videoKey,
        episodeIndex: epNum,
        bundle: bundle,
      );
    }
    return bundle;
  }

  // ==================== 平台 ID 发现 ====================

  Future<void> _discoverFromDoubanVendors({
    required String title,
    required String doubanId,
    required _ResolvedPlatformIds ids,
    CancelToken? cancelToken,
  }) async {
    try {
      var sid = doubanId.trim();
      var mediaType = 'movie';
      if (sid.isEmpty) {
        final searchResp = await _dio.get<dynamic>(
          'https://m.douban.com/rexxar/api/v2/search/movie',
          queryParameters: {'q': title, 'count': 4},
          cancelToken: cancelToken,
          options: Options(
            headers: const {'Referer': 'https://m.douban.com/search/'},
          ),
        );
        final items = _asMap(searchResp.data)['items'];
        if (items is List) {
          final targetNorm = TextNormalizer.canonicalTitleKey(title);
          for (final raw in items) {
            if (raw is! Map) continue;
            final tt = (raw['target_type'] ?? '').toString();
            if (tt != 'movie' && tt != 'tv') continue;
            final target = raw['target'];
            if (target is! Map) continue;
            final candId = (target['id'] ?? '').toString().trim();
            final candTitle = (target['title'] ?? '').toString().trim();
            if (candId.isEmpty) continue;
            if (sid.isEmpty) {
              sid = candId;
              mediaType = tt;
            }
            if (TextNormalizer.canonicalTitleKey(candTitle) == targetNorm) {
              sid = candId;
              mediaType = tt;
              break;
            }
          }
        }
      }
      if (sid.isEmpty) return;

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
          if (m['vendors'] is List) {
            detail = m;
            break;
          }
        } catch (_) {}
      }

      final vendors = detail['vendors'];
      if (vendors is! List) return;
      for (final v in vendors) {
        if (v is! Map) continue;
        final uri = (v['uri'] ?? v['url'] ?? '').toString();
        if (uri.isEmpty) continue;

        final biliMatch = RegExp(r'bilibili://pgc/season/(\d+)').firstMatch(uri);
        if (biliMatch != null) {
          ids.biliSeasonId ??= int.tryParse(biliMatch.group(1)!);
        }

        if (uri.startsWith('iqiyi://')) {
          final aidM = RegExp(r'[?&]aid=(\d+)').firstMatch(uri);
          final tvidM = RegExp(r'[?&]tvid=(\d+)').firstMatch(uri);
          if (aidM != null) ids.iqiyiAid ??= aidM.group(1);
          if (tvidM != null) ids.iqiyiTvid ??= tvidM.group(1);
        }

        if (uri.startsWith('txvideo://')) {
          final vidM = RegExp(r'[?&]vid=([a-zA-Z0-9]{11})').firstMatch(uri);
          if (vidM != null) ids.qqVid ??= vidM.group(1);
        }
      }
    } catch (_) {}
  }

  Future<void> _discoverFromIqiyiCrossSearch({
    required String title,
    required _ResolvedPlatformIds ids,
    CancelToken? cancelToken,
  }) async {
    try {
      final resp = await _dio.get<dynamic>(
        'https://mesh.if.iqiyi.com/portal/lw/search/homePageV3',
        queryParameters: {'key': title, 'pageNum': 1, 'pageSize': 5},
        cancelToken: cancelToken,
      );
      final templates = _asMap(_asMap(resp.data)['data'])['templates'];
      if (templates is! List) return;
      final targetNorm = TextNormalizer.canonicalTitleKey(title);

      for (final raw in templates) {
        if (raw is! Map) continue;
        final ai = raw['albumInfo'];
        if (ai is! Map) continue;
        final aTitle = HtmlCleaner.strip((ai['title'] ?? '').toString());
        if (aTitle.isEmpty) continue;
        final aNorm = TextNormalizer.canonicalTitleKey(aTitle);
        if (aNorm != targetNorm &&
            !aNorm.startsWith(targetNorm) &&
            !targetNorm.startsWith(aNorm)) {
          continue;
        }

        final siteId = (ai['siteId'] ?? '').toString().toLowerCase();
        final videos = ai['videos'];
        if (videos is! List || videos.isEmpty) continue;

        if (siteId == 'iqiyi' && ids.iqiyiEpisodeTvids.isEmpty) {
          for (final v in videos) {
            if (v is! Map) continue;
            final qid = '${v['qipuId'] ?? ''}'.trim();
            if (qid.length >= 6 && qid != '0') {
              ids.iqiyiEpisodeTvids.add(qid);
            }
          }
        } else if (siteId == 'qq' && ids.qqEpisodeVids.isEmpty) {
          for (final v in videos) {
            if (v is! Map) continue;
            final rawUrl = Uri.decodeFull((v['pageUrl'] ?? '').toString());
            final m = RegExp(r'v\.qq\.com/x/cover/[a-zA-Z0-9]+/([a-zA-Z0-9]{11})\.html')
                .firstMatch(rawUrl);
            if (m != null) ids.qqEpisodeVids.add(m.group(1)!);
          }
        } else if (siteId == 'imgo' && ids.mgtvEpisodes.isEmpty) {
          for (final v in videos) {
            if (v is! Map) continue;
            final rawUrl = Uri.decodeFull((v['pageUrl'] ?? '').toString());
            final m = RegExp(r'mgtv\.com/b/(\d+)/(\d+)\.html').firstMatch(rawUrl);
            if (m != null) {
              ids.mgtvEpisodes.add((cid: m.group(1)!, vid: m.group(2)!));
            }
          }
        }
      }
    } catch (_) {}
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

  Future<void> _discoverFromBilibiliSearch({
    required String title,
    required _ResolvedPlatformIds ids,
    CancelToken? cancelToken,
  }) async {
    if (ids.biliSeasonId != null) return;
    try {
      final cookie = await _ensureBiliCookie(cancelToken);
      final targetNorm = TextNormalizer.canonicalTitleKey(title);
      for (final stype in const ['media_ft', 'media_bangumi']) {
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
        if (list is! List) continue;
        for (final raw in list.take(5)) {
          if (raw is! Map) continue;
          final candTitle = HtmlCleaner.strip((raw['title'] ?? '').toString());
          final candNorm = TextNormalizer.canonicalTitleKey(candTitle);
          if (candNorm == targetNorm ||
              candNorm.startsWith(targetNorm) ||
              targetNorm.startsWith(candNorm)) {
            final sid = int.tryParse('${raw['season_id'] ?? ''}');
            if (sid != null && sid > 0) {
              ids.biliSeasonId ??= sid;
              return;
            }
          }
        }
      }
    } catch (_) {}
  }

  // ==================== 四大平台弹幕拉取 ====================

  Future<List<DanmakuItem>> _fetchBilibiliDanmaku({
    required int? seasonId,
    required int epNum,
    CancelToken? cancelToken,
  }) async {
    if (seasonId == null) return const [];
    try {
      final cookie = await _ensureBiliCookie(cancelToken);
      final resp = await _dio.get<dynamic>(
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
      final eps = _asMap(_asMap(resp.data)['result'])['episodes'];
      if (eps is! List || eps.isEmpty) return const [];
      final idx = (epNum - 1).clamp(0, eps.length - 1);
      final ep = eps[idx];
      if (ep is! Map) return const [];
      final cid = int.tryParse('${ep['cid'] ?? ''}');
      if (cid == null || cid <= 0) return const [];

      final xmlResp = await _dio.get<List<int>>(
        'https://comment.bilibili.com/$cid.xml',
        cancelToken: cancelToken,
        options: Options(responseType: ResponseType.bytes),
      );
      final rawBytes = xmlResp.data ?? const <int>[];
      if (rawBytes.isEmpty) return const [];
      String xmlStr;
      try {
        xmlStr = utf8.decode(
          ZLibCodec(raw: true).decode(rawBytes),
          allowMalformed: true,
        );
      } catch (_) {
        xmlStr = utf8.decode(rawBytes, allowMalformed: true);
      }
      return parseBilibiliXml(xmlStr);
    } catch (_) {
      return const [];
    }
  }

  Future<List<DanmakuItem>> _fetchIqiyiDanmaku({
    required _ResolvedPlatformIds ids,
    required int epNum,
    required int durationSeconds,
    CancelToken? cancelToken,
  }) async {
    try {
      String? tvid;
      if (ids.iqiyiEpisodeTvids.isNotEmpty) {
        final idx = (epNum - 1).clamp(0, ids.iqiyiEpisodeTvids.length - 1);
        tvid = ids.iqiyiEpisodeTvids[idx];
      } else if (ids.iqiyiAid != null && ids.iqiyiAid!.isNotEmpty) {
        // 用爱奇艺专辑列表查精确分集 tvId
        if (epNum > 1 || ids.iqiyiTvid == null) {
          try {
            final epResp = await _dio.get<dynamic>(
              'https://pcw-api.iqiyi.com/albums/album/avlistinfo',
              queryParameters: {
                'aid': ids.iqiyiAid,
                'page': 1,
                'size': 100,
              },
              cancelToken: cancelToken,
            );
            final eps = _asMap(_asMap(epResp.data)['data'])['epsodelist'];
            if (eps is List && eps.isNotEmpty) {
              final idx = (epNum - 1).clamp(0, eps.length - 1);
              final ep = eps[idx];
              if (ep is Map) {
                final id = '${ep['tvId'] ?? ''}'.trim();
                if (id.length >= 6) tvid = id;
              }
            }
          } catch (_) {}
        }
        tvid ??= ids.iqiyiTvid;
      } else {
        tvid = ids.iqiyiTvid;
      }

      if (tvid == null || tvid.length < 4) return const [];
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
      return all;
    } catch (_) {
      return const [];
    }
  }

  Future<List<DanmakuItem>> _fetchTencentDanmaku({
    required _ResolvedPlatformIds ids,
    required int epNum,
    CancelToken? cancelToken,
  }) async {
    try {
      String? vid;
      if (ids.qqEpisodeVids.isNotEmpty) {
        final idx = (epNum - 1).clamp(0, ids.qqEpisodeVids.length - 1);
        vid = ids.qqEpisodeVids[idx];
      } else if (epNum == 1) {
        vid = ids.qqVid;
      }
      if (vid == null || vid.isEmpty) return const [];

      final baseResp = await _dio.get<dynamic>(
        'https://dm.video.qq.com/barrage/base/$vid',
        cancelToken: cancelToken,
      );
      final segIndex = _asMap(baseResp.data)['segment_index'];
      if (segIndex is! Map || segIndex.isEmpty) return const [];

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
      if (segNames.isEmpty) return const [];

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
      return all;
    } catch (_) {
      return const [];
    }
  }

  Future<List<DanmakuItem>> _fetchMangoDanmaku({
    required _ResolvedPlatformIds ids,
    required int epNum,
    required int durationSeconds,
    CancelToken? cancelToken,
  }) async {
    try {
      String? cid = ids.mgtvCid;
      String? vid = ids.mgtvVid;
      if (ids.mgtvEpisodes.isNotEmpty) {
        final idx = (epNum - 1).clamp(0, ids.mgtvEpisodes.length - 1);
        cid = ids.mgtvEpisodes[idx].cid;
        vid = ids.mgtvEpisodes[idx].vid;
      }
      if (cid == null || vid == null || cid.isEmpty || vid.isEmpty) {
        return const [];
      }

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
      final cdnVer = (ctlData['cdn_version'] ?? '').toString().replaceFirst(RegExp(r'^/+'), '');
      final cdnList = (ctlData['cdn_list'] ?? 'bullet-ali.hitv.com').toString();
      if (cdnVer.isEmpty) return const [];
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
      return all;
    } catch (_) {
      return const [];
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
        finalList.add(combined[(i * step).floor().clamp(0, combined.length - 1)]);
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
