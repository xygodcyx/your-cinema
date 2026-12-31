import 'package:flutter_test/flutter_test.dart';
import 'package:your_cinema/data/models/source_models.dart';
import 'package:your_cinema/data/models/video_models.dart';

void main() {
  group('TextNormalizer & EpisodeParser', () {
    test('canonicalTitleKey strips language/quality suffix and punctuation', () {
      expect(
        TextNormalizer.canonicalTitleKey('肖申克的救赎（国语版）'),
        equals(TextNormalizer.canonicalTitleKey('肖申克的救赎')),
      );
      expect(
        TextNormalizer.canonicalTitleKey('蝙蝠侠：黑暗骑士 (4K修复)'),
        equals('蝙蝠侠黑暗骑士'),
      );
    });

    test('parsePlayGroups splits lines and sorts direct HLS first', () {
      final groups = EpisodeParser.parsePlayGroups(
        playFromRaw: r'webplay$$$hnm3u8',
        playUrlRaw:
            r'正片$https://example.com/share/abc$$$第1集$https://cdn.example.com/1.m3u8#第2集$https://cdn.example.com/2.m3u8',
      );
      expect(groups.length, 2);
      expect(groups.first.playFrom, 'hnm3u8');
      expect(groups.first.episodes.length, 2);
      expect(groups.first.episodes.first.title, '第1集');
      expect(groups.first.episodes.first.isHls, isTrue);
    });

    test('HtmlCleaner removes HTML tags and entities', () {
      expect(
        HtmlCleaner.strip('<p>希望让人&nbsp;自由。</p><br/>'),
        equals('希望让人 自由。'),
      );
    });

    test('HtmlCleaner.cleanSynopsis strips repeated 暂无内容 spam mid-text', () {
      final spam = List.filled(40, '暂无内容').join();
      final raw =
          '段小楼（张丰毅）与程蝶衣（张国荣）是一对打小一起长大的师兄弟，两人一个演生，一个饰旦，一向配合天衣无缝，尤其一出《霸王别姬》，更是誉满京城，为此，两人约定合演一辈子《霸王别姬》。但两人对戏剧与人生关系的理解有本质不同，段小楼深知戏非人生，程蝶衣则是人戏不分。$spam $spam段小楼在认为该成家立业之时迎娶了名妓菊仙（巩俐），终酿成悲剧。';
      final cleaned = HtmlCleaner.cleanSynopsis(raw);
      expect(cleaned, isNot(contains('暂无内容')));
      expect(
        cleaned,
        equals(
          '段小楼（张丰毅）与程蝶衣（张国荣）是一对打小一起长大的师兄弟，两人一个演生，一个饰旦，一向配合天衣无缝，尤其一出《霸王别姬》，更是誉满京城，为此，两人约定合演一辈子《霸王别姬》。但两人对戏剧与人生关系的理解有本质不同，段小楼深知戏非人生，程蝶衣则是人戏不分。段小楼在认为该成家立业之时迎娶了名妓菊仙（巩俐），终酿成悲剧。',
        ),
      );
    });

    test('HtmlCleaner.cleanSynopsis returns empty for pure placeholder text', () {
      expect(HtmlCleaner.cleanSynopsis('暂无简介'), isEmpty);
      expect(HtmlCleaner.cleanSynopsis('暂无内容暂无内容暂无内容'), isEmpty);
      expect(HtmlCleaner.cleanSynopsis('剧情简介：暂无剧情介绍'), isEmpty);
      expect(HtmlCleaner.cleanSynopsis('N/A'), isEmpty);
      expect(HtmlCleaner.cleanSynopsis('   \u3000\u200B\uFFFD  '), isEmpty);
    });

    test('HtmlCleaner.cleanSynopsis cleans entities, control chars, symbols, and prefixes', () {
      const raw =
          '<![CDATA[<script>bad()</script>剧情简介：&amp;ldquo;霸王别姬&amp;rdquo;&#12288;&#x3000;★★★[color=red]段小楼\u200B\uFEFF\uFFFD\uE001与程蝶衣[/color]======\\r\\n欢迎来到XX影院观看本片 https://spam.example/1]]>';
      final cleaned = HtmlCleaner.cleanSynopsis(raw);
      expect(cleaned, equals('“霸王别姬”段小楼与程蝶衣'));
    });

    test('HtmlCleaner.cleanSynopsis collapses arbitrary repeated chunks, duplicate sentences, and blurb prefix', () {
      // 1. 连续重复词句
      expect(
        HtmlCleaner.cleanSynopsis('这是一个关于自由与希望的故事。这是一个关于自由与希望的故事。这是一个关于自由与希望的故事。'),
        equals('这是一个关于自由与希望的故事。'),
      );
      expect(
        HtmlCleaner.cleanSynopsis('好片好片好片好片值得一看'),
        equals('好片值得一看'),
      );

      // 2. 非相邻重复长句
      expect(
        HtmlCleaner.cleanSynopsis(
          '段小楼与程蝶衣是一对打小一起长大的师兄弟。但两人对戏剧与人生的理解不同。段小楼与程蝶衣是一对打小一起长大的师兄弟。',
        ),
        equals('段小楼与程蝶衣是一对打小一起长大的师兄弟。但两人对戏剧与人生的理解不同。'),
      );

      // 3. vod_blurb + vod_content 截断重复前缀
      expect(
        HtmlCleaner.cleanSynopsis(
          '段小楼与程蝶衣是一对打小一起长大的师兄弟……段小楼与程蝶衣是一对打小一起长大的师兄弟，两人一个演生，一个饰旦。',
        ),
        equals('段小楼与程蝶衣是一对打小一起长大的师兄弟，两人一个演生，一个饰旦。'),
      );

      // 4. 不误伤正常中文叠词、数字、外文人名间隔号与自然复用词
      const natural =
          '1994年，蒂姆·罗宾斯一步一步走出高墙，高高兴兴面对100000名观众哈哈大笑。';
      expect(HtmlCleaner.cleanSynopsis(natural), equals(natural));
    });

    test('HtmlCleaner.pickBetterSynopsis prefers clean complete text over polluted or truncated text', () {
      final polluted = '简短剧情。${List.filled(30, '暂无内容').join()}';
      const clean = '段小楼与程蝶衣是一对打小一起长大的师兄弟，终酿成悲剧。';
      expect(HtmlCleaner.pickBetterSynopsis(polluted, clean), equals(clean));
      expect(HtmlCleaner.pickBetterSynopsis(clean, polluted), equals(clean));

      const truncated = '段小楼与程蝶衣是一对打小一起长大的师兄弟……';
      expect(HtmlCleaner.pickBetterSynopsis(truncated, clean), equals(clean));
      expect(HtmlCleaner.pickBetterSynopsis(clean, truncated), equals(clean));
    });

    test('离线下载线路可解析本地文件路径用于播放页选集', () {
      final source = VideoSourceLine(
        videoId: 1,
        sourceName: '离线',
        playFrom: 'local',
        playUrlRaw:
            '第1集\$/tmp/downloads/a/index.m3u8#第2集\$/tmp/downloads/b/index.m3u8',
        updatedAt: 1,
      );
      final episodes = source.episodes;
      expect(episodes.length, 2);
      expect(episodes[0].title, '第1集');
      expect(episodes[0].url, '/tmp/downloads/a/index.m3u8');
      expect(episodes[1].title, '第2集');
      expect(episodes[1].url, '/tmp/downloads/b/index.m3u8');

      // 普通网络线路仍拒绝非 http(s) 地址，避免误解析无效源
      expect(
        EpisodeParser.parseSingleLine('第1集\$/tmp/a.m3u8'),
        isEmpty,
      );
    });

    test('CollectSource import/export roundtrip', () {
      final src = PresetSources.defaults().first;
      final restored = CollectSource.fromImportJson(
        Map<String, dynamic>.from(src.toExportJson()),
      );
      expect(restored.name, src.name);
      expect(restored.apiUrl, src.apiUrl);
      expect(restored.priority, src.priority);
    });
  });
}
