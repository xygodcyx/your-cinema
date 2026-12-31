import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../data/models/media_models.dart';
import '../data/models/video_models.dart';
import 'download_manager.dart';

class ResumeLineSelection {
  const ResumeLineSelection({
    required this.sourceIndex,
    required this.episodeIndex,
    required this.episodeUrl,
  });

  final int sourceIndex;
  final int episodeIndex;
  final String episodeUrl;
}

enum StreamSpeedGrade {
  fast('极速'),
  medium('流畅'),
  slow('偏慢'),
  failed('不可用');

  const StreamSpeedGrade(this.label);
  final String label;

  static StreamSpeedGrade? fromString(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    for (final v in StreamSpeedGrade.values) {
      if (v.name == raw) return v;
    }
    return null;
  }
}

class StreamProbeResult {
  const StreamProbeResult({
    required this.reachable,
    required this.ttfbMs,
    required this.speedKbps,
    required this.grade,
    required this.testedAt,
  });

  /// 预期流畅起播速度阈值：满足该带宽与首包延迟即判定为达标快源
  static const int expectedMinSpeedKbps = 800;
  static const int expectedMaxTtfbMs = 1500;

  final bool reachable;
  final int ttfbMs;
  final int speedKbps;
  final StreamSpeedGrade grade;
  final int testedAt;

  bool meetsExpectedSpeed({
    int minSpeedKbps = expectedMinSpeedKbps,
    int maxTtfbMs = expectedMaxTtfbMs,
  }) =>
      reachable && speedKbps >= minSpeedKbps && ttfbMs <= maxTtfbMs;

  /// 综合流畅度得分（越高越快、越不易卡顿）
  int get rankScore => computeRankScore(
        reachable: reachable,
        ttfbMs: ttfbMs,
        speedKbps: speedKbps,
      );

  static int computeRankScore({
    required bool reachable,
    required int ttfbMs,
    required int speedKbps,
  }) {
    if (!reachable) return -100000;
    // 带宽权重为主（避免低码率卡顿），首包延迟为辅（决定秒播起播速度）
    final bwPts = speedKbps.clamp(0, 12000) * 2;
    final latencyPenalty = ttfbMs.clamp(0, 8000);
    return 10000 + bwPts - latencyPenalty;
  }

  static StreamSpeedGrade classify({
    required bool reachable,
    required int ttfbMs,
    required int speedKbps,
  }) {
    if (!reachable) return StreamSpeedGrade.failed;
    if (speedKbps >= 800 && ttfbMs <= 1500) return StreamSpeedGrade.fast;
    if (speedKbps >= 260 && ttfbMs <= 3500) return StreamSpeedGrade.medium;
    return StreamSpeedGrade.slow;
  }

  static String formatSpeed(int speedKbps) {
    if (speedKbps <= 0) return '';
    if (speedKbps >= 1024) {
      return '${(speedKbps / 1024).toStringAsFixed(1)}MB/s';
    }
    return '${speedKbps}KB/s';
  }
}

