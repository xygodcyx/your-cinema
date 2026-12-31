import 'chart_models.dart';
import 'video_models.dart';

/// 影人姓名拆分与匹配工具（兼容 ` / `、`、`、逗号、分号及空格分隔）
class PersonNameUtils {
  static final RegExp _cjkNameRegex = RegExp(r'[\u4e00-\u9fa5·]');

  static List<String> splitNames(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return const [];
    final normalizedSeparators = text
        .replaceAll('／', '/')
        .replaceAll('，', ',')
        .replaceAll('；', ';')
        .replaceAll('、', '/')
        .replaceAll('|', '/');
    final roughParts = normalizedSeparators.split(RegExp(r'\s*(?:/|,|;|\n)\s*'));
    final out = <String>[];
    final seen = <String>{};
    void addName(String value) {
      final name = value.trim();
      if (name.isEmpty) return;
      final key = TextNormalizer.normalize(name);
      if (key.isEmpty || seen.contains(key)) return;
      seen.add(key);
      out.add(name);
    }

    for (final rough in roughParts) {
      final part = rough.trim();
      if (part.isEmpty) continue;
      final doubleSpaceParts = part.split(RegExp(r'\s{2,}'));
      for (final chunk in doubleSpaceParts) {
        final value = chunk.trim();
        if (value.isEmpty) continue;
        final tokens = value.split(RegExp(r'\s+'));
        if (tokens.length <= 1) {
          addName(value);
          continue;
        }
        final allCjkLike = tokens.every(
          (t) => _cjkNameRegex.hasMatch(t),
        );
        if (allCjkLike) {
          for (final token in tokens) {
            addName(token);
          }
        } else {
          addName(value);
        }
      }
    }
    return out;
  }

  static bool matchesPerson(String rawNames, String personName) {
    final target = TextNormalizer.normalize(personName);
    if (target.isEmpty) return false;
    return splitNames(rawNames).any(
      (name) => TextNormalizer.normalize(name) == target,
    );
  }
}

/// 影片演职员条目（导演 / 演员）
class CelebrityCredit {
  const CelebrityCredit({
    this.id = '',
    required this.name,
    this.latinName = '',
    this.avatarUrl = '',
    this.character = '',
    this.simpleCharacter = '',
    this.roles = const [],
    this.category = '',
    this.title = '',
  });

  final String id;
  final String name;
  final String latinName;
  final String avatarUrl;
  final String character; // 完整角色描述，如「演员 Actor (饰 xxx)」
  final String simpleCharacter; // 「饰 xxx」
  final List<String> roles; // 职业身份：演员 / 导演 / 编剧...
  final String category; // 本条演职员分类：演员 / 导演
  final String title;

  bool get hasRemoteId => id.trim().isNotEmpty;

  bool get isDirector =>
      category.contains('导演') ||
      simpleCharacter.contains('导演') ||
      character.startsWith('导演');

  bool get isActor =>
      category.contains('演员') ||
      simpleCharacter.contains('演员') ||
      simpleCharacter.contains('饰') ||
      character.contains('饰 ') ||
      character.contains('演员');

  String get displayRole {
    final simple = simpleCharacter.trim();
    if (simple.isNotEmpty) return simple;
    final role = category.trim();
    if (role.isNotEmpty) return role;
    if (roles.isNotEmpty) return roles.first;
    if (isDirector) return '导演';
    if (isActor) return '演员';
    return '';
  }

  String get initials {
    final clean = name.trim();
    if (clean.isEmpty) return '影';
    return clean.substring(0, 1);
  }

