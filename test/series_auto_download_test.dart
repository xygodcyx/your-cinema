import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:your_cinema/core/platform/native_bridge.dart';
import 'package:your_cinema/data/models/media_models.dart';
import 'package:your_cinema/data/models/source_models.dart';
import 'package:your_cinema/data/models/video_models.dart';
import 'package:your_cinema/services/maccms_client.dart';
import 'package:your_cinema/services/series_auto_download_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SeriesAutoDownloadRule 连载识别与新集检测', () {
    test('准确区分连载中剧集、已完结剧集与单部电影', () {
      expect(
        SeriesAutoDownloadRule.isOngoingSeries(
          remarks: '更新至第2集',
          typeName: '奇幻 冒险',
          episodeCount: 2,
        ),
        isTrue,
      );
      expect(
        SeriesAutoDownloadRule.isOngoingSeries(
          remarks: '连载中',
          typeName: '国产剧',
          episodeCount: 1,
        ),
        isTrue,
      );
      expect(
        SeriesAutoDownloadRule.isOngoingSeries(
          remarks: '第12集',
          typeName: '日韩动漫',
          episodeCount: 12,
        ),
        isTrue,
      );

      // 已完结剧集与普通电影不显示追更
      expect(
        SeriesAutoDownloadRule.isOngoingSeries(
          remarks: '全24集',
          typeName: '国产剧',
          episodeCount: 24,
        ),
        isFalse,
      );
      expect(
        SeriesAutoDownloadRule.isOngoingSeries(
          remarks: '已完结',
          typeName: '美剧',
          episodeCount: 10,
        ),
        isFalse,
      );
      expect(
        SeriesAutoDownloadRule.isOngoingSeries(
          remarks: 'HD中字',
          typeName: '动作片',
          episodeCount: 1,
        ),
        isFalse,
      );
      expect(
        SeriesAutoDownloadRule.isCompletedRemarks('全8集'),
        isTrue,
      );
      expect(
        SeriesAutoDownloadRule.isCompletedRemarks('更新至第8集'),
        isFalse,
      );
    });

    test('仅检出真正新增的最新集，兼容前导零改名与日期期号', () {
      expect(
        SeriesAutoDownloadRule.normalizeEpisodeIdentity('第02集'),
        SeriesAutoDownloadRule.normalizeEpisodeIdentity('第2集'),
      );
      expect(
        SeriesAutoDownloadRule.normalizeEpisodeIdentity('20261231期'),
        '20261231期',
      );

      const latest = [
        EpisodeItem(title: '第01集', url: 'https://a/1.m3u8', index: 0),
        EpisodeItem(title: '第02集', url: 'https://a/2.m3u8', index: 1),
        EpisodeItem(title: '第03集', url: 'https://a/3.m3u8', index: 2),
        EpisodeItem(title: '第04集', url: 'https://a/4.m3u8', index: 3),
      ];
      final detected = SeriesAutoDownloadRule.detectNewEpisodes(
        latestEpisodes: latest,
        knownTitles: const ['第1集', '第2集'],
        lastEpisodeCount: 2,
      );
      expect(detected.map((e) => e.title).toList(), ['第03集', '第04集']);

      // 无新集时返回空
      final none = SeriesAutoDownloadRule.detectNewEpisodes(
        latestEpisodes: latest.sublist(0, 2),
        knownTitles: const ['第1集', '第2集'],
        lastEpisodeCount: 2,
      );
      expect(none, isEmpty);

      // 综艺按日期期号新增
      const variety = [
        EpisodeItem(title: '20261224期', url: 'https://a/v1.m3u8', index: 0),
        EpisodeItem(title: '20261231期', url: 'https://a/v2.m3u8', index: 1),
      ];
      final varietyNew = SeriesAutoDownloadRule.detectNewEpisodes(
        latestEpisodes: variety,
        knownTitles: const ['20261224期'],
        lastEpisodeCount: 1,
      );
      expect(varietyNew.map((e) => e.title).toList(), ['20261231期']);
    });

    test('SQLite 序列化 roundtrip 与通知文案格式正确', () {
      const rule = SeriesAutoDownloadRule(
        id: 7,
        groupKey: 'harrypotter',
        videoId: 42,
        videoTitle: '哈利·波特与魔法石',
        sourceName: '暴风资源',
        playFrom: 'bfzym3u8',
        sourceApiUrl: 'https://bfzyapi.com/api.php/provide/vod',
        remoteVodId: '9981',
        lastEpisodeCount: 2,
        lastEpisodeTitle: '第2集',
        knownEpisodeTitles: ['第1集', '第2集'],
        remarks: '更新至第2集',
        enabled: true,
        completed: false,
        lastCheckedAt: 1000,
        lastUpdatedAt: 2000,
        createdAt: 500,
      );

      final restored = SeriesAutoDownloadRule.fromMap(rule.toMap());
      expect(restored.groupKey, 'harrypotter');
      expect(restored.remoteVodId, '9981');
      expect(restored.knownEpisodeTitles, ['第1集', '第2集']);
      expect(restored.enabled, isTrue);
      expect(restored.completed, isFalse);

      const singleNotice = SeriesUpdateNotice(
        groupKey: 'harrypotter',
        videoTitle: '哈利·波特与魔法石',
        newEpisodeTitles: ['第3集'],
      );
      expect(singleNotice.message, '哈利·波特与魔法石 更新 第3集，已开始自动下载');

      const multiNotice = SeriesUpdateNotice(
        groupKey: 'harrypotter',
        videoTitle: '哈利·波特与魔法石',
        newEpisodeTitles: ['第3集', '第4集'],
      );
      expect(multiNotice.message, '哈利·波特与魔法石 新增 2 集（至 第4集），已开始自动下载');

      // 待上线单部电影（无真实集名时）文案不暴露源站代号
      const movieOnlineNotice = SeriesUpdateNotice(
        groupKey: 'linchong2026',
        videoTitle: '林冲：风雪山神庙',
        newEpisodeTitles: ['HD中字'],
      );
      expect(movieOnlineNotice.message, '林冲：风雪山神庙 已上线，已开始自动下载');
    });
  });

  group('MacCmsClient ids 精确查单与原生通知桥接', () {
    test('buildRequestUri 支持按 remoteVodId 精确拉取单条详情', () {
      const src = CollectSource(
        name: '暴风资源',
        apiUrl: 'https://bfzyapi.com/api.php/provide/vod',
        createdAt: 0,
      );
      final uri = MacCmsClient.buildRequestUri(src, ids: '9981');
      expect(uri.queryParameters['ac'], 'detail');
      expect(uri.queryParameters['ids'], '9981');
    });

    test('NativeBridge 正确通过 MethodChannel 请求通知权限、发送通知并自动去重', () async {
      const channel = MethodChannel('com.xygodcyx.your_cinema/native');
      final calls = <MethodCall>[];
      NativeBridge.clearNotificationDedupCache();

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'requestNotificationPermission') return true;
        if (call.method == 'showNotification') return true;
        return null;
      });
      addTearDown(() {
        NativeBridge.clearNotificationDedupCache();
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      expect(await NativeBridge.requestNotificationPermission(), isTrue);
      expect(
        await NativeBridge.showLocalNotification(
          id: 1001,
          title: '哈利·波特与魔法石 更新了',
          body: '第3集 已开始自动下载',
        ),
        isTrue,
      );
      // 同一通知在冷却窗口内重复发送应被拦截去重
      expect(
        await NativeBridge.showLocalNotification(
          id: 1001,
          title: '哈利·波特与魔法石 更新了',
          body: '第3集 已开始自动下载',
        ),
        isFalse,
      );

      expect(calls.length, 2);
      expect(calls[0].method, 'requestNotificationPermission');
      expect(calls[1].method, 'showNotification');
      expect((calls[1].arguments as Map)['title'], '哈利·波特与魔法石 更新了');
      expect((calls[1].arguments as Map)['body'], '第3集 已开始自动下载');

      // 追更通知签名应忽略集数前导零和顺序差异
      expect(
        SeriesAutoDownloadService.buildNotificationSignature(
          'harrypotter',
          ['第03集', '第04集'],
        ),
        SeriesAutoDownloadService.buildNotificationSignature(
          'harrypotter',
          ['第4集', '第3集'],
        ),
      );
    });
  });
}
