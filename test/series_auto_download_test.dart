import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:your_cinema/core/platform/native_bridge.dart';
import 'package:your_cinema/data/models/media_models.dart';
import 'package:your_cinema/data/models/source_models.dart';
import 'package:your_cinema/data/models/video_models.dart';
import 'package:your_cinema/services/download_manager.dart';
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

    test('准确识别仅预告片条目，不误伤带剧情副标题的正片集', () {
      expect(SeriesAutoDownloadRule.isTrailerEpisodeTitle('预告'), isTrue);
      expect(SeriesAutoDownloadRule.isTrailerEpisodeTitle('预告片'), isTrue);
      expect(SeriesAutoDownloadRule.isTrailerEpisodeTitle('先导预告'), isTrue);
      expect(SeriesAutoDownloadRule.isTrailerEpisodeTitle('终极预告'), isTrue);
      expect(SeriesAutoDownloadRule.isTrailerEpisodeTitle('TC预告'), isTrue);
      expect(SeriesAutoDownloadRule.isTrailerEpisodeTitle('HD预告'), isTrue);
      expect(SeriesAutoDownloadRule.isTrailerEpisodeTitle('第01集预告'), isTrue);
      expect(SeriesAutoDownloadRule.isTrailerEpisodeTitle('第3集 抢先预告'), isTrue);
      expect(SeriesAutoDownloadRule.isTrailerEpisodeTitle('先导片'), isTrue);
      expect(SeriesAutoDownloadRule.isTrailerEpisodeTitle('花絮'), isTrue);
      expect(SeriesAutoDownloadRule.isTrailerEpisodeTitle('PV1'), isTrue);
      expect(
        SeriesAutoDownloadRule.isTrailerEpisodeTitle('Official Trailer'),
        isTrue,
      );

      expect(SeriesAutoDownloadRule.isTrailerEpisodeTitle('第01集'), isFalse);
      expect(
        SeriesAutoDownloadRule.isTrailerEpisodeTitle('第01集 命运的预告'),
        isFalse,
      );
      expect(SeriesAutoDownloadRule.isTrailerEpisodeTitle('正片'), isFalse);
      expect(SeriesAutoDownloadRule.isTrailerEpisodeTitle('HD中字'), isFalse);
      expect(SeriesAutoDownloadRule.isTrailerEpisodeTitle('20261231期'), isFalse);
      expect(SeriesAutoDownloadRule.isTrailerEpisodeTitle('番外'), isFalse);

      expect(
        SeriesAutoDownloadRule.isTrailerOnlyEpisodes(
          const [
            EpisodeItem(title: '先导预告', url: 'https://a/p1.m3u8', index: 0),
            EpisodeItem(title: '终极预告', url: 'https://a/p2.m3u8', index: 1),
          ],
        ),
        isTrue,
      );
      // 单条未命名播放链接但备注为预告片时，同样识别为仅预告片
      expect(
        SeriesAutoDownloadRule.isTrailerOnlyEpisodes(
          const [
            EpisodeItem(title: '第1集', url: 'https://a/p1.m3u8', index: 0),
          ],
          remarks: '预告片',
        ),
        isTrue,
      );
      expect(
        SeriesAutoDownloadRule.isTrailerOnlyEpisodes(
          const [
            EpisodeItem(title: '预告', url: 'https://a/p0.m3u8', index: 0),
            EpisodeItem(title: '第01集', url: 'https://a/1.m3u8', index: 1),
          ],
          remarks: '更新至第1集',
        ),
        isFalse,
      );
    });

    test('detectNewEpisodes 过滤预告片，并支持从仅预告片过渡到正片上线', () {
      // 仅预告片过渡到单部电影正片（即便都在索引 0 也能检出）
      final movieReleased = SeriesAutoDownloadRule.detectNewEpisodes(
        latestEpisodes: const [
          EpisodeItem(title: 'HD中字', url: 'https://a/hd.m3u8', index: 0),
        ],
        knownTitles: const ['预告片'],
        lastEpisodeCount: 1,
      );
      expect(movieReleased.map((e) => e.title).toList(), ['HD中字']);

      // 连续更新预告片不触发正片自动下载
      final moreTrailers = SeriesAutoDownloadRule.detectNewEpisodes(
        latestEpisodes: const [
          EpisodeItem(title: '先导预告', url: 'https://a/p1.m3u8', index: 0),
          EpisodeItem(title: '终极预告', url: 'https://a/p2.m3u8', index: 1),
        ],
        knownTitles: const ['先导预告'],
        lastEpisodeCount: 1,
      );
      expect(moreTrailers, isEmpty);

      // 连载剧先前记录了「第03集预告」，后续正式「第03集」上线时仍能检出且跳过「第04集预告」
      final seriesNext = SeriesAutoDownloadRule.detectNewEpisodes(
        latestEpisodes: const [
          EpisodeItem(title: '第01集', url: 'https://a/1.m3u8', index: 0),
          EpisodeItem(title: '第02集', url: 'https://a/2.m3u8', index: 1),
          EpisodeItem(title: '第03集', url: 'https://a/3.m3u8', index: 2),
          EpisodeItem(title: '第04集预告', url: 'https://a/p4.m3u8', index: 3),
        ],
        knownTitles: const ['第01集', '第02集', '第03集预告'],
        lastEpisodeCount: 3,
      );
      expect(seriesNext.map((e) => e.title).toList(), ['第03集']);
    });

    test('FollowingLabelState 完整覆盖待上映、待上线、追片中、已上线、已完结与已暂停标签', () {
      // 1. 仅有预告片（即便旧库误标 completed=true，也自愈显示待上映）
      const trailerRule = SeriesAutoDownloadRule(
        groupKey: 'dune3',
        videoTitle: '沙丘3',
        sourceName: '暴风资源',
        lastEpisodeCount: 1,
        lastEpisodeTitle: '预告片',
        knownEpisodeTitles: ['预告片'],
        remarks: '预告',
        enabled: true,
        completed: true,
        createdAt: 1,
      );
      final trailerLabel = FollowingLabelState.fromRule(trailerRule);
      expect(trailerLabel.statusLabel, '待上映');
      expect(trailerLabel.tone, FollowingLabelTone.pending);
      expect(trailerLabel.isActive, isTrue);
      expect(trailerLabel.metaText, '仅预告片  暴风资源');

      // 2. 暂停中的待上映影片
      final pausedTrailer = FollowingLabelState.fromRule(
        trailerRule.copyWith(enabled: false),
      );
      expect(pausedTrailer.statusLabel, '已暂停');
      expect(pausedTrailer.tone, FollowingLabelTone.neutral);
      expect(pausedTrailer.metaText, '待上映  仅预告片  暴风资源');

      // 3. 暂无任何片源
      const pendingRule = SeriesAutoDownloadRule(
        groupKey: 'pending_movie',
        videoTitle: '未定档新片',
        sourceName: '',
        remarks: '待上线',
        enabled: true,
        completed: false,
        createdAt: 1,
      );
      final pendingLabel = FollowingLabelState.fromRule(pendingRule);
      expect(pendingLabel.statusLabel, '待上线');
      expect(pendingLabel.tone, FollowingLabelTone.pending);
      expect(pendingLabel.metaText, '等待片源');

      // 4. 连载追片中（末尾含下集预告时，最新集跳过预告显示真实正片集）
      const ongoingRule = SeriesAutoDownloadRule(
        groupKey: 'ongoing_tv',
        videoTitle: '庆余年',
        sourceName: '量子资源',
        lastEpisodeCount: 12,
        lastEpisodeTitle: '第13集预告',
        knownEpisodeTitles: ['第11集', '第12集', '第13集预告'],
        remarks: '更新至第12集',
        enabled: true,
        completed: false,
        createdAt: 1,
      );
      final ongoingLabel = FollowingLabelState.fromRule(
        ongoingRule,
        downloadGroup: DownloadVideoGroup(
          groupKey: 'ongoing_tv',
          videoId: 10,
          videoTitle: '庆余年',
          coverUrl: '',
          sourceName: '量子资源',
          tasks: const [
            DownloadTask(
              taskKey: 't1',
              videoTitle: '庆余年',
              episodeTitle: '第11集',
              sourceName: '量子资源',
              sourceUrl: 'https://a/11.m3u8',
              mediaFormat: 'hls',
              localPath: '/tmp/11.m3u8',
              status: DownloadStatus.completed,
              progress: 1.0,
              createdAt: 1,
              updatedAt: 1,
            ),
            DownloadTask(
              taskKey: 't2',
              videoTitle: '庆余年',
              episodeTitle: '第12集',
              sourceName: '量子资源',
              sourceUrl: 'https://a/12.m3u8',
              mediaFormat: 'hls',
              localPath: '/tmp/12.m3u8',
              status: DownloadStatus.downloading,
              progress: 0.4,
              createdAt: 2,
              updatedAt: 2,
            ),
          ],
        ),
      );
      expect(ongoingLabel.statusLabel, '追片中');
      expect(ongoingLabel.tone, FollowingLabelTone.active);
      expect(ongoingLabel.metaText, '最新 第12集  量子资源  下载中 1/2 集');

      // 5. 单部电影正片已上线（不暴露 HD中字 源站代号，显示已上线 + 已下载）
      const movieDoneRule = SeriesAutoDownloadRule(
        groupKey: 'linchong',
        videoTitle: '林冲：风雪山神庙',
        sourceName: '暴风资源',
        lastEpisodeCount: 1,
        lastEpisodeTitle: 'HD中字',
        knownEpisodeTitles: ['HD中字'],
        remarks: 'HD中字',
        enabled: true,
        completed: true,
        createdAt: 1,
      );
      final movieDoneLabel = FollowingLabelState.fromRule(
        movieDoneRule,
        downloadGroup: DownloadVideoGroup(
          groupKey: 'linchong',
          videoId: 11,
          videoTitle: '林冲：风雪山神庙',
          coverUrl: '',
          sourceName: '暴风资源',
          tasks: const [
            DownloadTask(
              taskKey: 'm1',
              videoTitle: '林冲：风雪山神庙',
              episodeTitle: 'HD中字',
              sourceName: '暴风资源',
              sourceUrl: 'https://a/m.m3u8',
              mediaFormat: 'hls',
              localPath: '/tmp/m.m3u8',
              status: DownloadStatus.completed,
              progress: 1.0,
              createdAt: 1,
              updatedAt: 1,
            ),
          ],
        ),
      );
      expect(movieDoneLabel.statusLabel, '已上线');
      expect(movieDoneLabel.tone, FollowingLabelTone.neutral);
      expect(movieDoneLabel.metaText, '暴风资源  已下载');
      expect(movieDoneLabel.metaText.contains('HD中字'), isFalse);

      // 6. 多集剧集已完结
      const seriesDoneRule = SeriesAutoDownloadRule(
        groupKey: 'fanhua',
        videoTitle: '繁花',
        sourceName: '极速资源',
        lastEpisodeCount: 30,
        lastEpisodeTitle: '第30集',
        knownEpisodeTitles: ['第29集', '第30集'],
        remarks: '全30集',
        enabled: true,
        completed: true,
        createdAt: 1,
      );
      final seriesDoneLabel = FollowingLabelState.fromRule(seriesDoneRule);
      expect(seriesDoneLabel.statusLabel, '已完结');
      expect(seriesDoneLabel.metaText, '全30集  极速资源');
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
