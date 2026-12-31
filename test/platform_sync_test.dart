import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:your_cinema/data/models/platform_models.dart';
import 'package:your_cinema/services/platforms/platform_adapters.dart';

class _RealHttpOverrides extends HttpOverrides {}

void main() {
  group('Platform watchlist adapters', () {
    test('MiniprogramPlatformAdapter normalizes server URL & resolves posters', () {
      expect(
        MiniprogramPlatformAdapter.normalizeServerUrl(' animate.quhou.top/ '),
        'https://animate.quhou.top',
      );
      expect(
        MiniprogramPlatformAdapter.normalizeServerUrl(
          'https://animate.quhou.top///',
        ),
        'https://animate.quhou.top',
      );
      expect(
        MiniprogramPlatformAdapter.resolvePosterUrl(
          'https://animate.quhou.top',
          '/imgs/abc.jpg',
        ),
        'https://animate.quhou.top/api/imgs/abc.jpg?w=360',
      );
      expect(
        MiniprogramPlatformAdapter.resolvePosterUrl(
          'https://animate.quhou.top',
          '/uploads/poster.png',
        ),
        'https://animate.quhou.top/uploads/poster.png',
      );
      expect(
        MiniprogramPlatformAdapter.resolvePosterUrl(
          'https://animate.quhou.top',
          'https://img.example.com/1.jpg',
        ),
        'https://img.example.com/1.jpg',
      );
      expect(
        MiniprogramPlatformAdapter.extractTokenFromSetCookie([
          'auth_token=deadbeef1234; Path=/; HttpOnly; SameSite=Lax',
        ]),
        'deadbeef1234',
      );
    });

    test('MiniprogramPlatformAdapter parses /api/watch/later payload with full metadata', () {
      final entries = MiniprogramPlatformAdapter.parseWatchLaterList(
        [
          {
            'id': 11,
            'videoId': 2048,
            'addedAt': '2026-12-30T10:20:30.000Z',
            'video': {
              'id': 2048,
              'vod_name': '林冲：风雪山神庙',
              'vod_sub': 'Lin Chong',
              'vod_pic': '/imgs/linchong.jpg',
              'type_name': '动画电影',
              'vod_remarks': 'HD',
              'vod_year': '2026',
              'vod_area': '中国大陆',
              'vod_director': '邹靖 / 黄鹤宇',
              'vod_actor': '杨天翔 / 张杰',
              'vod_pubdate': '2026-12-31',
              'vod_douban_id': 36123456,
              'vod_douban_score': '8.6',
              'vod_content': '<p>北宋末年，风雪山神庙。</p>',
              'vod_isend': 1,
            },
          },
          {
            'id': 12,
            'videoId': 3099,
            'addedAt': '2026-12-31T08:00:00.000Z',
            'video': {
              'id': 3099,
              'vod_name': '测试连载剧',
              'vod_pic': 'https://cdn.example.com/tv.jpg',
              'type_name': '国产剧',
              'vod_remarks': '更新至第12集',
              'vod_year': '2026',
              'vod_douban_score': '0.0',
              'vod_douban_id': 0,
            },
          },
        ],
        serverBase: 'https://animate.quhou.top',
      );

      expect(entries.length, 2);
      final movie = entries.first;
      expect(movie.externalId, '2048');
      expect(movie.title, '林冲：风雪山神庙');
      expect(movie.originalTitle, 'Lin Chong');
      expect(movie.doubanId, '36123456');
      expect(movie.score, '8.6');
      expect(movie.director, '邹靖 / 黄鹤宇');
      expect(movie.actors, '杨天翔 / 张杰');
      expect(movie.area, '中国大陆');
      expect(movie.releaseDate, '2026-12-31');
      expect(movie.content, '北宋末年，风雪山神庙。');
      expect(
        movie.coverUrl,
        'https://animate.quhou.top/api/imgs/linchong.jpg?w=360',
      );
      expect(movie.mediaType, 'movie');

      final tv = entries[1];
      expect(tv.externalId, '3099');
      expect(tv.score, '');
      expect(tv.doubanId, '');
      expect(tv.mediaType, 'tv');
      expect(tv.remarks, '更新至第12集');
    });

    test('MediaPlatform.miniprogram formats compact account title & labels', () {
      const accNoName = PlatformAccount(
        platform: MediaPlatform.miniprogram,
        identifier: 'https://animate.quhou.top',
        token: 'abc',
        createdAt: 1,
      );
      expect(accNoName.title, '小程序 animate.quhou.top');

      final accNamed = accNoName.copyWith(displayName: '我的影单');
      expect(accNamed.title, '我的影单');
      expect(MediaPlatform.miniprogram.needsToken, isTrue);
      expect(MediaPlatform.fromString('miniprogram'), MediaPlatform.miniprogram);
    });

    test('MiniprogramPlatformAdapter performs login, token verify, and watchlist fetch over HTTP', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        server.listen((req) async {
          final path = req.uri.path;
          if (path == '/api/auth/login' && req.method == 'POST') {
            final body = jsonDecode(await utf8.decoder.bind(req).join())
                as Map<String, dynamic>;
            final platformHeader = req.headers.value('x-client-platform');
            if (body['username'] == 'demo' &&
                body['password'] == 'secret123' &&
                platformHeader == 'your-cinema') {
              req.response
                ..statusCode = 200
                ..headers.contentType = ContentType.json
                ..write(
                  jsonEncode({
                    'id': 1,
                    'username': 'demo',
                    'displayName': '影迷小明',
                    'token': 'tok_live_999',
                  }),
                );
            } else {
              req.response
                ..statusCode = 401
                ..headers.contentType = ContentType.json
                ..write(jsonEncode({'statusMessage': '用户名或密码错误'}));
            }
          } else if (path == '/api/auth/me') {
            if (req.headers.value('authorization') == 'Bearer tok_live_999') {
              req.response
                ..statusCode = 200
                ..headers.contentType = ContentType.json
                ..write(jsonEncode({'id': 1, 'displayName': '影迷小明'}));
            } else {
              req.response
                ..statusCode = 200
                ..headers.contentType = ContentType.json
                ..write('null');
            }
          } else if (path == '/api/watch/later') {
            if (req.headers.value('authorization') == 'Bearer tok_live_999') {
              req.response
                ..statusCode = 200
                ..headers.contentType = ContentType.json
                ..write(
                  jsonEncode([
                    {
                      'id': 1,
                      'videoId': 501,
                      'addedAt': '2026-12-31T06:00:00.000Z',
                      'video': {
                        'id': 501,
                        'vod_name': '沙丘3',
                        'vod_pic': '/imgs/dune3.jpg',
                        'type_name': '科幻片',
                        'vod_year': '2026',
                        'vod_douban_id': 998877,
                        'vod_douban_score': '8.9',
                      },
                    },
                  ]),
                );
            } else {
              req.response.statusCode = 401;
            }
          } else {
            req.response.statusCode = 404;
          }
          await req.response.close();
        });

        final baseUrl = 'http://127.0.0.1:${server.port}';
        final adapter = MiniprogramPlatformAdapter();

        final auth = await adapter.loginWithCredentials(
          serverUrl: baseUrl,
          username: 'demo',
          password: 'secret123',
        );
        expect(auth.token, 'tok_live_999');
        expect(auth.displayName, '影迷小明');

        final verifiedName = await adapter.verifyTokenAndGetDisplayName(
          serverUrl: baseUrl,
          token: auth.token,
        );
        expect(verifiedName, '影迷小明');

        final items = await adapter.fetchWatchlist(
          PlatformAccount(
            platform: MediaPlatform.miniprogram,
            identifier: baseUrl,
            token: auth.token,
            createdAt: 1,
          ),
        );
        expect(items.length, 1);
        expect(items.first.title, '沙丘3');
        expect(items.first.doubanId, '998877');
        expect(items.first.coverUrl, '$baseUrl/api/imgs/dune3.jpg?w=360');
      }, _RealHttpOverrides());
    });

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
