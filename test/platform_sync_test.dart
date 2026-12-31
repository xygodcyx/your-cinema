import 'package:flutter_test/flutter_test.dart';
import 'package:your_cinema/services/platforms/platform_adapters.dart';

void main() {
  group('Platform watchlist adapters', () {
    test('DoubanPlatformAdapter extracts user ID from URL or raw string', () {
      expect(
        DoubanPlatformAdapter.extractUserId('https://www.douban.com/people/ahbei/'),
        'ahbei',
      );
      expect(
        DoubanPlatformAdapter.extractUserId('https://m.douban.com/people/123456?foo=1'),
        '123456',
      );
      expect(DoubanPlatformAdapter.extractUserId('  ahbei  '), 'ahbei');
    });

    test('DoubanPlatformAdapter parses Rexxar interests JSON', () {
      final entries = DoubanPlatformAdapter.parseRexxarInterests({
        'interests': [
          {
            'create_time': '2026-10-01 20:00:00',
            'status': 'mark',
            'subject': {
              'id': '26647117',
              'title': '暴裂无声',
              'year': '2017',
              'type': 'movie',
              'pubdate': ['2018-04-04(中国大陆)'],
              'genres': ['剧情', '悬疑'],
              'rating': {'value': 8.2},
              'pic': {'normal': 'https://img2.doubanio.com/test.jpg'},
              'directors': [
                {'name': '忻钰坤'},
              ],
              'actors': [
                {'name': '宋洋'},
                {'name': '姜武'},
              ],
            },
          },
        ],
      });
      expect(entries.length, 1);
      expect(entries.first.title, '暴裂无声');
      expect(entries.first.externalId, '26647117');
      expect(entries.first.score, '8.2');
      expect(entries.first.director, '忻钰坤');
      expect(entries.first.actors, '宋洋 / 姜武');
    });

    test('DoubanPlatformAdapter parses RSS fallback filtering wish items', () {
      const rss = '''
      <?xml version="1.0" encoding="UTF-8"?>
      <rss version="2.0"><channel>
        <item>
          <title>想看星际穿越</title>
          <link>https://movie.douban.com/subject/1889243/</link>
          <description><![CDATA[<img src="https://img1.doubanio.com/a.jpg"/>]]></description>
        </item>
        <item>
          <title>看过肖申克的救赎</title>
          <link>https://movie.douban.com/subject/1292052/</link>
        </item>
      </channel></rss>''';
      final items = DoubanPlatformAdapter.parseDoubanRss(rss);
      expect(items.length, 1);
      expect(items.first.title, '星际穿越');
      expect(items.first.externalId, '1889243');
      expect(items.first.coverUrl, 'https://img1.doubanio.com/a.jpg');
    });

    test('BangumiPlatformAdapter parses collections JSON preferring name_cn', () {
      final items = BangumiPlatformAdapter.parseCollections({
        'data': [
          {
            'updated_at': '2026-10-19T12:43:51+08:00',
            'subject': {
              'id': 282433,
              'name': '映像研には手を出すな！',
              'name_cn': '别对映像研出手！',
              'date': '2020-01-05',
              'score': 8.4,
              'images': {'common': 'https://lain.bgm.tv/test.jpg'},
            },
          },
        ],
      });
      expect(items.length, 1);
      expect(items.first.title, '别对映像研出手！');
      expect(items.first.originalTitle, '映像研には手を出すな！');
      expect(items.first.year, '2020');
    });

    test('TmdbPlatformAdapter & TraktPlatformAdapter & Letterboxd parse cleanly', () {
      final tmdb = TmdbPlatformAdapter.parseTmdbItems([
        {
          'id': 157336,
          'title': '星际穿越',
          'original_title': 'Interstellar',
          'release_date': '2014-11-05',
          'poster_path': '/poster.jpg',
          'vote_average': 8.45,
        },
      ]);
      expect(tmdb.first.title, '星际穿越');
      expect(tmdb.first.year, '2014');

      final trakt = TraktPlatformAdapter.parseTraktWatchlist([
        {
          'type': 'movie',
          'listed_at': '2026-11-01T10:00:00Z',
          'movie': {
            'title': 'Dune',
            'year': 2021,
            'ids': {'trakt': 99},
          },
        },
      ]);
      expect(trakt.first.title, 'Dune');
      expect(trakt.first.externalId, 'movie:99');

      const lbRss = '''
      <rss version="2.0" xmlns:letterboxd="https://letterboxd.com">
        <channel><item>
          <title>Past Lives, 2023</title>
          <guid>lb-1</guid>
          <letterboxd:filmTitle>Past Lives</letterboxd:filmTitle>
          <letterboxd:filmYear>2023</letterboxd:filmYear>
        </item></channel>
      </rss>''';
      final lb = LetterboxdPlatformAdapter.parseLetterboxdRss(lbRss);
      expect(lb.first.title, 'Past Lives');
      expect(lb.first.year, '2023');
    });
  });
}
