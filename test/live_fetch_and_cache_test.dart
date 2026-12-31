import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:your_cinema/data/models/chart_models.dart';
import 'package:your_cinema/data/models/video_models.dart';
import 'package:your_cinema/services/douban_chart_service.dart';
import 'package:your_cinema/services/hot_search_service.dart';
import 'package:your_cinema/services/image_cache_service.dart';
import 'package:your_cinema/services/maccms_client.dart';

class _RealHttpOverrides extends HttpOverrides {}

void main() {
  group('Dynamic data fetches live without stale caching', () {
    test('DoubanChartService.refreshChart fetches live data on every call and respects limit', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        var requestCount = 0;
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        server.listen((req) async {
          requestCount++;
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode({
                'total': 3,
                'subject_collection_items': [
                  {
                    'id': '100$requestCount',
                    'title': '实时电影第$requestCount次',
                    'card_subtitle': '2026 / 中国大陆 / 剧情 / 导演甲 / 演员乙',
                    'rating': {'value': 8.8},
                    'pic': {'normal': 'https://img.example/a.jpg'},
                    'type': 'movie',
                  },
                  {
                    'id': '200$requestCount',
                    'title': '实时电影B$requestCount',
                    'card_subtitle': '2026 / 美国 / 科幻 / 导演丙 / 演员丁',
                    'rating': {'value': 8.5},
                    'pic': {'normal': 'https://img.example/b.jpg'},
                    'type': 'movie',
                  },
                ],
              }),
            );
          await req.response.close();
        });

        // 通过拦截器把豆瓣主机改写为本地测试服务器，验证每次请求都走实时网络而非缓存
        final dio = Dio();
        dio.interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              options.path = options.path.replaceFirst(
                'https://m.douban.com',
                'http://127.0.0.1:${server.port}',
              );
              handler.next(options);
            },
          ),
        );

        final svc = DoubanChartService(dio: dio);
        const def = ChartDefinition(
          key: 'hot_movie',
          title: '最近热门电影',
          group: ChartGroup.core,
          sourceLabel: '豆瓣实时热榜',
          rexxarIds: ['movie_real_time_hotest'],
        );

        final first = await svc.refreshChart(def, limit: 1);
        final second = await svc.refreshChart(def, limit: 1);

        expect(requestCount, 2);
        expect(first.length, 1);
        expect(second.length, 1);
        expect(first.first.title, '实时电影第1次');
        expect(second.first.title, '实时电影第2次');
      }, _RealHttpOverrides());
    });

    test('HotSearchService.fetchHotSearches always fetches live without memory TTL cache', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        var movieHits = 0;
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        server.listen((req) async {
          if (req.uri.path.contains('movie_real_time_hotest')) {
            movieHits++;
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..write(
                jsonEncode({
                  'subject_collection_items': [
                    {
                      'title': '热搜电影$movieHits',
                      'rating': {'value': 8.4},
                    },
                  ],
                }),
              );
          } else {
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..write(jsonEncode({'subject_collection_items': []}));
          }
          await req.response.close();
        });

        final dio = Dio();
        dio.interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              options.path = options.path
                  .replaceFirst(
                    'https://m.douban.com',
                    'http://127.0.0.1:${server.port}',
                  )
                  .replaceFirst(
                    'https://mesh.if.iqiyi.com',
                    'http://127.0.0.1:${server.port}',
                  );
              handler.next(options);
            },
          ),
        );

        final svc = HotSearchService(dio: dio);
        final snap1 = await svc.fetchHotSearches();
        final snap2 = await svc.fetchHotSearches();

        expect(movieHits, 2);
        expect(snap1.items.first.title, '热搜电影1');
        expect(snap2.items.first.title, '热搜电影2');
      }, _RealHttpOverrides());
    });

    test('MacCmsClient falls back to clean vod_blurb when vod_content is placeholder spam', () {
      const sampleJson = '''
      {
        "code": 1,
        "page": 1,
        "pagecount": 1,
        "total": 1,
        "list": [
          {
            "vod_id": 1002,
            "vod_name": "霸王别姬",
            "type_name": "剧情片",
            "vod_content": "<p>暂无内容暂无内容暂无内容</p>",
            "vod_blurb": "剧情简介：段小楼与程蝶衣&amp;ldquo;不疯魔不成活&amp;rdquo;。",
            "vod_play_from": "m3u8",
            "vod_play_url": "HD\$https://cdn.example.com/1.m3u8"
          }
        ]
      }
      ''';

      final parsed = MacCmsClient.parseResponsePayload(
        rawBody: sampleJson,
        sourceId: 1,
        sourceName: '测试源',
        nowMs: 1,
      );
      expect(parsed.records.length, 1);
      expect(
        parsed.records.first.video.summary,
        equals('段小楼与程蝶衣“不疯魔不成活”。'),
      );
      expect(
        HtmlCleaner.cleanSynopsis(parsed.records.first.video.summary),
        equals('段小楼与程蝶衣“不疯魔不成活”。'),
      );
    });
  });

  group('ImageCacheService static cache formatting', () {
    test('formats byte sizes cleanly for settings display', () {
      expect(ImageCacheService.formatBytes(0), '0 B');
      expect(ImageCacheService.formatBytes(512), '512 B');
      expect(ImageCacheService.formatBytes(1536), '1.5 KB');
      expect(ImageCacheService.formatBytes(12 * 1024 * 1024), '12.0 MB');
      expect(ImageCacheService.formatBytes(250 * 1024 * 1024), '250 MB');
    });
  });
}
