enum MediaPlatform {
  miniprogram('小程序'),
  douban('豆瓣'),
  bangumi('Bangumi'),
  tmdb('TMDB'),
  trakt('Trakt'),
  letterboxd('Letterboxd');

  static const String defaultMiniprogramServer = 'https://animate.quhou.top';

  const MediaPlatform(this.label);
  final String label;

  static MediaPlatform fromString(String? raw) {
    return MediaPlatform.values.firstWhere(
      (e) => e.name == raw,
      orElse: () => MediaPlatform.douban,
    );
  }

  bool get needsToken =>
      this == MediaPlatform.miniprogram ||
      this == MediaPlatform.tmdb ||
      this == MediaPlatform.trakt;

  String get identifierLabel => switch (this) {
        MediaPlatform.miniprogram => '服务器地址',
        MediaPlatform.douban => '豆瓣 ID 或主页链接',
        MediaPlatform.bangumi => 'Bangumi 用户名',
        MediaPlatform.tmdb => 'TMDB 账号 ID 或片单 ID',
        MediaPlatform.trakt => 'Trakt 用户名',
        MediaPlatform.letterboxd => 'Letterboxd 用户名',
      };

  String get identifierHint => switch (this) {
        MediaPlatform.miniprogram => defaultMiniprogramServer,
        MediaPlatform.douban => '如 ahbei 或 douban.com/people/xxx/',
        MediaPlatform.bangumi => '如 sai',
        MediaPlatform.tmdb => '账号 ID 或 list:12345',
        MediaPlatform.trakt => '如 username',
        MediaPlatform.letterboxd => '如 username',
      };

  String get tokenLabel => switch (this) {
        MediaPlatform.miniprogram => '同步码',
        MediaPlatform.douban => 'Cookie（仅私密主页需填）',
        MediaPlatform.bangumi => '访问令牌（可选）',
        MediaPlatform.tmdb => '访问令牌',
        MediaPlatform.trakt => '应用 ID',
        MediaPlatform.letterboxd => '无需填写',
      };
}

class PlatformAccount {
  const PlatformAccount({
    this.id,
    required this.platform,
    required this.identifier,
    this.displayName = '',
    this.token = '',
    this.includeDoing = false,
    this.autoSync = true,
    this.enabled = true,
    this.lastSyncAt,
    this.lastStatus = '',
    required this.createdAt,
  });

  final int? id;
  final MediaPlatform platform;
  final String identifier;
  final String displayName;
  final String token;
  final bool includeDoing;
  final bool autoSync;
  final bool enabled;
  final int? lastSyncAt;
  final String lastStatus;
  final int createdAt;

  String get title {
    if (displayName.isNotEmpty) return displayName;
    if (platform == MediaPlatform.miniprogram) {
      final host = Uri.tryParse(identifier)?.host ?? '';
      return host.isNotEmpty ? '${platform.label} $host' : platform.label;
    }
    return '${platform.label} $identifier';
  }

  PlatformAccount copyWith({
    int? id,
    String? identifier,
    String? displayName,
    String? token,
    bool? includeDoing,
    bool? autoSync,
    bool? enabled,
    int? lastSyncAt,
    String? lastStatus,
  }) {
    return PlatformAccount(
      id: id ?? this.id,
      platform: platform,
      identifier: identifier ?? this.identifier,
      displayName: displayName ?? this.displayName,
      token: token ?? this.token,
      includeDoing: includeDoing ?? this.includeDoing,
      autoSync: autoSync ?? this.autoSync,
      enabled: enabled ?? this.enabled,
      lastSyncAt: lastSyncAt ?? this.lastSyncAt,
      lastStatus: lastStatus ?? this.lastStatus,
      createdAt: createdAt,
    );
  }

  Map<String, Object?> toMap() => {
        if (id != null) 'id': id,
        'platform': platform.name,
        'identifier': identifier,
        'display_name': displayName,
        'token': token,
        'include_doing': includeDoing ? 1 : 0,
        'auto_sync': autoSync ? 1 : 0,
        'enabled': enabled ? 1 : 0,
        'last_sync_at': lastSyncAt,
        'last_status': lastStatus,
        'created_at': createdAt,
      };

  factory PlatformAccount.fromMap(Map<String, Object?> map) {
    return PlatformAccount(
      id: map['id'] as int?,
      platform: MediaPlatform.fromString(map['platform'] as String?),
      identifier: (map['identifier'] as String?) ?? '',
      displayName: (map['display_name'] as String?) ?? '',
      token: (map['token'] as String?) ?? '',
      includeDoing: ((map['include_doing'] as int?) ?? 0) == 1,
      autoSync: ((map['auto_sync'] as int?) ?? 1) == 1,
      enabled: ((map['enabled'] as int?) ?? 1) == 1,
      lastSyncAt: map['last_sync_at'] as int?,
      lastStatus: (map['last_status'] as String?) ?? '',
      createdAt: (map['created_at'] as int?) ?? 0,
    );
  }
}

enum PlatformSyncItemStatus {
  pending('待匹配'),
  crawling('匹配中'),
  ready('已就绪'),
  notFound('暂无片源');

  const PlatformSyncItemStatus(this.label);
  final String label;

