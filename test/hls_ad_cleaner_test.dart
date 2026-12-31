import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:your_cinema/data/models/community_models.dart';
import 'package:your_cinema/services/hls_ad_cleaner.dart';
import 'package:your_cinema/services/local_media_server.dart';
import 'package:your_cinema/ui/widgets/danmaku_overlay.dart';
import 'package:your_cinema/ui/widgets/danmaku_settings_panel.dart';

class _RealHttpOverrides extends HttpOverrides {}

String _buildRepeatedAdM3u8() {
  final sb = StringBuffer()
    ..writeln('#EXTM3U')
    ..writeln('#EXT-X-VERSION:3')
    ..writeln('#EXT-X-TARGETDURATION:5')
    ..writeln('#EXT-X-MEDIA-SEQUENCE:0');

  void addMain(int start, int end) {
    for (var i = start; i <= end; i++) {
      sb
        ..writeln('#EXTINF:4.000,')
        ..writeln('0589980e288${i.toString().padLeft(6, '0')}.ts');
    }
  }

  void addAd() {
    sb.writeln('#EXT-X-DISCONTINUITY');
    for (var i = 0; i < 7; i++) {
      sb
        ..writeln('#EXTINF:3.686,')
        ..writeln(
          '/20261224/gLe77TjI_lz/1500kb/hls/254be312024${i.toString().padLeft(6, '0')}.ts',
        );
    }
    sb.writeln('#EXT-X-DISCONTINUITY');
  }

  addMain(0, 73); // 74 segs = 296s
  addAd(); // 7 segs = 25.802s
  addMain(74, 273); // 200 segs = 800s
  addAd(); // 7 segs = 25.802s
  addMain(274, 499); // 226 segs = 904s
  addAd(); // 7 segs = 25.802s
  addMain(500, 699); // 200 segs = 800s
  sb.writeln('#EXT-X-ENDLIST');
  return sb.toString();
}