  static List<String> rolesFromTitle(String title) {
    final raw = title.split(RegExp(r'[（(]')).first.trim();
    if (raw.isEmpty) return const [];
    return raw
        .split(RegExp(r'\s+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
  }

  /// 无演职员接口/离线时，用影片元数据里的导演与主演文本生成演员表
  static List<CelebrityCredit> fallbackFromMetadata({
    required String director,
    required String actors,
  }) {
    final out = <CelebrityCredit>[];
    final seen = <String>{};
    void add(String name, String category) {
      final key = '${TextNormalizer.normalize(name)}|$category';
      if (seen.contains(key)) return;
      seen.add(key);
      out.add(
        CelebrityCredit(
          name: name,
          category: category,
          character: category,
          simpleCharacter: category,
          roles: [category],
        ),
      );
    }

    for (final name in PersonNameUtils.splitNames(director)) {
      add(name, '导演');
    }
    for (final name in PersonNameUtils.splitNames(actors)) {
      add(name, '演员');
    }
    return out;
  }

  Map<String, Object?> toMap() => {
        'id': id,
        'name': name,
        'latin_name': latinName,
        'avatar_url': avatarUrl,
        'character': character,
        'simple_character': simpleCharacter,
        'roles': roles,
        'category': category,
        'title': title,
      };

  factory CelebrityCredit.fromMap(Map<String, Object?> map) {
    return CelebrityCredit(
      id: (map['id'] ?? '').toString(),
      name: (map['name'] ?? '').toString(),
      latinName: (map['latin_name'] ?? '').toString(),
      avatarUrl: (map['avatar_url'] ?? '').toString(),
      character: (map['character'] ?? '').toString(),
      simpleCharacter: (map['simple_character'] ?? '').toString(),
      roles: [
        for (final r in (map['roles'] as List? ?? const [])) r.toString(),
      ],
      category: (map['category'] ?? '').toString(),
      title: (map['title'] ?? '').toString(),
    );
  }
}

class CelebrityInfoItem {
  const CelebrityInfoItem({required this.label, required this.value});

  final String label;
  final String value;
}

/// 影人详细资料
class CelebrityDetail {
  const CelebrityDetail({
    required this.id,
    required this.name,
    this.latinName = '',
    this.avatarUrl = '',
    this.shortInfo = '',
    this.url = '',
    this.roles = const [],
    this.info = const [],
  });

  final String id;
  final String name;
  final String latinName;
  final String avatarUrl;
  final String shortInfo;
  final String url;
  final List<String> roles;
  final List<CelebrityInfoItem> info;
}

/// 影人作品条目（支持按演员 / 导演角色归类）
class CelebrityWork {
  const CelebrityWork({
    required this.doubanId,
    required this.title,
    this.coverUrl = '',
    this.score = '',
    this.year = '',
    this.releaseDate = '',
    this.region = '',
    this.genres = '',
    this.director = '',
    this.actors = '',
    this.mediaType = 'movie',
    this.roles = const [],
    this.localVideoId,
    this.cardSubtitle = '',
  });

  final String doubanId;
  final String title;
  final String coverUrl;
  final String score;
  final String year;
  final String releaseDate;
  final String region;
  final String genres;
  final String director;
  final String actors;
  final String mediaType;
  final List<String> roles;
  final int? localVideoId;
  final String cardSubtitle;

  bool get isActing => roles.any(
        (r) => r.contains('演员') || r.contains('饰') || r == '配音',
      );

  bool get isDirecting => roles.any((r) => r.contains('导演'));

  String get roleLabel => roles.where((e) => e.trim().isNotEmpty).join(' / ');

  String get displayDate => releaseDate.isNotEmpty ? releaseDate : year;

  String get dedupeKey =>
      doubanId.trim().isNotEmpty ? 'douban:${doubanId.trim()}' : 'title:${TextNormalizer.canonicalTitleKey(title)}';

  CelebrityWork copyWith({
    List<String>? roles,
    int? localVideoId,
  }) {
    return CelebrityWork(
      doubanId: doubanId,
      title: title,
      coverUrl: coverUrl,
      score: score,
      year: year,
      releaseDate: releaseDate,
      region: region,
      genres: genres,
      director: director,
      actors: actors,
      mediaType: mediaType,
      roles: roles ?? this.roles,
      localVideoId: localVideoId ?? this.localVideoId,
      cardSubtitle: cardSubtitle,
    );
  }

  ChartEntry toChartEntry() {
    return ChartEntry(
      chartKey: '',
      rank: 0,
      doubanId: doubanId,
      title: title,
      coverUrl: coverUrl,
      score: score,
      year: year,
      releaseDate: releaseDate,
      region: region,
      genres: genres,
      director: director,
      actors: actors,
      mediaType: mediaType,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
  }
}

/// 演员 / 导演分类聚合项
class CelebrityPersonSummary {
  const CelebrityPersonSummary({
    required this.name,
    required this.works,
    required this.isActor,
    required this.isDirector,
  });

  final String name;
  final List<CelebrityWork> works;
  final bool isActor;
  final bool isDirector;

  int get workCount => works.length;

  List<String> get roleLabels => [
        if (isActor) '演员',
        if (isDirector) '导演',
      ];
}
