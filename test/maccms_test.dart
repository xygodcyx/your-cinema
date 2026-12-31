import 'package:flutter_test/flutter_test.dart';
import 'package:your_cinema/data/models/source_models.dart';
import 'package:your_cinema/services/maccms_client.dart';

void main() {
  group('MacCmsClient parser (JSON & XML)', () {
    test('buildRequestUri preserves at/json path and appends params', () {
      final src = CollectSource(
        name: 'Test',
        apiUrl: 'https://example.com/api.php/provide/vod/',
        createdAt: 0,
      );
      final uri = MacCmsClient.buildRequestUri(src, keyword: '肖申克', page: 2);
      expect(uri.queryParameters['ac'], 'detail');
      expect(uri.queryParameters['at'], 'json');
      expect(uri.queryParameters['wd'], '肖申克');
      expect(uri.queryParameters['pg'], '2');
    });

    test('parseResponsePayload parses MacCMS JSON with metadata and lines', () {
      const sampleJson = r'''
      {
        "code": 1,
        "page": 1,
        "pagecount": 3,
        "total": 42,
        "list": [
          {
            "vod_id": 1001,
            "vod_name": "肖申克的救赎",
            "vod_sub": "刺激1995",
            "vod_pic": "https://img.example.com/p1.jpg",
            "type_name": "剧情片",
            "vod_year": "1994",
            "vod_pubdate": "1994-09-10",
            "vod_area": "美国",
            "vod_director": "弗兰克·德拉邦特",
            "vod_actor": "蒂姆·罗宾斯,摩根·弗里曼",
            "vod_remarks": "HD中字",
            "vod_douban_score": "9.7",
            "vod_douban_id": 1292052,
            "vod_content": "<p>希望让人自由。</p>",
            "vod_play_from": "hnm3u8$$$web",
            "vod_play_url": "HD$https://cdn.example.com/s.m3u8$$$HD$https://cdn.example.com/share"
          }
        ]
      }
      ''';

      final parsed = MacCmsClient.parseResponsePayload(
        rawBody: sampleJson,
        sourceId: 1,
        sourceName: '红牛资源',
        nowMs: 123456,
      );

      expect(parsed.total, 42);
      expect(parsed.pageCount, 3);
      expect(parsed.records.length, 1);
      final rec = parsed.records.first;
      expect(rec.video.title, '肖申克的救赎');
      expect(rec.video.releaseDate, '1994-09-10');
      expect(rec.video.director, '弗兰克·德拉邦特');
      expect(rec.video.actors, '蒂姆·罗宾斯,摩根·弗里曼');
      expect(rec.video.summary, '希望让人自由。');
      expect(rec.lines.length, 2);
      expect(rec.lines.first.sourceName, '红牛资源');
      expect(rec.lines.first.playFrom, 'hnm3u8');
    });

    test('parseResponsePayload parses MacCMS XML fallback cleanly', () {
      const sampleXml = '''
      <?xml version="1.0" encoding="utf-8"?>
      <rss version="5.1">
        <list page="1" pagecount="1" recordcount="1">
          <video>
            <id>88</id>
            <name><![CDATA[千与千寻]]></name>
            <type>动画片</type>
            <pic>https://img.example.com/q.jpg</pic>
            <year>2001</year>
            <area>日本</area>
            <director>宫崎骏</director>
            <actor>柊瑠美</actor>
            <note>BD中字</note>
            <des><![CDATA[<p>少女千寻误入神灵世界</p>]]></des>
            <dl>
              <dd flag="m3u8"><![CDATA[正片\$https://cdn.example.com/q.m3u8]]></dd>
            </dl>
          </video>
        </list>
      </rss>
      ''';

      final parsed = MacCmsClient.parseResponsePayload(
        rawBody: sampleXml,
        sourceId: 2,
        sourceName: 'XML源',
        nowMs: 123456,
      );

      expect(parsed.records.length, 1);
      expect(parsed.records.first.video.title, '千与千寻');
      expect(parsed.records.first.video.director, '宫崎骏');
      expect(parsed.records.first.lines.first.episodes.first.url,
          'https://cdn.example.com/q.m3u8');
    });
  });
}
