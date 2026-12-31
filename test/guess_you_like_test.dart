import 'package:flutter_test/flutter_test.dart';
import 'package:your_cinema/data/models/chart_models.dart';
import 'package:your_cinema/data/models/video_models.dart';
import 'package:your_cinema/services/guess_you_like_service.dart';

void main() {
  test('GuessYouLikeService recommends related films from recent searches', () {
    const charts = [
      ChartEntry(
        chartKey: 'philosophy',
        rank: 1,
        doubanId: '1',
        title: '一一',
        year: '2000',
        score: '9.1',
        region: '中国台湾',
        genres: '剧情 家庭',
        director: '杨德昌',
        updatedAt: 1,
      ),
      ChartEntry(
        chartKey: 'philosophy',
        rank: 2,
        doubanId: '2',
        title: '牯岭街少年杀人事件',
        year: '1991',
        score: '8.9',
        region: '中国台湾',
        genres: '剧情 犯罪',
        director: '杨德昌',
        updatedAt: 1,
      ),
      ChartEntry(
        chartKey: 'philosophy',
        rank: 3,
        doubanId: '3',
        title: '楚门的世界',
        year: '1998',
        score: '9.4',
        region: '美国',
        genres: '剧情 科幻',
        director: '彼得·威尔',
        updatedAt: 1,
      ),
      ChartEntry(
        chartKey: 'horror',
        rank: 1,
        doubanId: '4',
        title: '电锯惊魂',
        year: '2004',
        score: '8.7',
        region: '美国',
        genres: '恐怖 悬疑',
        director: '温子仁',
        updatedAt: 1,
      ),
    ];

    final recs = GuessYouLikeService.rankCandidates(
      allCharts: charts,
      seedKeywords: const ['一一'],
      matchedKeyWeights: {TextNormalizer.canonicalTitleKey('一一'): 12},
    );

    expect(recs.any((r) => r.title == '一一'), isFalse);
    expect(recs.first.title, '牯岭街少年杀人事件');
    expect(recs[1].title, '楚门的世界');
    expect(recs.last.title, '电锯惊魂');
  });
}
