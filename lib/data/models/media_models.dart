import 'dart:convert';

import 'video_models.dart';

class WatchHistoryEntry {
  const WatchHistoryEntry({
    this.id,
    required this.videoId,
    required this.videoTitle,
    this.coverUrl = '',
    this.sourceName = '',
    this.episodeIndex = 0,
    this.episodeTitle = '',
    this.playUrl = '',
    this.positionMs = 0,
    this.durationMs = 0,
    required this.watchedAt,
  });

  final int? id;
  final int videoId;
  final String videoTitle;
  final String coverUrl;
  final String sourceName;
  final int episodeIndex;
  final String episodeTitle;
  final String playUrl;
  final int positionMs;
  final int durationMs;
  final int watchedAt;

  double get progress =>
      durationMs > 0 ? (positionMs / durationMs).clamp(0.0, 1.0) : 0.0;

  Map<String, Object?> toMap() => {
        if (id != null) 'id': id,
        'video_id': videoId,
        'video_title': videoTitle,
        'cover_url': coverUrl,
        'source_name': sourceName,
        'episode_index': episodeIndex,
        'episode_title': episodeTitle,
        'play_url': playUrl,
        'position_ms': positionMs,
        'duration_ms': durationMs,
        'watched_at': watchedAt,
      };

  factory WatchHistoryEntry.fromMap(Map<String, Object?> map) {
    return WatchHistoryEntry(
      id: map['id'] as int?,
      videoId: (map['video_id'] as int?) ?? 0,
      videoTitle: (map['video_title'] as String?) ?? '',
      coverUrl: (map['cover_url'] as String?) ?? '',
      sourceName: (map['source_name'] as String?) ?? '',
      episodeIndex: (map['episode_index'] as int?) ?? 0,
      episodeTitle: (map['episode_title'] as String?) ?? '',
      playUrl: (map['play_url'] as String?) ?? '',
      positionMs: (map['position_ms'] as int?) ?? 0,
      durationMs: (map['duration_ms'] as int?) ?? 0,
      watchedAt: (map['watched_at'] as int?) ?? 0,
    );
  }
}

class FavoriteEntry {
  const FavoriteEntry({
    this.id,
    required this.uniqueKey,
    this.videoId,
    this.doubanId = '',
    required this.title,
    this.coverUrl = '',
    this.score = '',
    this.year = '',
    this.director = '',
    this.actors = '',
    required this.addedAt,
  });

  final int? id;
  final String uniqueKey;
  final int? videoId;
  final String doubanId;
  final String title;
  final String coverUrl;
  final String score;
  final String year;
  final String director;
  final String actors;
  final int addedAt;

  Map<String, Object?> toMap() => {
        if (id != null) 'id': id,
        'unique_key': uniqueKey,
        'video_id': videoId,
        'douban_id': doubanId,
        'title': title,
        'cover_url': coverUrl,
        'score': score,
        'year': year,
        'director': director,
        'actors': actors,
        'added_at': addedAt,
      };

  factory FavoriteEntry.fromMap(Map<String, Object?> map) {
    return FavoriteEntry(
      id: map['id'] as int?,
      uniqueKey: (map['unique_key'] as String?) ?? '',
      videoId: map['video_id'] as int?,
      doubanId: (map['douban_id'] as String?) ?? '',
      title: (map['title'] as String?) ?? '',
      coverUrl: (map['cover_url'] as String?) ?? '',
      score: (map['score'] as String?) ?? '',
      year: (map['year'] as String?) ?? '',
      director: (map['director'] as String?) ?? '',
      actors: (map['actors'] as String?) ?? '',
      addedAt: (map['added_at'] as int?) ?? 0,
    );
  }
}

enum DownloadStatus {
  queued,
  downloading,
  paused,
  completed,
  failed;

  static DownloadStatus fromString(String? value) {
    return DownloadStatus.values.firstWhere(
      (e) => e.name == value,
      orElse: () => DownloadStatus.queued,
    );
  }

  String get label => switch (this) {
        DownloadStatus.queued => '等待中',
        DownloadStatus.downloading => '下载中',
        DownloadStatus.paused => '已暂停',
        DownloadStatus.completed => '已完成',
        DownloadStatus.failed => '失败',
      };
}

