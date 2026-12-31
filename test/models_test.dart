import 'package:flutter_test/flutter_test.dart';
import 'package:your_cinema/data/models/source_models.dart';
import 'package:your_cinema/data/models/video_models.dart';

void main() {
  group('TextNormalizer & EpisodeParser', () {
    test('canonicalTitleKey strips language/quality suffix and punctuation', () {
      expect(
        TextNormalizer.canonicalTitleKey('肖申克的救赎（国语版）'),
        equals(TextNormalizer.canonicalTitleKey('肖申克的救赎')),
      );
      expect(
        TextNormalizer.canonicalTitleKey('蝙蝠侠：黑暗骑士 (4K修复)'),
        equals('蝙蝠侠黑暗骑士'),
      );
    });

    test('parsePlayGroups splits lines and sorts direct HLS first', () {
      final groups = EpisodeParser.parsePlayGroups(
        playFromRaw: r'webplay$$$hnm3u8',
        playUrlRaw:
            r'正片$https://example.com/share/abc$$$第1集$https://cdn.example.com/1.m3u8#第2集$https://cdn.example.com/2.m3u8',
      );
      expect(groups.length, 2);
      expect(groups.first.playFrom, 'hnm3u8');
      expect(groups.first.episodes.length, 2);
      expect(groups.first.episodes.first.title, '第1集');
      expect(groups.first.episodes.first.isHls, isTrue);
    });

    test('HtmlCleaner removes HTML tags and entities', () {
      expect(
        HtmlCleaner.strip('<p>希望让人&nbsp;自由。</p><br/>'),
        equals('希望让人 自由。'),
      );
    });

    test('CollectSource import/export roundtrip', () {
      final src = PresetSources.defaults().first;
      final restored = CollectSource.fromImportJson(
        Map<String, dynamic>.from(src.toExportJson()),
      );
      expect(restored.name, src.name);
      expect(restored.apiUrl, src.apiUrl);
      expect(restored.priority, src.priority);
    });
  });
}
