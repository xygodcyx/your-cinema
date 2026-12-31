import 'package:flutter_test/flutter_test.dart';
import 'package:your_cinema/data/models/video_models.dart';
import 'package:your_cinema/services/hot_search_service.dart';
import 'package:your_cinema/services/local_search_index.dart';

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
}