class DownloadTask {
  const DownloadTask({
    this.id,
    required this.taskKey,
    this.videoId,
    required this.videoTitle,
    this.coverUrl = '',
    required this.episodeTitle,
    required this.sourceName,
    required this.sourceUrl,
    required this.mediaFormat,
    required this.localPath,
    required this.status,
    this.progress = 0.0,
    this.downloadedBytes = 0,
    this.totalBytes = 0,
    this.completedSegments = 0,
    this.totalSegments = 0,
    this.errorMessage = '',
    required this.createdAt,
    required this.updatedAt,
  });

  final int? id;
  final String taskKey;
  final int? videoId;
  final String videoTitle;
  final String coverUrl;
  final String episodeTitle;
  final String sourceName;
  final String sourceUrl;
  final String mediaFormat; // mp4 | hls
  final String localPath;
  final DownloadStatus status;
  final double progress;
  final int downloadedBytes;
  final int totalBytes;
  final int completedSegments;
  final int totalSegments;
  final String errorMessage;
  final int createdAt;
  final int updatedAt;

  DownloadTask copyWith({
    int? id,
    String? localPath,
    DownloadStatus? status,
    double? progress,
    int? downloadedBytes,
    int? totalBytes,
    int? completedSegments,
    int? totalSegments,
    String? errorMessage,
    int? updatedAt,
  }) {
    return DownloadTask(
      id: id ?? this.id,
      taskKey: taskKey,
      videoId: videoId,
      videoTitle: videoTitle,
      coverUrl: coverUrl,
      episodeTitle: episodeTitle,
      sourceName: sourceName,
      sourceUrl: sourceUrl,
      mediaFormat: mediaFormat,
      localPath: localPath ?? this.localPath,
      status: status ?? this.status,
      progress: progress ?? this.progress,
      downloadedBytes: downloadedBytes ?? this.downloadedBytes,
      totalBytes: totalBytes ?? this.totalBytes,
      completedSegments: completedSegments ?? this.completedSegments,
      totalSegments: totalSegments ?? this.totalSegments,
      errorMessage: errorMessage ?? this.errorMessage,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, Object?> toMap() => {
        if (id != null) 'id': id,
        'task_key': taskKey,
        'video_id': videoId,
        'video_title': videoTitle,
        'cover_url': coverUrl,
        'episode_title': episodeTitle,
        'source_name': sourceName,
        'source_url': sourceUrl,
        'media_format': mediaFormat,
        'local_path': localPath,
        'status': status.name,
        'progress': progress,
        'downloaded_bytes': downloadedBytes,
        'total_bytes': totalBytes,
        'completed_segments': completedSegments,
        'total_segments': totalSegments,
        'error_message': errorMessage,
        'created_at': createdAt,
        'updated_at': updatedAt,
      };

  factory DownloadTask.fromMap(Map<String, Object?> map) {
    return DownloadTask(
      id: map['id'] as int?,
      taskKey: (map['task_key'] as String?) ?? '',
      videoId: map['video_id'] as int?,
      videoTitle: (map['video_title'] as String?) ?? '',
      coverUrl: (map['cover_url'] as String?) ?? '',
      episodeTitle: (map['episode_title'] as String?) ?? '',
      sourceName: (map['source_name'] as String?) ?? '',
      sourceUrl: (map['source_url'] as String?) ?? '',
      mediaFormat: (map['media_format'] as String?) ?? 'mp4',
      localPath: (map['local_path'] as String?) ?? '',
      status: DownloadStatus.fromString(map['status'] as String?),
      progress: ((map['progress'] as num?) ?? 0).toDouble(),
      downloadedBytes: (map['downloaded_bytes'] as int?) ?? 0,
      totalBytes: (map['total_bytes'] as int?) ?? 0,
      completedSegments: (map['completed_segments'] as int?) ?? 0,
      totalSegments: (map['total_segments'] as int?) ?? 0,
      errorMessage: (map['error_message'] as String?) ?? '',
      createdAt: (map['created_at'] as int?) ?? 0,
      updatedAt: (map['updated_at'] as int?) ?? 0,
    );
  }
}

class LibraryStats {
  const LibraryStats({
    required this.videoCount,
    required this.sourceLineCount,
    required this.chartItemCount,
    required this.downloadCount,
  });

  final int videoCount;
  final int sourceLineCount;
  final int chartItemCount;
  final int downloadCount;
}

/// 连载剧集自动追更下载订阅规则
class SeriesAutoDownloadRule {
  const SeriesAutoDownloadRule({
    this.id,
    required this.groupKey,
    this.videoId,
    required this.videoTitle,
    this.coverUrl = '',
    required this.sourceName,
    this.playFrom = '',
    this.sourceApiUrl = '',
    this.remoteVodId = '',
    this.lastEpisodeCount = 0,
    this.lastEpisodeTitle = '',
    this.knownEpisodeTitles = const [],
    this.remarks = '',
    this.enabled = true,
    this.completed = false,
    this.lastCheckedAt = 0,
    this.lastUpdatedAt = 0,
    required this.createdAt,
  });

  final int? id;
  final String groupKey;
  final int? videoId;
  final String videoTitle;
  final String coverUrl;
  final String sourceName;
  final String playFrom;
  final String sourceApiUrl;
  final String remoteVodId;
  final int lastEpisodeCount;
  final String lastEpisodeTitle;
  final List<String> knownEpisodeTitles;
  final String remarks;
  final bool enabled;
  final bool completed;
  final int lastCheckedAt;
  final int lastUpdatedAt;
  final int createdAt;

  static final RegExp _completedFullCountRegex = RegExp(
    r'(?:全|共)\s*\d+\s*[集话期話]',
  );
  static final RegExp _ongoingKeywordRegex = RegExp(
    r'(更新至|更至|更新第|连载|更新中|每周)',
  );
  static final RegExp _singleEpRemarksRegex = RegExp(
    r'^第?\s*\d+\s*[集话期話]$',
  );
  static final RegExp _movieQualityRemarksRegex = RegExp(
    r'(?:^|\b)(hd|bd|tc|ts|cam|4k|1080p|正片|枪版|蓝光|未删减|中字|国语)(?:\b|$)',
    caseSensitive: false,
  );
  static final RegExp _episodeNumRegex = RegExp(
    r'(?:第\s*)?0*(\d+)\s*(?:[集话期話]|$)',
  );
  static final RegExp _episodeWithStorySubtitleRegex = RegExp(
    r'^(?:第\s*\d+\s*[集话期話]|(?:ep|e)\s*\d+)\s+(.+)$',
    caseSensitive: false,
  );
  static final RegExp _prefixedTrailerRegex = RegExp(
    r'^(?:第\s*\d+\s*[集话期話]|(?:ep|e)\s*\d+|下集)\s*[-:：\s]*(?:先导|终极|定档|首支|首曝|官方|正式|国际版?|中字|高清|超清|抢先|正片|HD|TC|BD|4K|1080P)?\s*(?:预告片?|抢先看|花絮|片花|先导片?|特辑|宣传片|彩蛋|pv\s*\d*|cm\s*\d*|trailer|teaser|preview)\s*(?:\d+|[a-z])?$',
    caseSensitive: false,
  );
  static final RegExp _standaloneTrailerKeywordRegex = RegExp(
    r'(?:预告片?|先导片|先导预告|先导特辑|片花|花絮|宣传片|宣发片|制作特辑|终极特辑|特辑|抢先看|彩蛋|\bpv\s*\d*\b|\bcm\s*\d*\b|\btrailer\b|\bteaser\b|\bpreview\b)',
    caseSensitive: false,
  );
  static final RegExp _purePrecursorRegex = RegExp(r'^先导\s*\d*$');
  static final RegExp _upcomingRemarksRegex = RegExp(
    r'(?:待上映|未上映|即将上映|暂未上映|待播|未播)',
  );
  static final RegExp _cleanSourceTagRemarksRegex = RegExp(
    r'^(?:tc|ts|hd|bd|cam|hc|scr|dvd|4k|2k|1080p|720p|480p|蓝光|超清|高清|标清|抢先版?|枪版|正片|中字|国语|粤语|英语|未删减|原盘|hd中字|bd中字|tc中字|tc国语|hd国语|bd国语|国语中字|中英双字|双语|m3u8|[a-z]{1,6}\d*)$',
    caseSensitive: false,
  );

  /// 判断单条剧集/播放项标题是否为预告片、花絮、先导片或 PV 等非正片内容
  static bool isTrailerEpisodeTitle(String title) {
    final t = title.trim();
    if (t.isEmpty) return false;
    if (_prefixedTrailerRegex.hasMatch(t)) return true;

    // 避免误伤「第01集 命运的预告」这类带正常剧情副标题的正片分集
    final storyMatch = _episodeWithStorySubtitleRegex.firstMatch(t);
    if (storyMatch != null) {
      final sub = storyMatch.group(1)!.trim();
      return _prefixedTrailerRegex.hasMatch('下集$sub');
    }

    if (_purePrecursorRegex.hasMatch(t)) return true;
    return _standaloneTrailerKeywordRegex.hasMatch(t);
  }

  /// 判断影片备注是否表明「仅预告 / 待上映」
  static bool isTrailerOnlyRemarks(String remarks) {
    final r = remarks.trim();
    if (r.isEmpty) return false;
    if (_upcomingRemarksRegex.hasMatch(r)) return true;
    if (_ongoingKeywordRegex.hasMatch(r)) return false;
    if (isCompletedRemarks(r)) return false;
    if (_singleEpRemarksRegex.hasMatch(r)) return false;
    return isTrailerEpisodeTitle(r);
  }

  /// 判断一组播放列表是否仅包含预告片（或单条占位条目但备注明确标为预告/待上映）
  static bool isTrailerOnlyEpisodes(
    List<EpisodeItem> episodes, {
    String remarks = '',
  }) {
    if (episodes.isEmpty) return isTrailerOnlyRemarks(remarks);
    if (episodes.every((e) => isTrailerEpisodeTitle(e.title))) return true;
    if (episodes.length == 1 && isTrailerOnlyRemarks(remarks)) return true;
    return false;
  }

  /// 过滤出非预告片的正片/正剧条目
  static List<EpisodeItem> filterNonTrailerEpisodes(
    List<EpisodeItem> episodes, {
    String remarks = '',
  }) {
    if (isTrailerOnlyEpisodes(episodes, remarks: remarks)) return const [];
    return [
      for (final e in episodes)
        if (!isTrailerEpisodeTitle(e.title)) e,
    ];
  }

  /// 是否暂无已绑定片源
  bool get isPendingSource => sourceName.trim().isEmpty;

  /// 是否仅包含预告片（尚未上映/无正片）
  bool get isTrailerOnly {
    final nonEmptyKnown = knownEpisodeTitles
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (nonEmptyKnown.isNotEmpty) {
      if (nonEmptyKnown.every(isTrailerEpisodeTitle)) return true;
      if (nonEmptyKnown.length == 1 && isTrailerOnlyRemarks(remarks)) {
        return true;
      }
      return false;
    }
    if (lastEpisodeTitle.trim().isNotEmpty) {
      if (isTrailerEpisodeTitle(lastEpisodeTitle)) return true;
      if (lastEpisodeCount <= 1 && isTrailerOnlyRemarks(remarks)) {
        return true;
      }
      return false;
    }
    return isTrailerOnlyRemarks(remarks);
  }

  /// 实际完结态（仅预告片条目绝不视为已完结，兼容旧库残留数据自愈）
  bool get isEffectivelyCompleted => completed && !isTrailerOnly;

  /// 最新一集真实正片集名（跳过末尾预告/花絮）
  String get latestRealEpisodeTitle {
    if (isTrailerOnly) return '';
    for (var i = knownEpisodeTitles.length - 1; i >= 0; i--) {
      final t = knownEpisodeTitles[i].trim();
      if (t.isNotEmpty && !isTrailerEpisodeTitle(t)) return t;
    }
    final fallback = lastEpisodeTitle.trim();
    if (fallback.isNotEmpty && !isTrailerEpisodeTitle(fallback)) {
      return fallback;
    }
    return '';
  }

  /// 真实正片集数（排除预告/花絮）
  int get realEpisodeCount {
    if (isTrailerOnly) return 0;
    if (knownEpisodeTitles.isNotEmpty) {
      return knownEpisodeTitles
          .where((e) => e.trim().isNotEmpty && !isTrailerEpisodeTitle(e))
          .length;
    }
    return lastEpisodeCount;
  }

  /// 判断单条备注是否适合展示（剔除 TC / HD中字 / 正片 / 待上线 / 预告 等噪音或重复状态词）
  static String cleanDisplayRemarks(String remarks) {
    final r = remarks.trim();
    if (r.isEmpty) return '';
    if (r == '待上线' || r == '待上映' || isTrailerOnlyRemarks(r)) return '';
    if (_cleanSourceTagRemarksRegex.hasMatch(r)) return '';
    if (!RegExp(r'[集话期話全共更连完]').hasMatch(r) &&
        _movieQualityRemarksRegex.hasMatch(r)) {
      return '';
    }
    return r;
  }

  /// 判断当前备注是否已明确完结
  static bool isCompletedRemarks(String remarks) {
    final r = remarks.trim();
    if (r.isEmpty) return false;
    if (_ongoingKeywordRegex.hasMatch(r)) return false;
    if (r.contains('完结') || r.contains('全集')) return true;
    return _completedFullCountRegex.hasMatch(r);
  }

  /// 判断影片是否属于连载中的剧集 / 动漫 / 综艺（排除电影与已明确完结剧集）
  static bool isOngoingSeries({
    required String remarks,
    String typeName = '',
    int episodeCount = 0,
  }) {
    final r = remarks.trim();
    final t = typeName.trim();
    if (isCompletedRemarks(r)) return false;
    if (isTrailerOnlyRemarks(r)) return false;
    if (_ongoingKeywordRegex.hasMatch(r)) return true;
    if (_singleEpRemarksRegex.hasMatch(r)) return true;
    if (episodeCount >= 2) {
      // 多集且未标完结的默认允许追更（排除极少数把上下集标为正片的情况）
      return true;
    }
    if (t.contains('剧') ||
        t.contains('动漫') ||
        t.contains('番') ||
        t.contains('综艺')) {
      if (r.isEmpty || !_movieQualityRemarksRegex.hasMatch(r)) {
        return true;
      }
    }
    return false;
  }

  /// 标准化单集标识（如 `第02集`、`第2集`、`02` 均归一为 `ep:2`，日期期号保留原值）
  static String normalizeEpisodeIdentity(String title) {
    final t = title.trim().toLowerCase();
    if (t.isEmpty) return '';
    if (!RegExp(r'\d{6,}').hasMatch(t)) {
      final m = _episodeNumRegex.firstMatch(t);
      if (m != null) {
        return 'ep:${m.group(1)}';
      }
    }
    return t.replaceAll(RegExp(r'\s+'), '');
  }

  static int? extractEpisodeNumber(String title) {
    final t = title.trim();
    if (t.isEmpty || RegExp(r'\d{6,}').hasMatch(t)) return null;
    final m = _episodeNumRegex.firstMatch(t);
    return m != null ? int.tryParse(m.group(1)!) : null;
  }

  /// 对比最新远端剧集列表与已记录剧集，仅返回真正新增的最新正片集（自动过滤预告/花絮）
  static List<EpisodeItem> detectNewEpisodes({
    required List<EpisodeItem> latestEpisodes,
    required List<String> knownTitles,
    required int lastEpisodeCount,
  }) {
    if (latestEpisodes.isEmpty) return const [];

    // 仅统计已记录的真实正片集，避免先前记录的「预告」「第3集预告」阻断真正的正片入列
    final knownRealTitles = knownTitles
        .map((k) => k.trim())
        .where((k) => k.isNotEmpty && !isTrailerEpisodeTitle(k))
        .toList();
    final knownIds = knownRealTitles
        .map(normalizeEpisodeIdentity)
        .where((s) => s.isNotEmpty)
        .toSet();

    var maxKnownNum = 0;
    for (final k in knownRealTitles) {
      final n = extractEpisodeNumber(k);
      if (n != null && n > maxKnownNum) maxKnownNum = n;
    }
    final effectiveLastCount =
        knownTitles.isNotEmpty ? knownRealTitles.length : lastEpisodeCount;
    if (maxKnownNum == 0 && effectiveLastCount > 0) {
      maxKnownNum = effectiveLastCount;
    }

    final result = <EpisodeItem>[];
    var realIdx = 0;
    for (final ep in latestEpisodes) {
      if (isTrailerEpisodeTitle(ep.title)) continue;
      final currentRealIdx = realIdx++;
      final id = normalizeEpisodeIdentity(ep.title);
      if (id.isNotEmpty && knownIds.contains(id)) continue;

      final epNum = extractEpisodeNumber(ep.title);
      if (epNum != null) {
        if (epNum > maxKnownNum) {
          result.add(ep);
        }
      } else if (currentRealIdx >= effectiveLastCount) {
        result.add(ep);
      }
    }
    return result;
  }

  SeriesAutoDownloadRule copyWith({
    int? id,
    int? videoId,
    String? coverUrl,
    String? sourceName,
    String? playFrom,
    String? sourceApiUrl,
    String? remoteVodId,
    int? lastEpisodeCount,
    String? lastEpisodeTitle,
    List<String>? knownEpisodeTitles,
    String? remarks,
    bool? enabled,
    bool? completed,
    int? lastCheckedAt,
    int? lastUpdatedAt,
  }) {
    return SeriesAutoDownloadRule(
      id: id ?? this.id,
      groupKey: groupKey,
      videoId: videoId ?? this.videoId,
      videoTitle: videoTitle,
      coverUrl: coverUrl ?? this.coverUrl,
      sourceName: sourceName ?? this.sourceName,
      playFrom: playFrom ?? this.playFrom,
      sourceApiUrl: sourceApiUrl ?? this.sourceApiUrl,
      remoteVodId: remoteVodId ?? this.remoteVodId,
      lastEpisodeCount: lastEpisodeCount ?? this.lastEpisodeCount,
      lastEpisodeTitle: lastEpisodeTitle ?? this.lastEpisodeTitle,
      knownEpisodeTitles: knownEpisodeTitles ?? this.knownEpisodeTitles,
      remarks: remarks ?? this.remarks,
      enabled: enabled ?? this.enabled,
      completed: completed ?? this.completed,
      lastCheckedAt: lastCheckedAt ?? this.lastCheckedAt,
      lastUpdatedAt: lastUpdatedAt ?? this.lastUpdatedAt,
      createdAt: createdAt,
    );
  }

  Map<String, Object?> toMap() => {
        if (id != null) 'id': id,
        'group_key': groupKey,
        'video_id': videoId,
        'video_title': videoTitle,
        'cover_url': coverUrl,
        'source_name': sourceName,
        'play_from': playFrom,
        'source_api_url': sourceApiUrl,
        'remote_vod_id': remoteVodId,
        'last_episode_count': lastEpisodeCount,
        'last_episode_title': lastEpisodeTitle,
        'known_episode_titles': jsonEncode(knownEpisodeTitles),
        'remarks': remarks,
        'enabled': enabled ? 1 : 0,
        'completed': completed ? 1 : 0,
        'last_checked_at': lastCheckedAt,
        'last_updated_at': lastUpdatedAt,
        'created_at': createdAt,
      };

  factory SeriesAutoDownloadRule.fromMap(Map<String, Object?> map) {
    var known = const <String>[];
    final rawKnown = (map['known_episode_titles'] as String?) ?? '';
    if (rawKnown.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawKnown);
        if (decoded is List) {
          known = decoded.map((e) => e.toString()).toList();
        }
      } catch (_) {}
    }
    return SeriesAutoDownloadRule(
      id: map['id'] as int?,
      groupKey: (map['group_key'] as String?) ?? '',
      videoId: map['video_id'] as int?,
      videoTitle: (map['video_title'] as String?) ?? '',
      coverUrl: (map['cover_url'] as String?) ?? '',
      sourceName: (map['source_name'] as String?) ?? '',
      playFrom: (map['play_from'] as String?) ?? '',
      sourceApiUrl: (map['source_api_url'] as String?) ?? '',
      remoteVodId: (map['remote_vod_id'] as String?) ?? '',
      lastEpisodeCount: (map['last_episode_count'] as int?) ?? 0,
      lastEpisodeTitle: (map['last_episode_title'] as String?) ?? '',
      knownEpisodeTitles: known,
      remarks: (map['remarks'] as String?) ?? '',
      enabled: ((map['enabled'] as int?) ?? 1) == 1,
      completed: ((map['completed'] as int?) ?? 0) == 1,
      lastCheckedAt: (map['last_checked_at'] as int?) ?? 0,
      lastUpdatedAt: (map['last_updated_at'] as int?) ?? 0,
      createdAt: (map['created_at'] as int?) ?? 0,
    );
  }
}