void main() {
  group('HlsAdCleaner', () {
    final baseUri = Uri.parse(
      'https://v.cdnlz.com/20261224/main_movie/2000k/hls/mixed.m3u8',
    );

    test('精准剔除量子资源型 3 段重复插播广告并保留全部正片绝对切片 URL', () {
      final raw = _buildRepeatedAdM3u8();
      final res = HlsAdCleaner.cleanMediaPlaylist(raw, baseUri);

      expect(res.hadAds, isTrue);
      expect(res.removedAdCount, 3);
      expect(res.keptSegmentUrls.length, 700);
      expect(res.totalRemovedSeconds, inInclusiveRange(76, 78));
      expect(res.cleanedM3u8.contains('254be312024'), isFalse);
      expect(res.cleanedM3u8.contains('#EXT-X-DISCONTINUITY'), isFalse);
      expect(
        res.keptSegmentUrls.first,
        'https://v.cdnlz.com/20261224/main_movie/2000k/hls/0589980e288000000.ts',
      );
      expect(
        res.keptSegmentUrls.last,
        'https://v.cdnlz.com/20261224/main_movie/2000k/hls/0589980e288000699.ts',
      );
    });

    test('单块片单及末尾孤立 EXT-X-DISCONTINUITY 不误杀', () {
      final sb = StringBuffer()
        ..writeln('#EXTM3U')
        ..writeln('#EXT-X-VERSION:3')
        ..writeln('#EXT-X-TARGETDURATION:6')
        ..writeln('#EXT-X-MEDIA-SEQUENCE:0');
      for (var i = 0; i < 60; i++) {
        sb
          ..writeln('#EXTINF:5.000,')
          ..writeln('seg_${i.toString().padLeft(4, '0')}.ts');
      }
      sb
        ..writeln('#EXT-X-DISCONTINUITY')
        ..writeln('#EXT-X-ENDLIST');

      final res = HlsAdCleaner.cleanMediaPlaylist(sb.toString(), baseUri);
      expect(res.hadAds, isFalse);
      expect(res.keptSegmentUrls.length, 60);
    });

    test('同目录旋转广告与片头贴片广告均可识别，且不误伤正常片头曲', () {
      final sb = StringBuffer()
        ..writeln('#EXTM3U')
        ..writeln('#EXT-X-VERSION:3')
        ..writeln('#EXT-X-TARGETDURATION:5')
        ..writeln('#EXT-X-MEDIA-SEQUENCE:0');
      // 16s 片头异源广告
      for (var i = 0; i < 4; i++) {
        sb
          ..writeln('#EXTINF:4.000,')
          ..writeln('/ads/pre_$i.ts');
      }
      sb.writeln('#EXT-X-DISCONTINUITY');
      for (var i = 0; i < 60; i++) {
        sb
          ..writeln('#EXTINF:4.000,')
          ..writeln('movie_${i.toString().padLeft(4, '0')}.ts');
      }
      // 同目录夹心单次广告（前后序号 0059 -> 0060 衔接）
      sb.writeln('#EXT-X-DISCONTINUITY');
      for (var i = 0; i < 5; i++) {
        sb
          ..writeln('#EXTINF:4.000,')
          ..writeln('spot_x9_$i.ts');
      }
      sb.writeln('#EXT-X-DISCONTINUITY');
      for (var i = 60; i < 200; i++) {
        sb
          ..writeln('#EXTINF:4.000,')
          ..writeln('movie_${i.toString().padLeft(4, '0')}.ts');
      }
      sb.writeln('#EXT-X-ENDLIST');

      final res = HlsAdCleaner.cleanMediaPlaylist(sb.toString(), baseUri);
      expect(res.hadAds, isTrue);
      expect(res.removedAdCount, 2);
      expect(res.keptSegmentUrls.length, 200);
      expect(res.cleanedM3u8.contains('spot_x9_'), isFalse);
      expect(res.cleanedM3u8.contains('/ads/pre_'), isFalse);
    });

    test('跨无加密广告块剔除后正确保留正片 AES-128 密钥并固化原始隐式 IV', () {
      final sb = StringBuffer()
        ..writeln('#EXTM3U')
        ..writeln('#EXT-X-VERSION:3')
        ..writeln('#EXT-X-TARGETDURATION:5')
        ..writeln('#EXT-X-MEDIA-SEQUENCE:0')
        ..writeln('#EXT-X-KEY:METHOD=AES-128,URI="enc.key"');
      for (var i = 0; i < 40; i++) {
        sb
          ..writeln('#EXTINF:4.000,')
          ..writeln('ep_${i.toString().padLeft(4, '0')}.ts');
      }
      // 插入 4 片未加密广告
      sb
        ..writeln('#EXT-X-DISCONTINUITY')
        ..writeln('#EXT-X-KEY:METHOD=NONE');
      for (var i = 0; i < 4; i++) {
        sb
          ..writeln('#EXTINF:4.000,')
          ..writeln('/ad_spot/a_$i.ts');
      }
      // 正片恢复加密（原始序号从 44 开始）
      sb
        ..writeln('#EXT-X-DISCONTINUITY')
        ..writeln('#EXT-X-KEY:METHOD=AES-128,URI="enc.key"');
      for (var i = 40; i < 100; i++) {
        sb
          ..writeln('#EXTINF:4.000,')
          ..writeln('ep_${i.toString().padLeft(4, '0')}.ts');
      }
      sb.writeln('#EXT-X-ENDLIST');

      final res = HlsAdCleaner.cleanMediaPlaylist(sb.toString(), baseUri);
      expect(res.hadAds, isTrue);
      expect(res.removedAdCount, 1);
      expect(res.keptSegmentUrls.length, 100);
      expect(res.cleanedM3u8.contains('METHOD=NONE'), isFalse);
      expect(
        res.cleanedM3u8.contains(
          'URI="https://v.cdnlz.com/20261224/main_movie/2000k/hls/enc.key"',
        ),
        isTrue,
      );
      // 原始 index=44 (0x2c) 对应的隐式 IV 应被显式固化，避免解密错位
      expect(
        res.cleanedM3u8.contains(
          'IV=0x0000000000000000000000000000002c',
        ),
        isTrue,
      );
    });

    test('时间轴双向映射（raw <-> clean）跨多段广告精确补偿', () {
      const ads = [
        HlsAdInterval(startMs: 300000, endMs: 325000, segmentCount: 7),
        HlsAdInterval(startMs: 1200000, endMs: 1230000, segmentCount: 8),
      ];

      // 广告 1 之前
      final before1 = HlsAdCleaner.mapRawPositionToCleanMs(100000, ads);
      expect(before1.inAdInterval, isFalse);
      expect(before1.cleanMs, 100000);

      // 广告 1 期间：冻结在 300000ms 并标记 inAdInterval
      final inside1 = HlsAdCleaner.mapRawPositionToCleanMs(312000, ads);
      expect(inside1.inAdInterval, isTrue);
      expect(inside1.cleanMs, 300000);

      // 广告 1 之后：自动扣除 25s
      final after1 = HlsAdCleaner.mapRawPositionToCleanMs(400000, ads);
      expect(after1.inAdInterval, isFalse);
      expect(after1.cleanMs, 375000);

      // 广告 2 之后：累计扣除 25s + 30s = 55s
      final after2 = HlsAdCleaner.mapRawPositionToCleanMs(1500000, ads);
      expect(after2.inAdInterval, isFalse);
      expect(after2.cleanMs, 1445000);

      // 反向映射回到含广告原始流位置
      expect(HlsAdCleaner.mapCleanPositionToRawMs(1445000, ads), 1500000);
      expect(HlsAdCleaner.mapCleanPositionToRawMs(375000, ads), 400000);
    });

    test('LocalMediaServer 可注册并通过本机回环 HTTP 返回纯净 m3u8', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final server = LocalMediaServer.instance;
        const sample =
            '#EXTM3U\n#EXTINF:4.0,\nhttps://example.com/a.ts\n#EXT-X-ENDLIST\n';
        final url = await server.registerVirtualPlaylist(sample);
        expect(url.startsWith('http://127.0.0.1:'), isTrue);
        expect(url.endsWith('.m3u8'), isTrue);

        final client = HttpClient();
        try {
          final req = await client.getUrl(Uri.parse(url));
          final resp = await req.close();
          expect(resp.statusCode, HttpStatus.ok);
          final body =
              await resp.transform(const SystemEncoding().decoder).join();
          expect(body, sample);
        } finally {
          client.close(force: true);
          await server.stop();
        }
      }, _RealHttpOverrides());
    });
  });

  group('DanmakuSettingsPanel 时间校准与去广告开关', () {
    testWidgets('点击提前/推迟/重置按钮实时回调偏移秒数', (tester) async {
      var offset = 0;
      var autoSkip = true;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (_, setState) => DanmakuSettingsPanel(
                settings: const DanmakuSettings(),
                bundle: const DanmakuBundle(
                  cacheKey: 'k',
                  items: [],
                  sourceCounts: {'B站': 500},
                  updatedAt: 0,
                ),
                loading: false,
                offsetSeconds: offset,
                onOffsetChanged: (v) => setState(() => offset = v),
                autoSkipAds: autoSkip,
                onAutoSkipAdsChanged: (v) => setState(() => autoSkip = v),
                showAdSkipOption: true,
                hlsCleanResult: HlsCleanResult(
                  cleanedM3u8: '',
                  keptSegmentUrls: const [],
                  removedAdIntervals: const [
                    HlsAdInterval(startMs: 1000, endMs: 26000, segmentCount: 6),
                  ],
                  totalOriginalMs: 600000,
                  totalCleanedMs: 575000,
                  mediaBaseUri: Uri.parse('https://example.com/a.m3u8'),
                ),
                onChanged: (_) {},
                onRefresh: () {},
              ),
            ),
          ),
        ),
      );

      expect(find.text('已同步'), findsOneWidget);
      expect(find.text('已过滤 1 段共 25s'), findsOneWidget);

      await tester.tap(find.text('推迟5s'));
      await tester.pumpAndSettle();
      expect(offset, 5);
      expect(find.text('推迟 5s'), findsOneWidget);

      await tester.tap(find.text('提前1s'));
      await tester.pumpAndSettle();
      expect(offset, 4);

      await tester.tap(find.text('重置'));
      await tester.pumpAndSettle();
      expect(offset, 0);
      expect(find.text('已同步'), findsOneWidget);
    });
  });
}