/// 真实视频流测速引擎：
/// - HLS (.m3u8)：拉取播放列表（含 Master 跳转），提取首片 .ts/.m4s 并读取前 256KB 实测起播延迟与真实带宽；
/// - 直链 MP4/MKV：通过 Range: bytes=0-262143 实测 TTFB 与下载吞吐；
/// - 杜绝只测 API 延迟导致的“接口快但播放卡顿”误判。
class StreamSpeedTester {
  StreamSpeedTester({Dio? dio})
      : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 4),
                receiveTimeout: const Duration(seconds: 5),
                followRedirects: true,
                maxRedirects: 5,
                headers: const {
                  'User-Agent':
                      'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36',
                },
              ),
            );

  static const int _probeByteLimit = 256 * 1024; // 256KB 轻量采样

  final Dio _dio;

  Future<StreamProbeResult> probeUrl(
    String rawUrl, {
    CancelToken? cancelToken,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final url = rawUrl.trim();
    if (url.isEmpty ||
        (!url.startsWith('http://') && !url.startsWith('https://'))) {
      return StreamProbeResult(
        reachable: false,
        ttfbMs: 9999,
        speedKbps: 0,
        grade: StreamSpeedGrade.failed,
        testedAt: now,
      );
    }

    try {
      if (url.toLowerCase().contains('.m3u8')) {
        return await _probeHls(url, now, cancelToken: cancelToken);
      }
      return await _probeDirectStream(url, now, cancelToken: cancelToken);
    } catch (_) {
      return StreamProbeResult(
        reachable: false,
        ttfbMs: 9999,
        speedKbps: 0,
        grade: StreamSpeedGrade.failed,
        testedAt: now,
      );
    }
  }

  Future<StreamProbeResult> _probeHls(
    String playlistUrl,
    int now, {
    CancelToken? cancelToken,
  }) async {
    final sw = Stopwatch()..start();
    var currentUri = Uri.parse(playlistUrl);

    final resp = await _dio.get<String>(
      currentUri.toString(),
      cancelToken: cancelToken,
      options: Options(responseType: ResponseType.plain),
    );
    final playlistTtfb = sw.elapsedMilliseconds;
    final body = resp.data ?? '';
    if ((resp.statusCode ?? 0) < 200 ||
        (resp.statusCode ?? 0) >= 300 ||
        !body.contains('#EXTM3U')) {
      return StreamProbeResult(
        reachable: false,
        ttfbMs: 9999,
        speedKbps: 0,
        grade: StreamSpeedGrade.failed,
        testedAt: now,
      );
    }

    var parsed = HlsPlaylistParser.parse(body, currentUri);
    if (parsed.isMaster && parsed.bestVariantUrl != null) {
      currentUri = Uri.parse(parsed.bestVariantUrl!);
      final subResp = await _dio.get<String>(
        currentUri.toString(),
        cancelToken: cancelToken,
        options: Options(responseType: ResponseType.plain),
      );
      final subBody = subResp.data ?? '';
      if (!subBody.contains('#EXTM3U')) {
        return StreamProbeResult(
          reachable: false,
          ttfbMs: 9999,
          speedKbps: 0,
          grade: StreamSpeedGrade.failed,
          testedAt: now,
        );
      }
      parsed = HlsPlaylistParser.parse(subBody, currentUri);
    }

    if (parsed.segmentUrls.isEmpty) {
      return StreamProbeResult(
        reachable: false,
        ttfbMs: 9999,
        speedKbps: 0,
        grade: StreamSpeedGrade.failed,
        testedAt: now,
      );
    }

    // 拉取首片 .ts 前 256KB 测量真实视频 CDN 速度
    final segProbe = await _probeDirectStream(
      parsed.segmentUrls.first,
      now,
      cancelToken: cancelToken,
      allowAnyContentType: true,
    );
    if (!segProbe.reachable) return segProbe;

    final totalTtfb = playlistTtfb + segProbe.ttfbMs;
    return StreamProbeResult(
      reachable: true,
      ttfbMs: totalTtfb,
      speedKbps: segProbe.speedKbps,
      grade: StreamProbeResult.classify(
        reachable: true,
        ttfbMs: totalTtfb,
        speedKbps: segProbe.speedKbps,
      ),
      testedAt: now,
    );
  }

  Future<StreamProbeResult> _probeDirectStream(
    String url,
    int now, {
    CancelToken? cancelToken,
    bool allowAnyContentType = false,
  }) async {
    final internalToken = CancelToken();
    cancelToken?.whenCancel.then((_) {
      if (!internalToken.isCancelled) internalToken.cancel('parent');
    });

    final sw = Stopwatch()..start();
    final resp = await _dio.get<ResponseBody>(
      url,
      cancelToken: internalToken,
      options: Options(
        responseType: ResponseType.stream,
        headers: const {'Range': 'bytes=0-262143'},
      ),
    );
    final ttfb = sw.elapsedMilliseconds.clamp(1, 30000);
    final code = resp.statusCode ?? 0;
    if (code < 200 || code >= 300) {
      return StreamProbeResult(
        reachable: false,
        ttfbMs: 9999,
        speedKbps: 0,
        grade: StreamSpeedGrade.failed,
        testedAt: now,
      );
    }

    if (!allowAnyContentType) {
      final ct = (resp.headers.value('content-type') ?? '').toLowerCase();
      if (ct.contains('text/html')) {
        return StreamProbeResult(
          reachable: false,
          ttfbMs: 9999,
          speedKbps: 0,
          grade: StreamSpeedGrade.failed,
          testedAt: now,
        );
      }
    }

    final dlSw = Stopwatch()..start();
    var bytesRead = 0;
    try {
      await for (final Uint8List chunk in resp.data!.stream) {
        bytesRead += chunk.length;
        if (bytesRead >= _probeByteLimit || dlSw.elapsedMilliseconds >= 2500) {
          if (!internalToken.isCancelled) internalToken.cancel('limit_reached');
          break;
        }
      }
    } catch (_) {
      // 主动截断读取（limit_reached）属于正常结束
      if (bytesRead == 0) rethrow;
    } finally {
      dlSw.stop();
    }

    if (bytesRead <= 0) {
      return StreamProbeResult(
        reachable: false,
        ttfbMs: 9999,
        speedKbps: 0,
        grade: StreamSpeedGrade.failed,
        testedAt: now,
      );
    }

    final dlMs = dlSw.elapsedMilliseconds.clamp(10, 30000);
    // KB/s = (bytes / 1024) / (ms / 1000)
    final kbps = ((bytesRead * 1000) / (1024 * dlMs)).round();
    final grade = StreamProbeResult.classify(
      reachable: true,
      ttfbMs: ttfb,
      speedKbps: kbps,
    );
    return StreamProbeResult(
      reachable: true,
      ttfbMs: ttfb,
      speedKbps: kbps,
      grade: grade,
      testedAt: now,
    );
  }

  /// 探测单条播放线路并附带实测速度信息
  Future<VideoSourceLine> probeLine(
    VideoSourceLine line, {
    CancelToken? cancelToken,
  }) async {
    final eps = line.episodes;
    if (eps.isEmpty) {
      return line.copyWithSpeed(
        speedLatencyMs: 9999,
        speedKbps: 0,
        speedGrade: StreamSpeedGrade.failed.name,
        speedTestedAt: DateTime.now().millisecondsSinceEpoch,
      );
    }
    final probe = await probeUrl(eps.first.url, cancelToken: cancelToken);
    return line.copyWithSpeed(
      speedLatencyMs: probe.ttfbMs,
      speedKbps: probe.speedKbps,
      speedGrade: probe.grade.name,
      speedTestedAt: probe.testedAt,
    );
  }

  /// 判断单条线路实测速度是否已达到预期流畅阈值
  static bool lineMeetsExpectedSpeed(
    VideoSourceLine line, {
    int minSpeedKbps = StreamProbeResult.expectedMinSpeedKbps,
    int maxTtfbMs = StreamProbeResult.expectedMaxTtfbMs,
  }) {
    if (!line.hasSpeedResult || line.isFailedSpeed) return false;
    final kbps = line.speedKbps ?? 0;
    final latency = line.speedLatencyMs ?? 9999;
    return kbps >= minSpeedKbps && latency <= maxTtfbMs;
  }

  /// 对一组播放线路并发测速，返回按流畅度（最快、最不易卡顿）排序后的线路列表；
  /// 开启 `stopOnExpectedSpeed` 时，一旦命中达到预期速度的线路立即停止剩余探测并提前返回。
  Future<List<VideoSourceLine>> testAndSortLines(
    List<VideoSourceLine> lines, {
    int concurrency = 5,
    CancelToken? cancelToken,
    bool stopOnExpectedSpeed = false,
    int expectedSpeedKbps = StreamProbeResult.expectedMinSpeedKbps,
    int expectedMaxTtfbMs = StreamProbeResult.expectedMaxTtfbMs,
    void Function(List<VideoSourceLine> partialSorted)? onProgress,
    void Function(int done, int total)? onStep,
  }) async {
    if (lines.isEmpty) return const [];

    final updated = List<VideoSourceLine>.from(lines);
    final innerToken = CancelToken();
    cancelToken?.whenCancel.then((_) {
      if (!innerToken.isCancelled) innerToken.cancel('parent');
    });

    var nextIdx = 0;
    var doneCount = 0;
    onStep?.call(0, updated.length);

    Future<void> worker() async {
      while (!innerToken.isCancelled) {
        final idx = nextIdx++;
        if (idx >= updated.length) break;
        final line = updated[idx];
        final tested = await probeLine(line, cancelToken: innerToken);
        if (cancelToken?.isCancelled ?? false) break;
        updated[idx] = tested;
        doneCount++;
        onStep?.call(doneCount, updated.length);
        onProgress?.call(sortLinesBySpeed(updated));
        if (stopOnExpectedSpeed &&
            lineMeetsExpectedSpeed(
              tested,
              minSpeedKbps: expectedSpeedKbps,
              maxTtfbMs: expectedMaxTtfbMs,
            )) {
          if (!innerToken.isCancelled) innerToken.cancel('expected_speed_met');
          break;
        }
      }
    }

    final workerCount = lines.length < concurrency ? lines.length : concurrency;
    await Future.wait(List.generate(workerCount, (_) => worker()));
    return sortLinesBySpeed(updated);
  }

  static List<VideoSourceLine> sortLinesBySpeed(List<VideoSourceLine> lines) {
    final indexed = [
      for (var i = 0; i < lines.length; i++) (index: i, line: lines[i]),
    ];
    indexed.sort((a, b) {
      final scoreCmp =
          b.line.speedSortScore.compareTo(a.line.speedSortScore);
      if (scoreCmp != 0) return scoreCmp;
      // 同分值保持先返回的优先顺序（最先响应的通常更快）
      return a.index.compareTo(b.index);
    });
    return [for (final item in indexed) item.line];
  }

  /// 续播线路选择：
  /// - 若已完成测速（存在有效测速线路），自动选择最快且包含目标集数的线路；
  /// - 若尚未测速，则优先沿用上次观看的来源线路。
  static ResumeLineSelection? pickBestResumeLine({
    required List<VideoSourceLine> sources,
    required WatchHistoryEntry history,
    int fallbackSourceIndex = 0,
  }) {
    if (sources.isEmpty) return null;

    int resolveEpisodeIndex(List<EpisodeItem> eps) {
      final histTitle = history.episodeTitle.trim();
      if (histTitle.isNotEmpty) {
        final byTitle = eps.indexWhere((e) => e.title.trim() == histTitle);
        if (byTitle >= 0) return byTitle;
      }
      return history.episodeIndex.clamp(0, eps.length - 1);
    }

    bool coversTargetEpisode(List<EpisodeItem> eps) {
      if (eps.isEmpty) return false;
      final histTitle = history.episodeTitle.trim();
      if (histTitle.isNotEmpty &&
          eps.any((e) => e.title.trim() == histTitle)) {
        return true;
      }
      return history.episodeIndex >= 0 && history.episodeIndex < eps.length;
    }

    final testedValidIndices = <int>[
      for (var i = 0; i < sources.length; i++)
        if (sources[i].hasSpeedResult &&
            !sources[i].isFailedSpeed &&
            sources[i].episodes.isNotEmpty)
          i,
    ]..sort(
        (a, b) => sources[b].speedSortScore.compareTo(sources[a].speedSortScore),
      );

    int chosenIdx = -1;
    if (testedValidIndices.isNotEmpty) {
      // 已完成测速：优先最快且包含目标集数的线路，否则退回全局最快有效线路
      for (final idx in testedValidIndices) {
        if (coversTargetEpisode(sources[idx].episodes)) {
          chosenIdx = idx;
          break;
        }
      }
      chosenIdx = chosenIdx >= 0 ? chosenIdx : testedValidIndices.first;
    } else {
      final matched = sources.indexWhere(
        (s) => s.sourceName == history.sourceName && s.episodes.isNotEmpty,
      );
      if (matched >= 0) {
        chosenIdx = matched;
      } else {
        final fb = fallbackSourceIndex.clamp(0, sources.length - 1);
        if (sources[fb].episodes.isNotEmpty) {
          chosenIdx = fb;
        } else {
          chosenIdx = sources.indexWhere((s) => s.episodes.isNotEmpty);
        }
      }
    }

    if (chosenIdx < 0) return null;
    final eps = sources[chosenIdx].episodes;
    if (eps.isEmpty) return null;
    final epIdx = resolveEpisodeIndex(eps);
    return ResumeLineSelection(
      sourceIndex: chosenIdx,
      episodeIndex: epIdx,
      episodeUrl: eps[epIdx].url,
    );
  }
}
