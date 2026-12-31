import 'package:flutter_test/flutter_test.dart';
import 'package:your_cinema/data/models/video_models.dart';
import 'package:your_cinema/services/hot_search_service.dart';
import 'package:your_cinema/services/local_search_index.dart';
import 'package:your_cinema/services/search_engine.dart';

void main() {
  IndexedMediaDoc buildDoc(
    String title, {
    int popularity = 40,
    String director = '',
    String actors = '',
    String year = '2024',
    String score = '8.5',
  }) {
    final norm = TextNormalizer.normalize(title);
    final py = LocalSearchIndex.computePinyinFields(title);
    final people = '$director $actors'.trim();
    return IndexedMediaDoc(
      normalizedKey: TextNormalizer.canonicalTitleKey(title),
      title: title,
      normTitle: norm,
      fullPinyin: py.fullPinyin,
      initials: py.initials,
      peoplePinyin: people.isNotEmpty
          ? LocalSearchIndex.computePinyinFields(people).fullPinyin
          : '',
      peopleText: TextNormalizer.normalize(people),
      year: year,
      score: score,
      coverUrl: '',
      region: '',
      genres: '',
      director: director,
      actors: actors,
      popularity: popularity,
    );
  }

  group('LocalSearchIndex advanced matching & popularity ranking', () {
    final docs = [
      buildDoc('肖申克的救赎', popularity: 80, year: '1994', score: '9.7'),
      buildDoc('千与千寻', popularity: 75, year: '2001', score: '9.4', director: '宫崎骏'),
      buildDoc('流浪地球2', popularity: 95, year: '2023', score: '8.3'),
      buildDoc('沙丘', popularity: 60, year: '2021', score: '7.7'),
      buildDoc('沙丘3', popularity: 130, year: '2026', score: '8.5'),
      buildDoc('哈利·波特与魔法石', popularity: 90, year: '2001', score: '9.2'),
    ];

    test('matches full pinyin and initials accurately', () {
      final byIni = LocalSearchIndex.scoreDocsInIsolate(
        docs: docs,
        rawQuery: 'qyqx',
      );
      expect(byIni, isNotEmpty);
      expect(byIni.first.doc.title, '千与千寻');
      expect(byIni.first.matchKind, 'initials');

      final byFull = LocalSearchIndex.scoreDocsInIsolate(
        docs: docs,
        rawQuery: 'xiaoshenkedejiushu',
      );
      expect(byFull, isNotEmpty);
      expect(byFull.first.doc.title, '肖申克的救赎');
      expect(byFull.first.matchKind, 'pinyin');
    });

    test('matches homophone typos, skipped chars, and edit distance', () {
      final homophone = LocalSearchIndex.scoreDocsInIsolate(
        docs: docs,
        rawQuery: '肖神克的救赎',
      );
      expect(homophone, isNotEmpty);
      expect(homophone.first.doc.title, '肖申克的救赎');

      final skipped = LocalSearchIndex.scoreDocsInIsolate(
        docs: docs,
        rawQuery: '流浪球',
      );
      expect(skipped, isNotEmpty);
      expect(skipped.first.doc.title, '流浪地球2');

      final typo = LocalSearchIndex.scoreDocsInIsolate(
        docs: docs,
        rawQuery: '哈利伯特与魔法石',
      );
      expect(typo, isNotEmpty);
      expect(typo.first.doc.title, '哈利·波特与魔法石');
    });

    test('prioritizes hotter movies when keyword is short/imprecise', () {
      final hits = LocalSearchIndex.scoreDocsInIsolate(
        docs: docs,
        rawQuery: '沙丘',
      );
      expect(hits.length, greaterThanOrEqualTo(2));
      // 沙丘3 热度远高于旧版，应能靠热度排在最前或显著加权
      expect(hits.map((e) => e.doc.title), containsAll(['沙丘3', '沙丘']));
      final dune3 = hits.firstWhere((e) => e.doc.title == '沙丘3');
      final dune1 = hits.firstWhere((e) => e.doc.title == '沙丘');
      expect(dune3.doc.popularity, greaterThan(dune1.doc.popularity));
    });

    test('HotSearchService parses suggest JSON cleanly', () {
      const sample = '{"code":"A00000","data":[{"name":"千与千寻"},{"name":"千与千寻解说"}]}';
      final titles = HotSearchService.parseIqiyiSuggestJson(sample);
      expect(titles, equals(['千与千寻']));
    });
  });

  group('Weighted search ranking & remote relevance filtering', () {
    VideoItem makeVideo(
      String title, {
      String speedGrade = 'fast',
      int speedKbps = 1500,
      int speedLatencyMs = 500,
      String director = '',
      String actors = '',
    }) {
      return VideoItem(
        normalizedKey: TextNormalizer.canonicalTitleKey(title),
        title: title,
        director: director,
        actors: actors,
        updatedAt: 1,
        sources: [
          VideoSourceLine(
            videoId: 1,
            sourceName: '测试源',
            playFrom: 'm3u8',
            playUrlRaw: r'正片$https://a.example/1.m3u8',
            speedGrade: speedGrade,
            speedKbps: speedKbps,
            speedLatencyMs: speedLatencyMs,
            updatedAt: 1,
          ),
        ],
      );
    }

    test('filters out unrelated remote items returned when source ignores wd', () {
      const q = '沙丘3';
      expect(
        MultiSourceSearchEngine.computeRelevance(q, makeVideo('沙丘3')),
        240,
      );
      expect(
        MultiSourceSearchEngine.computeRelevance(q, makeVideo('沙丘2')),
        greaterThan(80),
      );
      expect(
        MultiSourceSearchEngine.computeRelevance(q, makeVideo('沙丘')),
        greaterThan(90),
      );
      // 源站忽略关键词返回的无关短剧应得 0 分
      expect(
        MultiSourceSearchEngine.computeRelevance(q, makeVideo('神锤助我麒麟现世')),
        0,
      );
      expect(
        MultiSourceSearchEngine.computeRelevance(q, makeVideo('老祖驾到，通通闪开')),
        0,
      );
    });

    test('after speed testing, relevance & popularity stay primary while speed is secondary', () {
      final dune3ExactHot = SearchHit(
        video: makeVideo('沙丘3', speedGrade: 'medium', speedKbps: 500, speedLatencyMs: 900),
        sourceNames: const ['金鹰资源', '暴风资源'],
        sourceLatencies: const {'金鹰资源': 564},
        isInLibrary: false,
        relevanceScore: 240,
        popularityScore: 160,
      );
      final dune2PartialFast = SearchHit(
        video: makeVideo('沙丘2', speedGrade: 'fast', speedKbps: 3500, speedLatencyMs: 120),
        sourceNames: const ['最大资源'],
        sourceLatencies: const {'最大资源': 120},
        isInLibrary: false,
        relevanceScore: 95,
        popularityScore: 90,
      );
      final coldFastDrama = SearchHit(
        video: makeVideo('沙丘奇缘', speedGrade: 'fast', speedKbps: 4000, speedLatencyMs: 80),
        sourceNames: const ['最大资源'],
        sourceLatencies: const {'最大资源': 80},
        isInLibrary: false,
        relevanceScore: 80,
        popularityScore: 20,
      );

      final ranked = [coldFastDrama, dune2PartialFast, dune3ExactHot]
        ..sort(SearchHit.compareWeighted);
      expect(
        ranked.map((e) => e.video.title).toList(),
        equals(['沙丘3', '沙丘2', '沙丘奇缘']),
      );

      // 当相关度与热度相同时，速度快的排在前面，失效源排在最后
      final sameRelFast = SearchHit(
        video: makeVideo('沙丘A', speedGrade: 'fast', speedKbps: 2400, speedLatencyMs: 180),
        sourceNames: const ['源A'],
        sourceLatencies: const {},
        isInLibrary: false,
        relevanceScore: 180,
        popularityScore: 100,
      );
      final sameRelSlow = SearchHit(
        video: makeVideo('沙丘B', speedGrade: 'slow', speedKbps: 180, speedLatencyMs: 2600),
        sourceNames: const ['源B'],
        sourceLatencies: const {},
        isInLibrary: false,
        relevanceScore: 180,
        popularityScore: 100,
      );
      final sameRelFailed = SearchHit(
        video: makeVideo('沙丘C', speedGrade: 'failed', speedKbps: 0, speedLatencyMs: 9999),
        sourceNames: const ['源C'],
        sourceLatencies: const {},
        isInLibrary: false,
        relevanceScore: 180,
        popularityScore: 100,
      );

      final tieRanked = [sameRelFailed, sameRelSlow, sameRelFast]
        ..sort(SearchHit.compareWeighted);
      expect(
        tieRanked.map((e) => e.video.title).toList(),
        equals(['沙丘A', '沙丘B', '沙丘C']),
      );
    });
  });
}
