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
