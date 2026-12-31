import 'package:flutter_test/flutter_test.dart';
import 'package:your_cinema/data/models/celebrity_models.dart';
import 'package:your_cinema/data/models/chart_models.dart';
import 'package:your_cinema/data/models/video_models.dart';
import 'package:your_cinema/services/celebrity_service.dart';

void main() {
  group('Celebrity models & parsing', () {
    test('splits person names and matches normalized names', () {
      expect(
        PersonNameUtils.splitNames('蒂姆·罗宾斯 摩根·弗里曼'),
        ['蒂姆·罗宾斯', '摩根·弗里曼'],
      );
      expect(
        PersonNameUtils.splitNames('弗兰克·德拉邦特 / 克里斯托弗·诺兰'),
        ['弗兰克·德拉邦特', '克里斯托弗·诺兰'],
      );
      expect(
        PersonNameUtils.splitNames('Frank Darabont'),
        ['Frank Darabont'],
      );
      expect(
        PersonNameUtils.matchesPerson('蒂姆·罗宾斯 摩根·弗里曼', '蒂姆·罗宾斯'),
        isTrue,
      );
    });

    test('parses subject credits into directors and actors', () {
      final credits = CelebrityService.parseCreditsResponse({
        'items': [
          {
            'id': '1047973',
            'name': '弗兰克·德拉邦特',
            'latin_name': 'Frank Darabont',
            'avatar': {
              'normal': 'https://img.example/frank.jpg',
            },
            'character': '导演 Director',
            'simple_character': '导演',
            'roles': ['编剧', '导演'],
            'category': '导演',
          },
          {
            'id': '1054521',
            'name': '蒂姆·罗宾斯',
            'avatar': {'normal': 'https://img.example/tim.jpg'},
            'character': '演员 Actor (饰 安迪·杜佛兰)',
            'simple_character': '饰 安迪·杜佛兰',
            'roles': ['演员', '导演'],
            'category': '演员',
          },
        ],
      });
      expect(credits.length, 2);
      expect(credits[0].isDirector, isTrue);
      expect(credits[0].isActor, isFalse);
      expect(credits[0].avatarUrl, 'https://img.example/frank.jpg');
      expect(credits[1].isActor, isTrue);
      expect(credits[1].displayRole, '饰 安迪·杜佛兰');
      expect(credits[1].hasRemoteId, isTrue);
    });

    test('parses celebrity detail and works page with role classification', () {
      final detail = CelebrityService.parseCelebrityDetail(
        {
          'id': '27253735',
          'title': '弗兰克·德拉邦特',
          'latin_title': 'Frank Darabont',
          'cover_img': {'url': 'https://img.example/avatar.jpg'},
          'extra': {
            'short_info': '编剧 导演 制片人 / 肖申克的救赎 绿里奇迹',
            'info': [
              ['性别', '男'],
              ['出生日期', '1959年1月28日'],
              ['出生地', '法国,杜省,蒙贝利亚尔'],
            ],
          },
          'url': 'https://www.douban.com/personage/27253735',
        },
        fallbackId: '1047973',
      );
      expect(detail, isNotNull);
      expect(detail!.id, '1047973');
      expect(detail.name, '弗兰克·德拉邦特');
      expect(detail.roles, ['编剧', '导演', '制片人']);
      expect(detail.info.length, 3);
      expect(detail.avatarUrl, 'https://img.example/avatar.jpg');

      final page = CelebrityService.parseWorksResponse({
        'start': 0,
        'count': 2,
        'total': 55,
        'works': [
          {
            'roles': ['导演', '编剧'],
            'work': {
              'id': '1292052',
              'title': '肖申克的救赎',
              'pic': {'normal': 'https://img.example/poster.jpg'},
              'rating': {'value': 9.7},
              'year': '1994',
              'card_subtitle': '1994 / 美国 / 剧情 犯罪 / 弗兰克·德拉邦特 / 蒂姆·罗宾斯 摩根·弗里曼',
              'genres': ['剧情', '犯罪'],
              'directors': [
                {'name': '弗兰克·德拉邦特'},
              ],
              'actors': [
                {'name': '蒂姆·罗宾斯'},
                {'name': '摩根·弗里曼'},
              ],
              'type': 'movie',
            },
          },
          {
            'roles': ['演员 - 配音'],
            'work': {
              'id': '1000001',
              'title': '配音作品',
              'rating': {'value': 8.5},
              'year': '2020',
              'type': 'movie',
            },
          },
        ],
      });
      expect(page.works.length, 2);
      expect(page.total, 55);
      expect(page.hasMore, isTrue);
      expect(page.works[0].isDirecting, isTrue);
      expect(page.works[0].isActing, isFalse);
      expect(page.works[0].toChartEntry().doubanId, '1292052');
      expect(page.works[1].isActing, isTrue);
      expect(page.works[1].region, isEmpty);
    });

    test('builds people index and filters works by actor/director', () {
      const entries = [
        ChartEntry(
          chartKey: 'test',
          rank: 1,
          doubanId: '1292052',
          title: '肖申克的救赎',
          year: '1994',
          director: '弗兰克·德拉邦特',
          actors: '蒂姆·罗宾斯 摩根·弗里曼',
          updatedAt: 1,
        ),
        ChartEntry(
          chartKey: 'test',
          rank: 2,
          doubanId: '1000002',
          title: '导演作品',
          year: '2001',
          director: '弗兰克·德拉邦特',
          actors: '其他演员',
          updatedAt: 1,
        ),
      ];
      final index = CelebrityService.buildPeopleIndex(
        chartEntries: entries,
        libraryVideos: const [
          VideoItem(
            id: 7,
            normalizedKey: 'test',
            title: '本地影片',
            director: '弗兰克·德拉邦特',
            actors: '蒂姆·罗宾斯',
            year: '2024',
            updatedAt: 1,
          ),
        ],
      );
      final tim = index.firstWhere((p) => p.name == '蒂姆·罗宾斯');
      final frank = index.firstWhere((p) => p.name == '弗兰克·德拉邦特');
      expect(tim.isActor, isTrue);
      expect(tim.isDirector, isFalse);
      expect(tim.works.length, 2);
      expect(tim.works.any((w) => w.localVideoId == 7), isTrue);
      expect(frank.isDirector, isTrue);
      expect(frank.works.length, 3);

      final actingWorks = frank.works.where((w) => w.isActing).toList();
      final directingWorks = frank.works.where((w) => w.isDirecting).toList();
      expect(actingWorks, isEmpty);
      expect(directingWorks.length, 3);
    });
  });
}
