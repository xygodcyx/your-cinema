import 'package:flutter_test/flutter_test.dart';
import 'package:your_cinema/data/models/chart_models.dart';
import 'package:your_cinema/data/models/video_models.dart';
import 'package:your_cinema/services/search_engine.dart';

VideoItem _makeCandidate({
  required String title,
  String subtitle = '',
  String year = '',
  String releaseDate = '',
  String director = '',
  String actors = '',
  String doubanId = '',
}) {
  return VideoItem(
    normalizedKey: TextNormalizer.canonicalTitleKey(title),
    title: title,
    subtitle: subtitle,
    year: year,
    releaseDate: releaseDate,
    director: director,
    actors: actors,
    doubanId: doubanId,
    updatedAt: 0,
    sources: const [
      VideoSourceLine(
        videoId: 1,
        sourceName: '测试源',
        playFrom: 'm3u8',
        playUrlRaw: '正片\$https://example.com/a.m3u8',
        updatedAt: 0,
      ),
    ],
  );
}

void main() {
  group('MultiSourceSearchEngine.scoreChartCandidateMatch 严格防误配', () {
    const linchong2026 = ChartEntry(
      chartKey: 'hot_movie',
      rank: 3,
      doubanId: '36000001',
      title: '林冲：风雪山神庙',
      coverUrl: 'https://douban.example/linchong2026.jpg',
      score: '7.2',
      year: '2026',
      releaseDate: '2026-12-31',
      region: '中国大陆',
      genres: '剧情 动作 动画',
      director: '邹靖 黄鹤宇',
      actors: '杨天翔 张杰',
      updatedAt: 0,
    );

    test('绝不把 2026 新片《林冲：风雪山神庙》错配成 1958 老片《林冲》', () {
      final oldMovie1958 = _makeCandidate(
        title: '林冲',
        year: '1958',
        director: '舒适',
        actors: '舒适 金川 林彬',
      );
      expect(
        MultiSourceSearchEngine.scoreChartCandidateMatch(
          linchong2026,
          oldMovie1958,
        ),
        -1,
      );

      // 即使远端未填年份，仅凭前缀“林冲”也绝不误配
      final noYearLinchong = _makeCandidate(
        title: '林冲',
        director: '舒适',
        actors: '舒适 金川',
      );
      expect(
        MultiSourceSearchEngine.scoreChartCandidateMatch(
          linchong2026,
          noYearLinchong,
        ),
        -1,
      );
    });

    test('同名同年正版片源或同主创同年简写片源可准确匹配', () {
      final exact2026 = _makeCandidate(
        title: '林冲：风雪山神庙',
        year: '2026',
        director: '邹靖',
        actors: '杨天翔',
      );
      expect(
        MultiSourceSearchEngine.scoreChartCandidateMatch(
          linchong2026,
          exact2026,
        ),
        greaterThan(180),
      );

      // 副标题匹配 + 同年也可准确识别
      final subOnly2026 = _makeCandidate(
        title: '风雪山神庙',
        year: '2026',
        director: '邹靖',
      );
      expect(
        MultiSourceSearchEngine.scoreChartCandidateMatch(
          linchong2026,
          subOnly2026,
        ),
        greaterThan(100),
      );
    });

    test('拦截不同续集编号（如 疯狂动物城2 绝不误配 疯狂动物城）与不同豆瓣 ID', () {
      const zootopia2 = ChartEntry(
        chartKey: 'hot_movie',
        rank: 1,
        doubanId: '36289423',
        title: '疯狂动物城2',
        year: '2025',
        updatedAt: 0,
      );
      final zootopia1 = _makeCandidate(
        title: '疯狂动物城',
        year: '2016',
      );
      expect(
        MultiSourceSearchEngine.scoreChartCandidateMatch(zootopia2, zootopia1),
        -1,
      );

      // 即使年份相同但豆瓣 ID 不同，依然拒绝
      final diffDouban = _makeCandidate(
        title: '疯狂动物城2',
        year: '2025',
        doubanId: '99999999',
      );
      expect(
        MultiSourceSearchEngine.scoreChartCandidateMatch(zootopia2, diffDouban),
        -1,
      );
    });

    test('允许公映跨年 ±1 年差异与标准别名匹配', () {
      const dune2 = ChartEntry(
        chartKey: 'hot_movie',
        rank: 2,
        doubanId: '',
        title: '沙丘2',
        year: '2024',
        director: '丹尼斯·维伦纽瓦',
        updatedAt: 0,
      );
      final candDune2 = _makeCandidate(
        title: '沙丘2',
        year: '2023',
        director: '丹尼斯·维伦纽瓦',
      );
      expect(
        MultiSourceSearchEngine.scoreChartCandidateMatch(dune2, candDune2),
        greaterThan(150),
      );

      const hpTv = ChartEntry(
        chartKey: 'hot_tv',
        rank: 1,
        doubanId: '',
        title: '哈利·波特与魔法石',
        year: '2026',
        updatedAt: 0,
      );
      final candByAlias = _makeCandidate(
        title: '哈利·波特(剧版) 第一季',
        subtitle: '哈利·波特与魔法石 / Harry Potter',
        year: '2026',
      );
      expect(
        MultiSourceSearchEngine.scoreChartCandidateMatch(hpTv, candByAlias),
        greaterThan(150),
      );
    });
  });
}
