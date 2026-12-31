import 'dart:convert';
import 'dart:math' as math;

import 'package:dio/dio.dart';

import 'local_media_server.dart';

/// 被识别出的插播广告区间（基于原始未清洗时间轴，单位毫秒）
class HlsAdInterval {
  const HlsAdInterval({
    required this.startMs,
    required this.endMs,
    required this.segmentCount,
  });

  final int startMs;
  final int endMs;
  final int segmentCount;

  int get durationMs => math.max(0, endMs - startMs);
}

/// HLS 播放列表广告识别与清洗结果
class HlsCleanResult {
  const HlsCleanResult({
    required this.cleanedM3u8,
    required this.keptSegmentUrls,
    required this.removedAdIntervals,
    required this.totalOriginalMs,
    required this.totalCleanedMs,
    required this.mediaBaseUri,
  });

  final String cleanedM3u8;
  final List<String> keptSegmentUrls;
  final List<HlsAdInterval> removedAdIntervals;
  final int totalOriginalMs;
  final int totalCleanedMs;
  final Uri mediaBaseUri;

  bool get hadAds => removedAdIntervals.isNotEmpty;

  int get removedAdCount => removedAdIntervals.length;

  int get totalRemovedMs =>
      removedAdIntervals.fold<int>(0, (acc, e) => acc + e.durationMs);

  int get totalRemovedSeconds => (totalRemovedMs / 1000.0).round();
}

/// 原始时间轴映射到纯净正片时间轴的结果
class TimelinePositionMapping {
  const TimelinePositionMapping({
    required this.cleanMs,
    required this.inAdInterval,
  });

  final int cleanMs;
  final bool inAdInterval;
}

class _HlsSegment {
  const _HlsSegment({
    required this.originalIndex,
    required this.extinfLine,
    required this.durationSec,
    required this.extraTags,
    required this.resolvedUri,
    required this.originAndDir,
    required this.dirPath,
    required this.filename,
    required this.stemPrefix,
    required this.seqNumber,
    required this.activeKeyTag,
    required this.activeMapTag,
  });

  final int originalIndex;
  final String extinfLine;
  final double durationSec;
  final List<String> extraTags;
  final String resolvedUri;
  final String originAndDir;
  final String dirPath;
  final String filename;
  final String stemPrefix;
  final int? seqNumber;
  final String? activeKeyTag;
  final String? activeMapTag;
}

class _HlsBlock {
  _HlsBlock({
    required this.segments,
    required this.precededByExplicitDiscontinuity,
  });

  final List<_HlsSegment> segments;
  final bool precededByExplicitDiscontinuity;

  double get durationSec =>
      segments.fold<double>(0.0, (sum, s) => sum + s.durationSec);

  String get exactUrlSignature => segments.map((s) => s.resolvedUri).join('|');

  String get dominantOriginAndDir {
    final counts = <String, int>{};
    for (final s in segments) {
      counts[s.originAndDir] = (counts[s.originAndDir] ?? 0) + 1;
    }
    String best = '';
    var bestCount = -1;
    for (final e in counts.entries) {
      if (e.value > bestCount) {
        bestCount = e.value;
        best = e.key;
      }
    }
    return best;
  }

  String get dominantDirPath {
    final counts = <String, int>{};
    for (final s in segments) {
      counts[s.dirPath] = (counts[s.dirPath] ?? 0) + 1;
    }
    String best = '';
    var bestCount = -1;
    for (final e in counts.entries) {
      if (e.value > bestCount) {
        bestCount = e.value;
        best = e.key;
      }
    }
    return best;
  }

