import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:your_cinema/data/charts/chart_catalog.dart';
import 'package:your_cinema/services/douban_chart_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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

      // 哲思分类具备在线标签推荐配置且静态兜底完整
      final philosophyDef = ChartCatalog.byKey('philosophy');
      expect(philosophyDef, isNotNull);
      expect(philosophyDef!.supportsLiveFetch, isTrue);
      expect(philosophyDef.recommendTag, isNotEmpty);
      final philosophy = charts['philosophy'] as List<dynamic>;
      expect(philosophy.length, greaterThanOrEqualTo(30));
    });

    test('DoubanChartService loads all 33 static charts via Isolate without closure capture error', () async {
      final svc = DoubanChartService();

      // 并发触发首次静态快照加载，验证共享 _loadingStatic 时不会因捕获 this 导致 Isolate.run 失败
      final concurrent = await Future.wait([
        svc.loadStaticChart('philosophy'),
        svc.loadStaticChart('douban_top250', limit: 15),
        svc.loadStaticChart('mind_bending'),
      ]);
      expect(concurrent[0].length, greaterThanOrEqualTo(30));
      expect(concurrent[1].length, 15);
      expect(concurrent[2].length, greaterThanOrEqualTo(10));

      for (final def in ChartCatalog.all) {
        final items = await svc.loadStaticChart(def.key);
        expect(
          items.length,
          greaterThanOrEqualTo(10),
          reason: 'Static fallback failed for ${def.key} (${def.title})',
        );
      }

      final all = await svc.loadAllStaticEntries();
      expect(all.length, greaterThan(1000));
    });

    test('parseRexxarItem parses card_subtitle and map comment accurately', () {
      final entry = DoubanChartService.parseRexxarItem(
        chartKey: 'philosophy',
        rank: 1,
        updatedAt: 1000,
        raw: {
          'id': '1292064',
          'title': '楚门的世界',
          'card_subtitle': '1998 / 美国 / 剧情 科幻 / 彼得·威尔 / 金·凯瑞 劳拉·琳妮',
          'rating': {'value': 9.4},
          'pic': {'normal': 'https://img3.doubanio.com/test.jpg'},
          'comment': {
            'comment': '如果再也不能见到你，祝你早安，午安和晚安。',
            'id': '123',
          },
          'type': 'movie',
        },
      );
      expect(entry, isNotNull);
      expect(entry!.year, '1998');
      expect(entry.region, '美国');
      expect(entry.genres, '剧情 科幻');
      expect(entry.director, '彼得·威尔');
      expect(entry.actors, '金·凯瑞 劳拉·琳妮');
      expect(entry.score, '9.4');
      expect(entry.quote, '如果再也不能见到你，祝你早安，午安和晚安。');
    });
  });
}
