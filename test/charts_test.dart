import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:your_cinema/data/charts/chart_catalog.dart';
import 'package:your_cinema/services/douban_chart_service.dart';

void main() {
  group('Curated charts authentic data verification', () {
    test('curated_charts.json contains all defined charts with real items', () {
      final file = File('assets/data/curated_charts.json');
      expect(file.existsSync(), isTrue);
      final jsonMap = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      final charts = jsonMap['charts'] as Map<String, dynamic>;

      for (final def in ChartCatalog.all) {
        final items = charts[def.key] as List<dynamic>?;
        expect(
          items,
          isNotNull,
          reason: 'Missing chart ${def.key} (${def.title})',
        );
        expect(
          items!.length,
          greaterThanOrEqualTo(10),
          reason: 'Chart ${def.key} has too few items: ${items.length}',
        );
      }

      // 豆瓣 Top 250 必须包含完整 250 部
      final top250 = charts['douban_top250'] as List<dynamic>;
      expect(top250.length, 250);
      final first = top250.first as Map<String, dynamic>;
      expect(first['title'], '肖申克的救赎');
      expect(first['score'], isNotEmpty);
      expect(first['director'], isNotEmpty);
      expect(first['actors'], isNotEmpty);
      expect(first['coverUrl'], startsWith('http'));
    });

    test('parseRexxarItem parses card_subtitle metadata accurately', () {
      final entry = DoubanChartService.parseRexxarItem(
        chartKey: 'douban_top250',
        rank: 1,
        updatedAt: 1000,
        raw: {
          'id': '1292052',
          'title': '肖申克的救赎',
          'card_subtitle':
              '1994 / 美国 / 剧情 犯罪 / 弗兰克·德拉邦特 / 蒂姆·罗宾斯 摩根·弗里曼',
          'rating': {'value': 9.7},
          'pic': {'normal': 'https://img3.doubanio.com/test.jpg'},
          'description': '希望让人自由。',
          'type': 'movie',
        },
      );
      expect(entry, isNotNull);
      expect(entry!.year, '1994');
      expect(entry.region, '美国');
      expect(entry.genres, '剧情 犯罪');
      expect(entry.director, '弗兰克·德拉邦特');
      expect(entry.actors, '蒂姆·罗宾斯 摩根·弗里曼');
      expect(entry.score, '9.7');
    });
  });
}
