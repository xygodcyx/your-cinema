enum ChartGroup {
  core('榜单'),
  overseas('海外'),
  styles('片单');

  const ChartGroup(this.label);
  final String label;
}

class ChartDefinition {
  const ChartDefinition({
    required this.key,
    required this.title,
    required this.group,
    required this.sourceLabel,
    this.rexxarIds = const [],
    this.recommendTag,
    this.recommendSort = 'U',
    this.recommendScoreRange,
    this.doubanChartType,
  });

  final String key;
  final String title;
  final ChartGroup group;
  final String sourceLabel;
  final List<String> rexxarIds;
  final String? recommendTag;
  final String recommendSort;
  final String? recommendScoreRange;
  final int? doubanChartType;

  bool get supportsLiveFetch =>
      rexxarIds.isNotEmpty || (recommendTag?.trim().isNotEmpty ?? false);
}

class ChartEntry {
  const ChartEntry({
    this.id,
    required this.chartKey,
    required this.rank,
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
    this.quote = '',
    this.mediaType = 'movie',
    required this.updatedAt,
  });

  final int? id;
  final String chartKey;
  final int rank;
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
  final String quote;
  final String mediaType;
  final int updatedAt;

  String get displayDate => releaseDate.isNotEmpty ? releaseDate : year;

  Map<String, Object?> toMap() => {
        if (id != null) 'id': id,
        'chart_key': chartKey,
        'rank': rank,
        'douban_id': doubanId,
        'title': title,
        'cover_url': coverUrl,
        'score': score,
        'year': year,
        'release_date': releaseDate,
        'region': region,
        'genres': genres,
        'director': director,
        'actors': actors,
        'quote': quote,
        'media_type': mediaType,
        'updated_at': updatedAt,
      };

  factory ChartEntry.fromMap(Map<String, Object?> map) {
    return ChartEntry(
      id: map['id'] as int?,
      chartKey: (map['chart_key'] as String?) ?? '',
      rank: (map['rank'] as int?) ?? 0,
      doubanId: (map['douban_id'] as String?) ?? '',
      title: (map['title'] as String?) ?? '',
      coverUrl: (map['cover_url'] as String?) ?? '',
      score: (map['score'] as String?) ?? '',
      year: (map['year'] as String?) ?? '',
      releaseDate: (map['release_date'] as String?) ?? '',
      region: (map['region'] as String?) ?? '',
      genres: (map['genres'] as String?) ?? '',
      director: (map['director'] as String?) ?? '',
      actors: (map['actors'] as String?) ?? '',
      quote: (map['quote'] as String?) ?? '',
      mediaType: (map['media_type'] as String?) ?? 'movie',
      updatedAt: (map['updated_at'] as int?) ?? 0,
    );
  }

  factory ChartEntry.fromSeedJson(
    String chartKey,
    Map<String, dynamic> json,
    int updatedAt,
  ) {
    return ChartEntry(
      chartKey: chartKey,
      rank: (json['rank'] as num?)?.toInt() ?? 0,
      doubanId: (json['doubanId'] ?? '').toString(),
      title: (json['title'] ?? '').toString(),
      coverUrl: (json['coverUrl'] ?? '').toString(),
      score: (json['score'] ?? '').toString(),
      year: (json['year'] ?? '').toString(),
      releaseDate: (json['releaseDate'] ?? '').toString(),
      region: (json['region'] ?? '').toString(),
      genres: (json['genres'] ?? '').toString(),
      director: (json['director'] ?? '').toString(),
      actors: (json['actors'] ?? '').toString(),
      quote: (json['quote'] ?? '').toString(),
      mediaType: (json['mediaType'] ?? 'movie').toString(),
      updatedAt: updatedAt,
    );
  }
}
