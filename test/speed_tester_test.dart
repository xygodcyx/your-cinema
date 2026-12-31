import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:your_cinema/data/models/media_models.dart';
import 'package:your_cinema/data/models/video_models.dart';
import 'package:your_cinema/services/stream_speed_tester.dart';

class _RealHttpOverrides extends HttpOverrides {}

void main() {
  group('StreamSpeedTester & fastest-first sorting', () {
    test('sortLinesBySpeed puts fast lines ahead of slow and failed lines', () {
      final lines = [
        const VideoSourceLine(
          videoId: 1,
          sourceName: '失效源',
          playFrom: 'm3u8',
          playUrlRaw: r'正片$https://a.example/1.m3u8',
          speedLatencyMs: 9999,
          speedKbps: 0,
          speedGrade: 'failed',
          updatedAt: 1,
        ),
        const VideoSourceLine(
          videoId: 1,
          sourceName: '偏慢源',
          playFrom: 'm3u8',
          playUrlRaw: r'正片$https://b.example/1.m3u8',
          speedLatencyMs: 1800,
          speedKbps: 220,
          speedGrade: 'slow',
          updatedAt: 1,
        ),
        const VideoSourceLine(
          videoId: 1,
          sourceName: '极速源',
          playFrom: 'm3u8',
          playUrlRaw: r'正片$https://c.example/1.m3u8',
          speedLatencyMs: 140,
          speedKbps: 3600,
          speedGrade: 'fast',
          updatedAt: 1,
        ),
        const VideoSourceLine(
          videoId: 1,
          sourceName: '流畅源',
          playFrom: 'm3u8',
          playUrlRaw: r'正片$https://d.example/1.m3u8',
          speedLatencyMs: 420,
          speedKbps: 900,
          speedGrade: 'medium',
          updatedAt: 1,
        ),
      ];

      final sorted = StreamSpeedTester.sortLinesBySpeed(lines);
      expect(
        sorted.map((e) => e.sourceName).toList(),
        equals(['极速源', '流畅源', '偏慢源', '失效源']),
      );
      expect(sorted.first.speedBadgeText, '3.5MB/s');
      expect(sorted.last.speedBadgeText, '不可用');
    });

    test('probes real local HLS playlist and measures segment speed', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      final payload = Uint8List(128 * 1024);
      server.listen((req) async {
        if (req.uri.path == '/fast/index.m3u8') {
          req.response.headers.set('content-type', 'application/vnd.apple.mpegurl');
          req.response.write('#EXTM3U\n#EXTINF:5.0,\nseg0.ts\n#EXT-X-ENDLIST\n');
          await req.response.close();
        } else if (req.uri.path == '/fast/seg0.ts') {
          req.response.headers.set('content-type', 'video/mp2t');
          req.response.add(payload);
          await req.response.close();
        } else if (req.uri.path == '/broken.m3u8') {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
        } else {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
        }
      });

      final tester = StreamSpeedTester();
      final lines = [
        VideoSourceLine(
          videoId: 1,
          sourceName: '坏源',
          playFrom: 'm3u8',
          playUrlRaw: '正片\$http://127.0.0.1:${server.port}/broken.m3u8',
          updatedAt: 1,
        ),
        VideoSourceLine(
          videoId: 1,
          sourceName: '本地高速HLS',
          playFrom: 'm3u8',
          playUrlRaw: '正片\$http://127.0.0.1:${server.port}/fast/index.m3u8',
          updatedAt: 1,
        ),
      ];

      final sorted = await tester.testAndSortLines(lines);
      expect(sorted.first.sourceName, '本地高速HLS');
      expect(sorted.first.speedGrade, 'fast');
      expect(sorted.first.speedKbps, greaterThan(0));
      expect(sorted.last.sourceName, '坏源');
      expect(sorted.last.speedGrade, 'failed');
    });

    test('pickBestResumeLine automatically uses fastest tested line on resume', () {
      final history = const WatchHistoryEntry(
        videoId: 1,
        videoTitle: '测试剧集',
        sourceName: '旧慢源',
        episodeIndex: 0,
        episodeTitle: '第01集',
        playUrl: 'https://slow.example/1.m3u8',
        positionMs: 120000,
        durationMs: 2400000,
        watchedAt: 1,
      );

      final testedSources = [
        const VideoSourceLine(
          videoId: 1,
          sourceName: '旧慢源',
          playFrom: 'm3u8',
          playUrlRaw: r'第01集$https://slow.example/1.m3u8#第02集$https://slow.example/2.m3u8',
          speedLatencyMs: 2100,
          speedKbps: 260,
          speedGrade: 'slow',
          updatedAt: 1,
        ),
        const VideoSourceLine(
          videoId: 1,
          sourceName: '红牛资源',
          playFrom: 'hnm3u8',
          playUrlRaw: r'预告$https://fast.example/0.m3u8#第01集$https://fast.example/1.m3u8#第02集$https://fast.example/2.m3u8',
          speedLatencyMs: 362,
          speedKbps: 1536,
          speedGrade: 'fast',
          updatedAt: 1,
        ),
      ];

      final picked = StreamSpeedTester.pickBestResumeLine(
        sources: testedSources,
        history: history,
      );
      expect(picked, isNotNull);
      expect(picked!.sourceIndex, 1); // 自动选最快的红牛资源
      expect(picked.episodeIndex, 1); // 按剧集名精准对齐“第01集”而非预告
      expect(picked.episodeUrl, 'https://fast.example/1.m3u8');

      // 未测速时仍保留上次观看的来源
      final untestedSources = [
        const VideoSourceLine(
          videoId: 1,
          sourceName: '其他源',
          playFrom: 'm3u8',
          playUrlRaw: r'第01集$https://other.example/1.m3u8',
          updatedAt: 1,
        ),
        const VideoSourceLine(
          videoId: 1,
          sourceName: '旧慢源',
          playFrom: 'm3u8',
          playUrlRaw: r'第01集$https://slow.example/1.m3u8',
          updatedAt: 1,
        ),
      ];
      final fallback = StreamSpeedTester.pickBestResumeLine(
        sources: untestedSources,
        history: history,
      );
      expect(fallback!.sourceIndex, 1);
      expect(fallback.episodeUrl, 'https://slow.example/1.m3u8');
    });

    test('stopOnExpectedSpeed returns immediately once a fast stream meets threshold', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        final payload = List<int>.filled(64 * 1024, 0x47);
        server.listen((req) async {
          if (req.uri.path == '/fast.mp4') {
            req.response
              ..statusCode = 200
              ..headers.set('content-type', 'video/mp4')
              ..add(payload);
            await req.response.close();
          } else if (req.uri.path == '/slow.mp4') {
            await Future<void>.delayed(const Duration(seconds: 3));
            try {
              req.response
                ..statusCode = 200
                ..headers.set('content-type', 'video/mp4')
                ..add(payload);
              await req.response.close();
            } catch (_) {}
          } else {
            req.response.statusCode = 404;
            await req.response.close();
          }
        });

        final base = 'http://127.0.0.1:${server.port}';
        final lines = [
          VideoSourceLine(
            videoId: 1,
            sourceName: '极速源',
            playFrom: 'mp4',
            playUrlRaw: '正片\$$base/fast.mp4',
            updatedAt: 1,
          ),
          VideoSourceLine(
            videoId: 1,
            sourceName: '超慢源',
            playFrom: 'mp4',
            playUrlRaw: '正片\$$base/slow.mp4',
            updatedAt: 1,
          ),
        ];

        final sw = Stopwatch()..start();
        final sorted = await StreamSpeedTester().testAndSortLines(
          lines,
          concurrency: 2,
          stopOnExpectedSpeed: true,
        );
        sw.stop();

        expect(sorted.first.sourceName, '极速源');
        expect(StreamSpeedTester.lineMeetsExpectedSpeed(sorted.first), isTrue);
        // 命中达标快源后立即取消慢源探测，不应等待 3 秒慢源
        expect(sw.elapsedMilliseconds, lessThan(2000));
      }, _RealHttpOverrides());
    });

    test('sortLinesBySpeed preserves arrival order among untested lines', () {
      const lines = [
        VideoSourceLine(
          videoId: 1,
          sourceName: '最先返回源',
          playFrom: 'm3u8',
          playUrlRaw: r'正片$https://a.example/1.m3u8',
          updatedAt: 1,
        ),
        VideoSourceLine(
          videoId: 1,
          sourceName: '其次返回源',
          playFrom: 'm3u8',
          playUrlRaw: r'正片$https://b.example/1.m3u8',
          updatedAt: 1,
        ),
        VideoSourceLine(
          videoId: 1,
          sourceName: '最后返回源',
          playFrom: 'm3u8',
          playUrlRaw: r'正片$https://c.example/1.m3u8',
          updatedAt: 1,
        ),
      ];
      final sorted = StreamSpeedTester.sortLinesBySpeed(lines);
      expect(
        sorted.map((e) => e.sourceName).toList(),
        ['最先返回源', '其次返回源', '最后返回源'],
      );
    });
  });
}
