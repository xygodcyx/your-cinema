import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:your_cinema/data/models/community_models.dart';
import 'package:your_cinema/data/models/video_models.dart';
import 'package:your_cinema/services/community_comment_service.dart';
import 'package:your_cinema/services/danmaku_service.dart';
import 'package:your_cinema/services/download_manager.dart';
import 'package:your_cinema/ui/widgets/danmaku_overlay.dart';
import 'package:your_cinema/ui/widgets/danmaku_settings_panel.dart';
import 'package:your_cinema/ui/widgets/episode_picker_section.dart';
import 'package:your_cinema/ui/widgets/skeleton.dart';

void main() {
  group('Danmaku compressed codec & 4-platform parsers', () {
    test('encodes and decodes compressed danmaku bundle losslessly', () {
      const items = [
        DanmakuItem(
          timeMs: 12500,
          text: '高能预警！',
          mode: DanmakuMode.top,
          colorValue: 0xFFFF6600,
          source: 'B站',
        ),
        DanmakuItem(
          timeMs: 45200,
          text: '二刷打卡',
          mode: DanmakuMode.scroll,
          colorValue: 0xFFFFFFFF,
          source: '爱奇艺',
        ),
      ];
      final bytes = DanmakuItem.encodeCompressed(items);
      final decoded = DanmakuItem.decodeCompressed(bytes);
      expect(decoded.length, 2);
      expect(decoded[0].timeMs, 12500);
      expect(decoded[0].mode, DanmakuMode.top);
      expect(decoded[0].colorValue, 0xFFFF6600);
      expect(decoded[0].source, 'B站');
      expect(decoded[0].text, '高能预警！');
      expect(decoded[1].source, '爱奇艺');
    });

    test('parses Bilibili, iQIYI, Tencent, and MangoTV danmaku and merges cleanly', () {
      const biliXml = '''
<i><d p="12.5,5,25,16777215,1700000000,0,abc,1">高能来了</d>
<d p="30.0,1,25,16711680,1700000001,0,def,2">名场面</d></i>''';
      const iqiyiXml = '''
<danmu><data><entry><list>
<bulletInfo><content>高能来了</content><showTime>13.0</showTime><color>ffffff</color></bulletInfo>
<bulletInfo><content>爱奇艺观众打卡</content><showTime>20.0</showTime><color>00ffcc</color></bulletInfo>
</list></entry></data></danmu>''';
      final qqJson = {
        'barrage_list': [
          {
            'time_offset': '15000',
            'content': '腾讯弹幕护体',
            'content_style': '{"color":"ffaa00"}',
          },
        ],
      };
      final mgtvJson = {
        'data': {
          'items': [
            {'time': 5000, 'content': '芒果前排'},
          ],
        },
      };

      final bili = DanmakuService.parseBilibiliXml(biliXml);
      final iqiyi = DanmakuService.parseIqiyiBulletXml(iqiyiXml);
      final qq = DanmakuService.parseTencentSegmentJson(qqJson);
      final mgtv = DanmakuService.parseMangoMinuteJson(mgtvJson);

      expect(bili.length, 2);
      expect(iqiyi.length, 2);
      expect(qq.length, 1);
      expect(mgtv.length, 1);

      final merged = DanmakuService.mergeAndDeduplicate([bili, iqiyi, qq, mgtv]);
      // “高能来了”在 12.5s 与 13.0s 同属 2.5s 桶内应去重为 1 条
      expect(merged.items.length, 5);
      expect(
        merged.items.map((e) => e.timeMs).toList(),
        equals([5000, 12500, 15000, 20000, 30000]),
      );
      expect(merged.sourceCounts.keys, containsAll(['B站', '爱奇艺', '腾讯', '芒果']));
    });
  });

  group('Public community comments parsing & merging', () {
    test('parses Douban interests and Bilibili short reviews', () {
      final douban = CommunityCommentService.parseDoubanInterests(
        {
          'interests': [
            {
              'comment': '恐惧让你沦为囚犯，希望让你重获自由。',
              'vote_count': 26617,
              'create_time': '2008-02-27 21:43:23',
              'rating': {'value': 5},
              'user': {'name': '如小果', 'avatar': 'https://img.example/a.jpg'},
            },
          ],
        },
        videoKey: '肖申克的救赎',
        nowMs: 1,
      );
      final bili = CommunityCommentService.parseBilibiliShortReviews(
        {
          'data': {
            'list': [
              {
                'content': '神作百看不厌',
                'score': 10,
                'ctime': 1700000000,
                'stat': {'likes': 880},
                'author': {'uname': '影迷甲', 'avatar': ''},
              },
            ],
          },
        },
        videoKey: '肖申克的救赎',
        nowMs: 1,
      );

      expect(douban.length, 1);
      expect(douban.first.ratingStars, 5);
      expect(douban.first.createdText, '2008-02-27');
      expect(bili.length, 1);
      expect(bili.first.ratingStars, 5);

      final merged = CommunityCommentService.mergeComments(douban, bili);
      expect(merged.length, 2);
      expect(merged.map((e) => e.source), equals(['豆瓣', 'B站']));
    });
  });

  group('EpisodePickerSection ordering & title parsing', () {
    test('orders indices ascending or descending and resolves episode subtitle', () {
      expect(EpisodePickerSection.orderedIndices(4, descending: false), [0, 1, 2, 3]);
      expect(EpisodePickerSection.orderedIndices(4, descending: true), [3, 2, 1, 0]);

      final inline = EpisodePickerSection.parseEpisodeLabelAndName(
        const EpisodeItem(index: 0, title: '第01集 命运的起点', url: 'https://a/1.m3u8'),
        0,
        const {},
      );
      expect(inline.label, '第01集');
      expect(inline.subtitle, '命运的起点');

      final external = EpisodePickerSection.parseEpisodeLabelAndName(
        const EpisodeItem(index: 1, title: '第02集', url: 'https://a/2.m3u8'),
        1,
        const {2: '风起云涌'},
      );
      expect(external.label, '第02集');
      expect(external.subtitle, '风起云涌');
    });

    test('parses Douban & Bilibili long reviews and converts HTML paragraphs', () {
      final dl = CommunityCommentService.parseDoubanLongReviews(
        {
          'reviews': [
            {
              'id': '1000369',
              'title': '十年 肖申克的救赎',
              'abstract': '<p>第一段内容</p><p>第二段内容</p>',
              'useful_count': 18971,
              'create_time': '2006-05-12 00:00:00',
              'rating': {'value': 5},
              'user': {'name': '大头绿豆', 'avatar': ''},
            },
          ],
        },
        videoKey: '肖申克的救赎',
        nowMs: 1,
      );
      expect(dl.length, 1);
      expect(dl.first.isLong, isTrue);
      expect(dl.first.title, '十年 肖申克的救赎');
      expect(dl.first.externalId, '1000369');
      expect(dl.first.content, '第一段内容\n\n第二段内容');

      final bl = CommunityCommentService.parseBilibiliLongReviews(
        {
          'data': {
            'list': [
              {
                'review_id': 9981,
                'title': '深度拉片解析',
                'content': '镜头语言极佳<br/>节奏克制',
                'score': 10,
                'ctime': 1700000000,
                'stat': {'likes': 420},
                'author': {'uname': '影评人', 'avatar': ''},
              },
            ],
          },
        },
        videoKey: '肖申克的救赎',
        nowMs: 1,
      );
      expect(bl.length, 1);
      expect(bl.first.isLong, isTrue);
      expect(bl.first.content, '镜头语言极佳\n节奏克制');
    });

    test('download retry backoff increases cleanly', () {
      expect(DownloadManager.computeRetryDelaySeconds(0), 3);
      expect(DownloadManager.computeRetryDelaySeconds(1), 8);
      expect(DownloadManager.computeRetryDelaySeconds(2), 15);
      expect(DownloadManager.computeRetryDelaySeconds(99), 15);
    });
  });

  testWidgets('DanmakuSettingsPanel & Skeleton widgets render cleanly', (
    tester,
  ) async {
    DanmakuSettings current = const DanmakuSettings();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              DanmakuSettingsPanel(
                settings: current,
                bundle: const DanmakuBundle(
                  cacheKey: 'k',
                  items: [],
                  sourceCounts: {'B站': 1200, '爱奇艺': 800},
                  updatedAt: 1,
                ),
                loading: false,
                onChanged: (next) => current = next,
                onRefresh: () {},
              ),
              const SkeletonChipWrap(),
            ],
          ),
        ),
      ),
    );

    expect(find.text('弹幕设置'), findsOneWidget);
    expect(find.text('显示区域'), findsOneWidget);
    expect(find.text('字号大小'), findsOneWidget);
    expect(find.text('不透明度'), findsOneWidget);
    expect(find.text('重新获取'), findsOneWidget);

    await tester.tap(find.text('全屏'));
    expect(current.areaFraction, 1.0);
  });
}