  String get dominantStemPrefix {
    final counts = <String, int>{};
    for (final s in segments) {
      if (s.stemPrefix.isEmpty) continue;
      counts[s.stemPrefix] = (counts[s.stemPrefix] ?? 0) + 1;
    }
    if (counts.isEmpty) return '';
    String best = '';
    var bestCount = -1;
    for (final e in counts.entries) {
      if (e.value > bestCount) {
        bestCount = e.value;
        best = e.key;
      }
    }
    // 仅当该前缀覆盖块内大多数切片时视为有效命名模式（避免随机 MD5 误判）
    return bestCount * 2 >= segments.length ? best : '';
  }
}

/// HLS 切片广告识别、自动剔除与纯净时间轴映射引擎：
/// - 识别采集源 `.m3u8` 中通过 `#EXT-X-DISCONTINUITY` 或跨目录注入的插播广告切片；
/// - 重写纯净播放列表（全量转为绝对远端切片 URL，保留正确的 AES-128 密钥与初始化段）；
/// - 经由 `LocalMediaServer` 本机回环地址喂给播放器，零中转流量、自动跳过广告且让弹幕时间轴回归纯净版；
/// - 当用户关闭自动去广告时，仍可基于识别出的广告区间自动扣除广告时长，补偿弹幕时间轴。
class HlsAdCleaner {
  HlsAdCleaner({Dio? dio})
      : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 5),
                receiveTimeout: const Duration(seconds: 6),
                headers: const {
                  'User-Agent':
                      'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36',
                },
              ),
            );

  static final RegExp _uriAttrRegex = RegExp(r'URI="([^"]+)"');
  static final RegExp _extinfDurationRegex = RegExp(r'#EXTINF:\s*([0-9.]+)');
  static final RegExp _trailingDigitsRegex = RegExp(r'(\d+)$');
  static final RegExp _adKeywordRegex = RegExp(
    r'(/ads?/|advert|guanggao|_ad_|_ads_|-ad-|/promo/|sponsor|gg_ad|ad_video)',
    caseSensitive: false,
  );

  final Dio _dio;

  static bool looksLikeHlsUrl(String url) {
    final lower = url.toLowerCase();
    if (lower.contains('.m3u8')) return true;
    final uri = Uri.tryParse(url);
    return uri != null && uri.path.toLowerCase().endsWith('.m3u8');
  }

  /// 获取并分析远端 `.m3u8`：
  /// - 若检测到插播广告且 `stripAds == true`，通过 `LocalMediaServer` 返回纯净播放列表回环地址；
  /// - 若无广告或 `stripAds == false` 或网络异常，无缝回退到原始 `rawUrl`（并在有广告时仍返回 `cleanResult` 用于弹幕时间补偿）。
  Future<({String playbackUrl, HlsCleanResult? cleanResult})>
      preparePlaybackUrl(
    String rawUrl, {
    bool stripAds = true,
    CancelToken? cancelToken,
  }) async {
    if (!looksLikeHlsUrl(rawUrl)) {
      return (playbackUrl: rawUrl, cleanResult: null);
    }

    try {
      final fetched = await fetchAndCleanMediaPlaylist(
        rawUrl,
        cancelToken: cancelToken,
      );
      if (fetched == null) {
        return (playbackUrl: rawUrl, cleanResult: null);
      }

      if (fetched.hadAds && stripAds) {
        final localUrl = await LocalMediaServer.instance
            .registerVirtualPlaylist(fetched.cleanedM3u8);
        return (playbackUrl: localUrl, cleanResult: fetched);
      }

      return (playbackUrl: rawUrl, cleanResult: fetched);
    } catch (_) {
      return (playbackUrl: rawUrl, cleanResult: null);
    }
  }

  /// 拉取远端 HLS（自动追踪 Master Playlist 最高码率子列表及 HTTP 重定向）并执行广告清洗
  Future<HlsCleanResult?> fetchAndCleanMediaPlaylist(
    String rawUrl, {
    CancelToken? cancelToken,
  }) async {
    var currentUri = Uri.parse(rawUrl);
    for (var hop = 0; hop < 3; hop++) {
      final resp = await _dio.get<String>(
        currentUri.toString(),
        cancelToken: cancelToken,
        options: Options(responseType: ResponseType.plain),
      );
      final body = resp.data;
      if (body == null || !body.contains('#EXTM3U')) return null;

      final resolvedBase = resp.realUri.hasScheme ? resp.realUri : currentUri;
      if (_isMasterPlaylist(body)) {
        // 含有独立音轨的 Master Playlist 不降级为单轨子列表，避免丢声音
        if (_hasSeparateAudioRendition(body)) return null;
        final variantUrl = _pickBestVariantUrl(body, resolvedBase);
        if (variantUrl == null) return null;
        currentUri = Uri.parse(variantUrl);
        continue;
      }

      return cleanMediaPlaylist(body, resolvedBase);
    }
    return null;
  }

  static bool _isMasterPlaylist(String body) =>
      body.contains('#EXT-X-STREAM-INF');

  static bool _hasSeparateAudioRendition(String body) {
    for (final raw in const LineSplitter().convert(body)) {
      final line = raw.trim();
      if (line.startsWith('#EXT-X-MEDIA:') &&
          line.contains('TYPE=AUDIO') &&
          line.contains('URI=')) {
        return true;
      }
    }
    return false;
  }

  static String? _pickBestVariantUrl(String body, Uri baseUri) {
    final lines = const LineSplitter().convert(body);
    String? bestUrl;
    var bestBw = -1;
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i].trim();
      if (!line.startsWith('#EXT-X-STREAM-INF')) continue;
      final bwMatch = RegExp(r'BANDWIDTH=(\d+)').firstMatch(line);
      final bw = int.tryParse(bwMatch?.group(1) ?? '0') ?? 0;
      for (var j = i + 1; j < lines.length; j++) {
        final next = lines[j].trim();
        if (next.isEmpty || next.startsWith('#')) continue;
        if (bw >= bestBw) {
          bestBw = bw;
          bestUrl = baseUri.resolve(next).toString();
        }
        break;
      }
    }
    return bestUrl;
  }

  /// 纯函数：分析 Media Playlist，识别并剔除插播广告块，生成绝对地址纯净 `.m3u8`
  static HlsCleanResult cleanMediaPlaylist(String rawM3u8, Uri baseUri) {
    final lines = const LineSplitter().convert(rawM3u8);
    final headerLines = <String>[];
    final allSegments = <_HlsSegment>[];
    final explicitDiscontinuityBefore = <int>{};
    var hasEndlist = false;
    var baseMediaSequence = 0;

    String? currentKeyTag;
    String? currentMapTag;
    String? pendingExtinf;
    double pendingDuration = 0.0;
    final pendingExtraTags = <String>[];
    var seenFirstSegment = false;
    var sawExplicitDiscontinuity = false;

    for (final raw in lines) {
      final line = raw.trim();
      if (line.isEmpty) continue;

      if (line == '#EXT-X-ENDLIST') {
        hasEndlist = true;
        continue;
      }

      if (line == '#EXT-X-DISCONTINUITY') {
        if (seenFirstSegment) {
          sawExplicitDiscontinuity = true;
        }
        continue;
      }

      if (line.startsWith('#EXT-X-KEY:')) {
        final resolved = _resolveUriAttr(line, baseUri);
        currentKeyTag =
            resolved.contains('METHOD=NONE') ? null : resolved;
        continue;
      }

      if (line.startsWith('#EXT-X-MAP:')) {
        currentMapTag = _resolveUriAttr(line, baseUri);
        continue;
      }

      if (line.startsWith('#EXTINF:')) {
        pendingExtinf = line;
        final m = _extinfDurationRegex.firstMatch(line);
        pendingDuration = double.tryParse(m?.group(1) ?? '') ?? 0.0;
        continue;
      }

      if (line.startsWith('#')) {
        if (!seenFirstSegment && pendingExtinf == null) {
          if (line.startsWith('#EXT-X-MEDIA-SEQUENCE:')) {
            baseMediaSequence = int.tryParse(
                  line.substring('#EXT-X-MEDIA-SEQUENCE:'.length).trim(),
                ) ??
                0;
          }
          // 播放列表头标签（#EXTM3U / VERSION / TARGETDURATION / MEDIA-SEQUENCE 等）
          if (!line.startsWith('#EXT-X-BYTERANGE') &&
              !line.startsWith('#EXT-X-PROGRAM-DATE-TIME')) {
            headerLines.add(line);
            continue;
          }
        }
        pendingExtraTags.add(line);
        continue;
      }

      // 切片 URI 行
      final resolvedUri = baseUri.resolve(line);
      final resolvedStr = resolvedUri.toString();
      final (originAndDir, dirPath, filename) = _splitUrlParts(resolvedUri);
      final (stemPrefix, seqNum) = _extractStemAndSeq(filename);

      if (sawExplicitDiscontinuity) {
        explicitDiscontinuityBefore.add(allSegments.length);
        sawExplicitDiscontinuity = false;
      }
      seenFirstSegment = true;

      allSegments.add(
        _HlsSegment(
          originalIndex: allSegments.length,
          extinfLine: pendingExtinf ?? '#EXTINF:4.000,',
          durationSec: pendingDuration,
          extraTags: List<String>.unmodifiable(pendingExtraTags),
          resolvedUri: resolvedStr,
          originAndDir: originAndDir,
          dirPath: dirPath,
          filename: filename,
          stemPrefix: stemPrefix,
          seqNumber: seqNum,
          activeKeyTag: currentKeyTag,
          activeMapTag: currentMapTag,
        ),
      );
      pendingExtinf = null;
      pendingDuration = 0.0;
      pendingExtraTags.clear();
    }

    final totalOriginalSec =
        allSegments.fold<double>(0.0, (s, e) => s + e.durationSec);
    final totalOriginalMs = (totalOriginalSec * 1000).round();

    // 切片极少或短片/预告片（< 2 分钟）不做剔除，避免误伤
    if (allSegments.length < 6 || totalOriginalSec < 120.0) {
      return HlsCleanResult(
        cleanedM3u8: _rebuildM3u8(
          headerLines: headerLines,
          blocks: [
            _HlsBlock(
              segments: allSegments,
              precededByExplicitDiscontinuity: false,
            ),
          ],
          keptIndices: allSegments.isEmpty ? const {} : const {0},
          hasEndlist: hasEndlist,
          baseMediaSequence: baseMediaSequence,
        ),
        keptSegmentUrls: [for (final s in allSegments) s.resolvedUri],
        removedAdIntervals: const [],
        totalOriginalMs: totalOriginalMs,
        totalCleanedMs: totalOriginalMs,
        mediaBaseUri: baseUri,
      );
    }

    // 决定是否启用隐式路径变化切块（当无显式 discontinuity 且非多 CDN 轮询时）
    final dirDur = <String, double>{};
    var dirTransitions = 0;
    for (var i = 0; i < allSegments.length; i++) {
      final d = allSegments[i].dirPath;
      dirDur[d] = (dirDur[d] ?? 0.0) + allSegments[i].durationSec;
      if (i > 0 && allSegments[i].dirPath != allSegments[i - 1].dirPath) {
        dirTransitions++;
      }
    }
    final topDirDur =
        dirDur.values.isEmpty ? 0.0 : dirDur.values.reduce(math.max);
    final allowImplicitDirSplit =
        dirTransitions > 0 &&
        dirTransitions <= 20 &&
        topDirDur >= totalOriginalSec * 0.75;

    // 切分为连续块
    final blocks = <_HlsBlock>[];
    var currentSegs = <_HlsSegment>[];
    var currentExplicit = false;

    for (var i = 0; i < allSegments.length; i++) {
      final seg = allSegments[i];
      final isExplicitSplit = explicitDiscontinuityBefore.contains(i);
      final isImplicitDirSplit = !isExplicitSplit &&
          allowImplicitDirSplit &&
          currentSegs.isNotEmpty &&
          seg.dirPath != currentSegs.last.dirPath;

      if (currentSegs.isNotEmpty && (isExplicitSplit || isImplicitDirSplit)) {
        blocks.add(
          _HlsBlock(
            segments: currentSegs,
            precededByExplicitDiscontinuity: currentExplicit,
          ),
        );
        currentSegs = <_HlsSegment>[];
        currentExplicit = isExplicitSplit;
      }
      currentSegs.add(seg);
    }
    if (currentSegs.isNotEmpty) {
      blocks.add(
        _HlsBlock(
          segments: currentSegs,
          precededByExplicitDiscontinuity: currentExplicit,
        ),
      );
    }

    // 只有一个连续块 -> 无插播广告
    if (blocks.length < 2) {
      return HlsCleanResult(
        cleanedM3u8: _rebuildM3u8(
          headerLines: headerLines,
          blocks: blocks,
          keptIndices: const {0},
          hasEndlist: hasEndlist,
          baseMediaSequence: baseMediaSequence,
        ),
        keptSegmentUrls: [for (final s in allSegments) s.resolvedUri],
        removedAdIntervals: const [],
        totalOriginalMs: totalOriginalMs,
        totalCleanedMs: totalOriginalMs,
        mediaBaseUri: baseUri,
      );
    }

    // 计算正片主导特征（按总时长聚合 originAndDir / dirPath / stemPrefix）
    final originDirTotals = <String, double>{};
    final dirPathTotals = <String, double>{};
    final blockSigCounts = <String, int>{};

    for (final b in blocks) {
      final dur = b.durationSec;
      final od = b.dominantOriginAndDir;
      final dp = b.dominantDirPath;
      originDirTotals[od] = (originDirTotals[od] ?? 0.0) + dur;
      dirPathTotals[dp] = (dirPathTotals[dp] ?? 0.0) + dur;
      final sig = b.exactUrlSignature;
      blockSigCounts[sig] = (blockSigCounts[sig] ?? 0) + 1;
    }

    final mainOriginDir = _maxKey(originDirTotals);
    final mainDirPath = _maxKey(dirPathTotals);
    final mainDirDuration = dirPathTotals[mainDirPath] ?? 0.0;

    // 仅在正片主导目录统计稳定文件名前缀（排除随机 MD5 文件名）
    final mainStemTotals = <String, int>{};
    var mainDirSegCount = 0;
    for (final s in allSegments) {
      if (s.dirPath != mainDirPath) continue;
      mainDirSegCount++;
      if (s.stemPrefix.isNotEmpty) {
        mainStemTotals[s.stemPrefix] = (mainStemTotals[s.stemPrefix] ?? 0) + 1;
      }
    }
    var mainStem = '';
    var mainStemCount = 0;
    for (final e in mainStemTotals.entries) {
      if (e.value > mainStemCount) {
        mainStemCount = e.value;
        mainStem = e.key;
      }
    }
    final hasStableMainStem =
        mainDirSegCount > 0 && mainStemCount >= (mainDirSegCount * 0.75);

    bool matchesMainMovie(_HlsBlock b) {
      if (b.dominantDirPath != mainDirPath) return false;
      if (hasStableMainStem && b.dominantStemPrefix.isNotEmpty) {
        return b.dominantStemPrefix == mainStem;
      }
      return true;
    }

    // 逐块判定是否为插播广告
    final adBlockIndices = <int>{};
    for (var i = 0; i < blocks.length; i++) {
      final b = blocks[i];
      final dur = b.durationSec;

      // 单段插播广告通常不超过 120 秒，且远小于正片总时长
      if (dur <= 0 || dur > 120.0) continue;
      if (mainDirDuration > 0 && dur >= mainDirDuration * 0.15) continue;

      final isRepeated = (blockSigCounts[b.exactUrlSignature] ?? 0) >= 2;
      final isForeignDir =
          b.dominantDirPath != mainDirPath ||
          b.dominantOriginAndDir != mainOriginDir;
      final blockStem = b.dominantStemPrefix;
      final isForeignStem =
          hasStableMainStem && blockStem.isNotEmpty && blockStem != mainStem;
      final hasAdKeyword =
          b.segments.any((s) => _adKeywordRegex.hasMatch(s.resolvedUri));

      // 夹心连续序号判定：前后块同属正片且切片序号严格衔接（如 00073 -> 00074），中间块必为插入物
      final isSandwichedBetweenConsecutiveMain = i > 0 &&
          i < blocks.length - 1 &&
          matchesMainMovie(blocks[i - 1]) &&
          matchesMainMovie(blocks[i + 1]) &&
          _isSequenceConsecutive(blocks[i - 1], blocks[i + 1]);

      // 片头贴片（block[0]）限制更严（<= 60s）防止误切正片片头曲
      final isPreRoll = i == 0;
      final isPostRoll = i == blocks.length - 1;
      final withinEdgeLimit = dur <= 60.0 && dur < mainDirDuration * 0.10;

      var isAd = false;
      if (isRepeated) {
        isAd = true;
      } else if (isSandwichedBetweenConsecutiveMain) {
        isAd = true;
      } else if (hasAdKeyword) {
        isAd = true;
      } else if (isPreRoll || isPostRoll) {
        if (withinEdgeLimit && (isForeignDir || isForeignStem)) {
          isAd = true;
        }
      } else {
        // 片中插播（前后都有块）
        if (isForeignDir || isForeignStem) {
          isAd = true;
        }
      }

      if (isAd) {
        adBlockIndices.add(i);
      }
    }

    // 安全守卫：若未检出广告或异常剔除比例超过 45%，回退保留全部
    final removedSec = adBlockIndices.fold<double>(
      0.0,
      (sum, idx) => sum + blocks[idx].durationSec,
    );
    if (adBlockIndices.isEmpty ||
        adBlockIndices.length == blocks.length ||
        removedSec >= totalOriginalSec * 0.45) {
      return HlsCleanResult(
        cleanedM3u8: _rebuildM3u8(
          headerLines: headerLines,
          blocks: blocks,
          keptIndices: {for (var i = 0; i < blocks.length; i++) i},
          hasEndlist: hasEndlist,
          baseMediaSequence: baseMediaSequence,
        ),
        keptSegmentUrls: [for (final s in allSegments) s.resolvedUri],
        removedAdIntervals: const [],
        totalOriginalMs: totalOriginalMs,
        totalCleanedMs: totalOriginalMs,
        mediaBaseUri: baseUri,
      );
    }

    // 汇总被剔除广告区间与保留块
    final keptIndices = <int>{};
    final removedIntervals = <HlsAdInterval>[];
    final keptUrls = <String>[];
    var cursorSec = 0.0;

    for (var i = 0; i < blocks.length; i++) {
      final b = blocks[i];
      final startMs = (cursorSec * 1000).round();
      cursorSec += b.durationSec;
      final endMs = (cursorSec * 1000).round();

      if (adBlockIndices.contains(i)) {
        removedIntervals.add(
          HlsAdInterval(
            startMs: startMs,
            endMs: endMs,
            segmentCount: b.segments.length,
          ),
        );
      } else {
        keptIndices.add(i);
        for (final s in b.segments) {
          keptUrls.add(s.resolvedUri);
        }
      }
    }

    final cleanedM3u8 = _rebuildM3u8(
      headerLines: headerLines,
      blocks: blocks,
      keptIndices: keptIndices,
      hasEndlist: hasEndlist,
      baseMediaSequence: baseMediaSequence,
    );
    final totalRemovedMs =
        removedIntervals.fold<int>(0, (acc, e) => acc + e.durationMs);

    return HlsCleanResult(
      cleanedM3u8: cleanedM3u8,
      keptSegmentUrls: keptUrls,
      removedAdIntervals: removedIntervals,
      totalOriginalMs: totalOriginalMs,
      totalCleanedMs: math.max(0, totalOriginalMs - totalRemovedMs),
      mediaBaseUri: baseUri,
    );
  }

  /// 未剥离广告播放时，将原始播放位置映射为纯净版正片时间轴（供弹幕精准对齐）
  static TimelinePositionMapping mapRawPositionToCleanMs(
    int rawPositionMs,
    List<HlsAdInterval> adIntervals,
  ) {
    if (adIntervals.isEmpty || rawPositionMs <= 0) {
      return TimelinePositionMapping(
        cleanMs: math.max(0, rawPositionMs),
        inAdInterval: false,
      );
    }

    var subtracted = 0;
    for (final ad in adIntervals) {
      if (rawPositionMs >= ad.endMs) {
        subtracted += ad.durationMs;
      } else if (rawPositionMs >= ad.startMs) {
        return TimelinePositionMapping(
          cleanMs: math.max(0, ad.startMs - subtracted),
          inAdInterval: true,
        );
      } else {
        break;
      }
    }
    return TimelinePositionMapping(
      cleanMs: math.max(0, rawPositionMs - subtracted),
      inAdInterval: false,
    );
  }

  /// 反向映射：纯净版正片时间 -> 含广告原始流时间（切换“自动跳过广告”开关时无感续播）
  static int mapCleanPositionToRawMs(
    int cleanPositionMs,
    List<HlsAdInterval> adIntervals,
  ) {
    if (adIntervals.isEmpty || cleanPositionMs <= 0) {
      return math.max(0, cleanPositionMs);
    }
    var rawPos = cleanPositionMs;
    for (final ad in adIntervals) {
      if (rawPos >= ad.startMs) {
        rawPos += ad.durationMs;
      } else {
        break;
      }
    }
    return rawPos;
  }

  static String _rebuildM3u8({
    required List<String> headerLines,
    required List<_HlsBlock> blocks,
    required Set<int> keptIndices,
    required bool hasEndlist,
    required int baseMediaSequence,
  }) {
    final out = StringBuffer();
    if (headerLines.isEmpty || headerLines.first != '#EXTM3U') {
      out.writeln('#EXTM3U');
    }
    for (final h in headerLines) {
      out.writeln(h);
    }

    String? emittedKey;
    String? emittedMap;
    int? prevKeptBlockIdx;
    var emittedSegmentCount = 0;

    for (var i = 0; i < blocks.length; i++) {
      if (!keptIndices.contains(i)) continue;
      final block = blocks[i];

      if (prevKeptBlockIdx != null) {
        final prevBlock = blocks[prevKeptBlockIdx];
        final hadSkippedBetween = i - prevKeptBlockIdx > 1;
        final resumesContinuousStream =
            prevBlock.dominantDirPath == block.dominantDirPath &&
            (_isSequenceConsecutive(prevBlock, block) ||
                (prevBlock.dominantStemPrefix.isNotEmpty &&
                    prevBlock.dominantStemPrefix == block.dominantStemPrefix));

        // 若两段保留块之间原本有显式不连续标记，且不属于同源连续正片续接，则保留不连续标记以防解码异常
        final needDiscontinuity =
            (block.precededByExplicitDiscontinuity || hadSkippedBetween) &&
            !resumesContinuousStream;
        if (needDiscontinuity) {
          out.writeln('#EXT-X-DISCONTINUITY');
        }
      }

      for (final seg in block.segments) {
        var effectiveKey = seg.activeKeyTag;
        // RFC 8216: AES-128 未显式声明 IV 时以原始 Media Sequence 作为 IV；
        // 剔除前序广告后序号偏移，需为后续切片显式固化原始 IV 以防解密花屏。
        if (effectiveKey != null &&
            effectiveKey.contains('METHOD=AES-128') &&
            !effectiveKey.contains('IV=')) {
          final origSeq = baseMediaSequence + seg.originalIndex;
          final newSeq = baseMediaSequence + emittedSegmentCount;
          if (newSeq != origSeq) {
            final ivHex = origSeq.toRadixString(16).padLeft(32, '0');
            effectiveKey = '$effectiveKey,IV=0x$ivHex';
          }
        }

        if (effectiveKey != emittedKey) {
          out.writeln(effectiveKey ?? '#EXT-X-KEY:METHOD=NONE');
          emittedKey = effectiveKey;
        }
        if (seg.activeMapTag != emittedMap && seg.activeMapTag != null) {
          out.writeln(seg.activeMapTag!);
          emittedMap = seg.activeMapTag;
        }
        for (final extra in seg.extraTags) {
          out.writeln(extra);
        }
        out.writeln(seg.extinfLine);
        out.writeln(seg.resolvedUri);
        emittedSegmentCount++;
      }

      prevKeptBlockIdx = i;
    }

    if (hasEndlist) {
      out.writeln('#EXT-X-ENDLIST');
    }
    return out.toString();
  }

  static bool _isSequenceConsecutive(_HlsBlock prev, _HlsBlock next) {
    if (prev.segments.isEmpty || next.segments.isEmpty) return false;
    final lastNum = prev.segments.last.seqNumber;
    final firstNum = next.segments.first.seqNumber;
    if (lastNum == null || firstNum == null) return false;
    final diff = firstNum - lastNum;
    return diff >= 1 && diff <= 3;
  }

  static String _resolveUriAttr(String tagLine, Uri baseUri) {
    return tagLine.replaceAllMapped(_uriAttrRegex, (m) {
      final rawUri = m.group(1)!;
      if (rawUri.isEmpty) return m.group(0)!;
      return 'URI="${baseUri.resolve(rawUri)}"';
    });
  }

  static (String originAndDir, String dirPath, String filename) _splitUrlParts(
    Uri uri,
  ) {
    final path = uri.path;
    final slash = path.lastIndexOf('/');
    final dirPath = slash >= 0 ? path.substring(0, slash + 1) : '/';
    final filename = slash >= 0 ? path.substring(slash + 1) : path;
    final portPart = uri.hasPort ? ':${uri.port}' : '';
    final originAndDir = '${uri.scheme}://${uri.host}$portPart$dirPath';
    return (originAndDir, dirPath, filename);
  }

  /// 提取切片文件名的稳定前缀与尾部自增序号（兼容 `0589980e288000073.ts`、`seg_0001.ts`、`00001.ts`）
  static (String stemPrefix, int? seqNumber) _extractStemAndSeq(
    String filename,
  ) {
    final dot = filename.lastIndexOf('.');
    final base = dot > 0 ? filename.substring(0, dot) : filename;
    final m = _trailingDigitsRegex.firstMatch(base);
    if (m == null) return (base, null);

    final digits = m.group(1)!;
    // 长数字串取最后 9 位做连续序号对比，避免溢出且兼顾高位数自增命名
    final seqSlice =
        digits.length > 9 ? digits.substring(digits.length - 9) : digits;
    final seqNum = int.tryParse(seqSlice);
    final prefix = base.substring(0, m.start);
    return (prefix, seqNum);
  }

  static String _maxKey(Map<String, double> totals) {
    var bestKey = '';
    var bestVal = -1.0;
    for (final e in totals.entries) {
      if (e.value > bestVal) {
        bestVal = e.value;
        bestKey = e.key;
      }
    }
    return bestKey;
  }
}
