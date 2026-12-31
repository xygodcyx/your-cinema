import 'package:flutter_test/flutter_test.dart';
import 'package:your_cinema/services/download_manager.dart';
import 'package:your_cinema/ui/pages/library_page.dart';

void main() {
  group('LibraryFilter 片库全分类统一筛选', () {
    test('支持中文子串、忽略标点、拼音全拼与首字母匹配', () {
      expect(
        LibraryFilter.matches('哈利波特', ['哈利·波特与魔法石', '暴风资源']),
        isTrue,
      );
      expect(
        LibraryFilter.matches('hlbt', ['哈利·波特与魔法石']),
        isTrue,
      );
      expect(
        LibraryFilter.matches('shaqiu', ['沙丘3', '金鹰资源']),
        isTrue,
      );
      expect(
        LibraryFilter.matches('暴风', ['复仇者联盟5', '暴风资源']),
        isTrue,
      );
      expect(
        LibraryFilter.matches('流浪地球', ['肖申克的救赎', '360 资源']),
        isFalse,
      );
      expect(
        LibraryFilter.matches('', ['任意片名']),
        isTrue,
      );
    });

    test('片库 5 个分类包含独立的追片分类且每个分类都有清晰搜索提示', () {
      expect(
        LibrarySection.values.map((e) => e.label).toList(),
        ['已存', '追片', '想看', '历史', '下载'],
      );
      for (final s in LibrarySection.values) {
        expect(s.searchHint.startsWith('搜索'), isTrue);
      }
    });
  });

  group('DownloadManager.formatEnqueuedMessage 下载提示文案清洗', () {
    test('过滤 TC / HD中字 / 正片等源站代号，仅展示资源名和真实集名', () {
      expect(
        DownloadManager.formatEnqueuedMessage(
          videoTitle: '复仇者联盟5',
          episodeTitle: 'TC',
        ),
        '已加入下载 复仇者联盟5',
      );
      expect(
        DownloadManager.formatEnqueuedMessage(
          videoTitle: '肖申克的救赎',
          episodeTitle: 'HD中字',
        ),
        '已加入下载 肖申克的救赎',
      );
      expect(
        DownloadManager.formatEnqueuedMessage(
          videoTitle: '美顺与长生',
          episodeTitle: '第1集',
        ),
        '已加入下载 美顺与长生 第1集',
      );
      expect(
        DownloadManager.formatEnqueuedMessage(
          videoTitle: '哈利·波特与魔法石',
          episodeTitle: '第1集',
          addedCount: 4,
        ),
        '已加入下载 哈利·波特与魔法石 (4 集)',
      );
    });
  });
}