  static PlatformSyncItemStatus fromString(String? raw) {
    return PlatformSyncItemStatus.values.firstWhere(
      (e) => e.name == raw,
      orElse: () => PlatformSyncItemStatus.pending,
    );
  }
}

class PlatformSyncItem {
  const PlatformSyncItem({
    this.id,
    required this.accountId,
    required this.platform,
    required this.externalId,
    required this.title,
    this.originalTitle = '',
    this.year = '',
    this.releaseDate = '',
    this.coverUrl = '',
    this.score = '',
    this.director = '',
    this.actors = '',
    this.genres = '',
    this.mediaType = 'movie',
    this.syncStatus = PlatformSyncItemStatus.pending,
    this.matchedVideoId,
    this.fastestSourceName = '',
    this.fastestLatencyMs,
    this.fastestSpeedKbps,
    required this.addedAt,
    required this.updatedAt,
  });

  final int? id;
  final int accountId;
  final MediaPlatform platform;
  final String externalId;
  final String title;
  final String originalTitle;
  final String year;
  final String releaseDate;
  final String coverUrl;
  final String score;
  final String director;
  final String actors;
  final String genres;
  final String mediaType;
  final PlatformSyncItemStatus syncStatus;
  final int? matchedVideoId;
  final String fastestSourceName;
  final int? fastestLatencyMs;
  final int? fastestSpeedKbps;
  final int addedAt;
  final int updatedAt;

  String get fastestSummary {
    if (fastestSourceName.isEmpty) return '';
    if (fastestSpeedKbps != null && fastestSpeedKbps! > 0) {
      final bw = fastestSpeedKbps! >= 1024
          ? '${(fastestSpeedKbps! / 1024).toStringAsFixed(1)}MB/s'
          : '${fastestSpeedKbps!}KB/s';
      return '$fastestSourceName $bw';
    }
    if (fastestLatencyMs != null && fastestLatencyMs! < 9999) {
      return '$fastestSourceName ${fastestLatencyMs}ms';
    }
    return fastestSourceName;
  }

  PlatformSyncItem copyWith({
    int? id,
    PlatformSyncItemStatus? syncStatus,
    int? matchedVideoId,
    String? fastestSourceName,
    int? fastestLatencyMs,
    int? fastestSpeedKbps,
    int? updatedAt,
  }) {
    return PlatformSyncItem(
      id: id ?? this.id,
      accountId: accountId,
      platform: platform,
      externalId: externalId,
      title: title,
      originalTitle: originalTitle,
      year: year,
      releaseDate: releaseDate,
      coverUrl: coverUrl,
      score: score,
      director: director,
      actors: actors,
      genres: genres,
      mediaType: mediaType,
      syncStatus: syncStatus ?? this.syncStatus,
      matchedVideoId: matchedVideoId ?? this.matchedVideoId,
      fastestSourceName: fastestSourceName ?? this.fastestSourceName,
      fastestLatencyMs: fastestLatencyMs ?? this.fastestLatencyMs,
      fastestSpeedKbps: fastestSpeedKbps ?? this.fastestSpeedKbps,
      addedAt: addedAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, Object?> toMap() => {
        if (id != null) 'id': id,
        'account_id': accountId,
        'platform': platform.name,
        'external_id': externalId,
        'title': title,
        'original_title': originalTitle,
        'year': year,
        'release_date': releaseDate,
        'cover_url': coverUrl,
        'score': score,
        'director': director,
        'actors': actors,
        'genres': genres,
        'media_type': mediaType,
        'sync_status': syncStatus.name,
        'matched_video_id': matchedVideoId,
        'fastest_source_name': fastestSourceName,
        'fastest_latency_ms': fastestLatencyMs,
        'fastest_speed_kbps': fastestSpeedKbps,
        'added_at': addedAt,
        'updated_at': updatedAt,
      };

  factory PlatformSyncItem.fromMap(Map<String, Object?> map) {
    return PlatformSyncItem(
      id: map['id'] as int?,
      accountId: (map['account_id'] as int?) ?? 0,
      platform: MediaPlatform.fromString(map['platform'] as String?),
      externalId: (map['external_id'] as String?) ?? '',
      title: (map['title'] as String?) ?? '',
      originalTitle: (map['original_title'] as String?) ?? '',
      year: (map['year'] as String?) ?? '',
      releaseDate: (map['release_date'] as String?) ?? '',
      coverUrl: (map['cover_url'] as String?) ?? '',
      score: (map['score'] as String?) ?? '',
      director: (map['director'] as String?) ?? '',
      actors: (map['actors'] as String?) ?? '',
      genres: (map['genres'] as String?) ?? '',
      mediaType: (map['media_type'] as String?) ?? 'movie',
      syncStatus: PlatformSyncItemStatus.fromString(map['sync_status'] as String?),
      matchedVideoId: map['matched_video_id'] as int?,
      fastestSourceName: (map['fastest_source_name'] as String?) ?? '',
      fastestLatencyMs: map['fastest_latency_ms'] as int?,
      fastestSpeedKbps: map['fastest_speed_kbps'] as int?,
      addedAt: (map['added_at'] as int?) ?? 0,
      updatedAt: (map['updated_at'] as int?) ?? 0,
    );
  }
}
