class TextNormalizer {
  static final RegExp _noisePattern = RegExp(
    r'[\s·•:：\-—_~!！?？,，.。、;；\x27"“”‘’()（）\[\]【】《》<>/\\|@#%^&*+=`]+',
  );

  static String normalize(String input) {
    if (input.isEmpty) return '';
    return input.toLowerCase().replaceAll(_noisePattern, '').trim();
  }

  /// 去除常见画质/语言括号后缀，用于聚合不同源站的同一影片
  static String canonicalTitleKey(String title) {
    var cleaned = title
        .replaceAll(RegExp(r'[（(][^）)]*(国语|粤语|英语|中字|HD|BD|4K|1080P|修复|未删减|加长|蓝光|抢先)[^）)]*[）)]', caseSensitive: false), '')
        .trim();
    if (cleaned.isEmpty) cleaned = title;
    return normalize(cleaned);
  }
}

class HtmlCleaner {
  static final RegExp _tagRegex = RegExp(r'<[^>]*>', multiLine: true);
  static final RegExp _wsRegex = RegExp(r'\s+');

  static String strip(String? raw) {
    if (raw == null || raw.isEmpty) return '';
    return raw
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll(_tagRegex, ' ')
        .replaceAll(_wsRegex, ' ')
        .trim();
  }
}

class EpisodeItem {
  const EpisodeItem({
    required this.title,
    required this.url,
    required this.index,
  });

  final String title;
  final String url;
  final int index;

  bool get isHls => url.toLowerCase().contains('.m3u8');
  bool get isDirectVideo {
    final lower = url.toLowerCase();
    return lower.contains('.m3u8') ||
        lower.contains('.mp4') ||
        lower.contains('.mkv') ||
        lower.contains('.webm') ||
        lower.contains('.flv') ||
        lower.contains('.mov');
  }
}

class EpisodeParser {
  /// 解析苹果 CMS 播放地址格式：
  /// 线路间用 `$$$` 分隔，集数间用 `#` 分隔，名称与链接用 `$` 分隔。
  static List<EpisodeItem> parseSingleLine(String raw) {
    if (raw.trim().isEmpty) return const [];
    final segments = raw.split('#');
    final result = <EpisodeItem>[];
    for (final seg in segments) {
      final trimmed = seg.trim();
      if (trimmed.isEmpty) continue;
      final parts = trimmed.split(r'$');
      String title;
      String url;
      if (parts.length >= 2) {
        title = parts[0].trim();
        url = parts[1].trim();
      } else {
        title = '第${result.length + 1}集';
        url = parts[0].trim();
      }
      if (url.isEmpty ||
          (!url.startsWith('http://') && !url.startsWith('https://'))) {
        continue;
      }
      result.add(
        EpisodeItem(
          title: title.isEmpty ? '第${result.length + 1}集' : title,
          url: url,
          index: result.length,
        ),
      );
    }
    return result;
  }

  /// 将 `vod_play_from` + `vod_play_url` 拆分为多条可用播放线路（优先保留直连 m3u8/mp4 线路）
  static List<ParsedPlayLine> parsePlayGroups({
    required String playFromRaw,
    required String playUrlRaw,
    String downUrlRaw = '',
  }) {
    final froms = playFromRaw.trim().isEmpty
        ? ['默认线路']
        : playFromRaw.split(r'$$$');
    final urls = playUrlRaw.split(r'$$$');
    final downs = downUrlRaw.isEmpty ? const <String>[] : downUrlRaw.split(r'$$$');

    final parsed = <ParsedPlayLine>[];
    final count = urls.length;
    for (var i = 0; i < count; i++) {
      final rawUrl = urls[i].trim();
      if (rawUrl.isEmpty) continue;
      final episodes = parseSingleLine(rawUrl);
      if (episodes.isEmpty) continue;
      final from = (i < froms.length && froms[i].trim().isNotEmpty)
          ? froms[i].trim()
          : '线路${i + 1}';
      final down = i < downs.length ? downs[i].trim() : '';
      parsed.add(
        ParsedPlayLine(
          playFrom: from,
          playUrlRaw: rawUrl,
          downUrlRaw: down,
          episodes: episodes,
        ),
      );
    }

    // 优先把直连 m3u8/mp4 线路排在前面
    parsed.sort((a, b) {
      final aDirect = a.episodes.any((e) => e.isDirectVideo) ? 0 : 1;
      final bDirect = b.episodes.any((e) => e.isDirectVideo) ? 0 : 1;
      if (aDirect != bDirect) return aDirect.compareTo(bDirect);
      final aHls = a.episodes.any((e) => e.isHls) ? 0 : 1;
      final bHls = b.episodes.any((e) => e.isHls) ? 0 : 1;
      return aHls.compareTo(bHls);
    });

    return parsed;
  }
}

class ParsedPlayLine {
  const ParsedPlayLine({
    required this.playFrom,
    required this.playUrlRaw,
    required this.downUrlRaw,
    required this.episodes,
  });

  final String playFrom;
  final String playUrlRaw;
  final String downUrlRaw;
  final List<EpisodeItem> episodes;
}

class VideoSourceLine {
  const VideoSourceLine({
    this.id,
    required this.videoId,
    this.sourceId,
    required this.sourceName,
    required this.playFrom,
    required this.playUrlRaw,
    this.downUrlRaw = '',
    this.remoteVodId = '',
    this.speedLatencyMs,
    this.speedKbps,
    this.speedGrade = '',
    this.speedTestedAt,
    required this.updatedAt,
  });

  final int? id;
  final int videoId;
  final int? sourceId;
  final String sourceName;
  final String playFrom;
  final String playUrlRaw;
  final String downUrlRaw;
  final String remoteVodId;
  final int? speedLatencyMs;
  final int? speedKbps;
  final String speedGrade; // fast | medium | slow | failed | ''
  final int? speedTestedAt;
  final int updatedAt;

  List<EpisodeItem> get episodes => EpisodeParser.parseSingleLine(playUrlRaw);

  bool get hasSpeedResult => speedGrade.isNotEmpty;
  bool get isFailedSpeed => speedGrade == 'failed';

  /// 排序优先级：已测速且流畅（高带宽 + 低延迟） > 未测速直连 HLS > 未测速其他 > 不可用
  int get speedSortScore {
    if (speedGrade == 'failed') return -100000;
    if (speedGrade.isNotEmpty && speedLatencyMs != null && speedKbps != null) {
      final bwPts = speedKbps!.clamp(0, 12000) * 2;
      final latPenalty = speedLatencyMs!.clamp(0, 8000);
      return 10000 + bwPts - latPenalty;
    }
    final eps = episodes;
    if (eps.any((e) => e.isHls)) return 200;
    if (eps.any((e) => e.isDirectVideo)) return 100;
    return 0;
  }

  String get speedBadgeText {
    if (speedGrade == 'failed') return '不可用';
    if (speedLatencyMs == null) return '';
    final bw = speedKbps != null && speedKbps! > 0
        ? (speedKbps! >= 1024
            ? '${(speedKbps! / 1024).toStringAsFixed(1)}MB/s'
            : '${speedKbps!}KB/s')
        : '';
    return bw.isNotEmpty ? '${speedLatencyMs}ms · $bw' : '${speedLatencyMs}ms';
  }

  String get displayLabel {
    if (playFrom.isEmpty || playFrom == sourceName) return sourceName;
    return '$sourceName · $playFrom';
  }

  VideoSourceLine copyWithSpeed({
    int? videoId,
    int? speedLatencyMs,
    int? speedKbps,
    String? speedGrade,
    int? speedTestedAt,
  }) {
    return VideoSourceLine(
      id: id,
      videoId: videoId ?? this.videoId,
      sourceId: sourceId,
      sourceName: sourceName,
      playFrom: playFrom,
      playUrlRaw: playUrlRaw,
      downUrlRaw: downUrlRaw,
      remoteVodId: remoteVodId,
      speedLatencyMs: speedLatencyMs ?? this.speedLatencyMs,
      speedKbps: speedKbps ?? this.speedKbps,
      speedGrade: speedGrade ?? this.speedGrade,
      speedTestedAt: speedTestedAt ?? this.speedTestedAt,
      updatedAt: updatedAt,
    );
  }

  Map<String, Object?> toMap() => {
        if (id != null) 'id': id,
        'video_id': videoId,
        'source_id': sourceId,
        'source_name': sourceName,
        'play_from': playFrom,
        'play_url_raw': playUrlRaw,
        'down_url_raw': downUrlRaw,
        'remote_vod_id': remoteVodId,
        'speed_latency_ms': speedLatencyMs,
        'speed_kbps': speedKbps,
        'speed_grade': speedGrade,
        'speed_tested_at': speedTestedAt,
        'updated_at': updatedAt,
      };

  factory VideoSourceLine.fromMap(Map<String, Object?> map) {
    return VideoSourceLine(
      id: map['id'] as int?,
      videoId: (map['video_id'] as int?) ?? 0,
      sourceId: map['source_id'] as int?,
      sourceName: (map['source_name'] as String?) ?? '',
      playFrom: (map['play_from'] as String?) ?? '',
      playUrlRaw: (map['play_url_raw'] as String?) ?? '',
      downUrlRaw: (map['down_url_raw'] as String?) ?? '',
      remoteVodId: (map['remote_vod_id'] as String?) ?? '',
      speedLatencyMs: map['speed_latency_ms'] as int?,
      speedKbps: map['speed_kbps'] as int?,
      speedGrade: (map['speed_grade'] as String?) ?? '',
      speedTestedAt: map['speed_tested_at'] as int?,
      updatedAt: (map['updated_at'] as int?) ?? 0,
    );
  }
}

class VideoItem {
  const VideoItem({
    this.id,
    required this.normalizedKey,
    required this.title,
    this.subtitle = '',
    this.coverUrl = '',
    this.typeName = '',
    this.year = '',
    this.releaseDate = '',
    this.area = '',
    this.director = '',
    this.actors = '',
    this.remarks = '',
    this.score = '',
    this.doubanId = '',
    this.tags = '',
    this.summary = '',
    this.primarySourceName = '',
    this.inLibrary = false,
    required this.updatedAt,
    this.sources = const [],
  });

  final int? id;
  final String normalizedKey;
  final String title;
  final String subtitle;
  final String coverUrl;
  final String typeName;
  final String year;
  final String releaseDate;
  final String area;
  final String director;
  final String actors;
  final String remarks;
  final String score;
  final String doubanId;
  final String tags;
  final String summary;
  final String primarySourceName;
  final bool inLibrary;
  final int updatedAt;
  final List<VideoSourceLine> sources;

  String get displayDate {
    if (releaseDate.isNotEmpty) return releaseDate;
    return year;
  }

  List<String> get uniqueSourceNames {
    final names = <String>{};
    for (final line in sources) {
      if (line.sourceName.isNotEmpty) names.add(line.sourceName);
    }
    if (names.isEmpty && primarySourceName.isNotEmpty) {
      names.add(primarySourceName);
    }
    return names.toList();
  }

  VideoItem copyWith({
    int? id,
    String? normalizedKey,
    String? title,
    String? subtitle,
    String? coverUrl,
    String? typeName,
    String? year,
    String? releaseDate,
    String? area,
    String? director,
    String? actors,
    String? remarks,
    String? score,
    String? doubanId,
    String? tags,
    String? summary,
    String? primarySourceName,
    bool? inLibrary,
    int? updatedAt,
    List<VideoSourceLine>? sources,
  }) {
    return VideoItem(
      id: id ?? this.id,
      normalizedKey: normalizedKey ?? this.normalizedKey,
      title: title ?? this.title,
      subtitle: subtitle ?? this.subtitle,
      coverUrl: coverUrl ?? this.coverUrl,
      typeName: typeName ?? this.typeName,
      year: year ?? this.year,
      releaseDate: releaseDate ?? this.releaseDate,
      area: area ?? this.area,
      director: director ?? this.director,
      actors: actors ?? this.actors,
      remarks: remarks ?? this.remarks,
      score: score ?? this.score,
      doubanId: doubanId ?? this.doubanId,
      tags: tags ?? this.tags,
      summary: summary ?? this.summary,
      primarySourceName: primarySourceName ?? this.primarySourceName,
      inLibrary: inLibrary ?? this.inLibrary,
      updatedAt: updatedAt ?? this.updatedAt,
      sources: sources ?? this.sources,
    );
  }

  Map<String, Object?> toMap() => {
        if (id != null) 'id': id,
        'normalized_key': normalizedKey,
        'title': title,
        'subtitle': subtitle,
        'cover_url': coverUrl,
        'type_name': typeName,
        'year': year,
        'release_date': releaseDate,
        'area': area,
        'director': director,
        'actors': actors,
        'remarks': remarks,
        'score': score,
        'douban_id': doubanId,
        'tags': tags,
        'summary': summary,
        'primary_source_name': primarySourceName,
        'in_library': inLibrary ? 1 : 0,
        'updated_at': updatedAt,
      };

  factory VideoItem.fromMap(
    Map<String, Object?> map, {
    List<VideoSourceLine> sources = const [],
  }) {
    return VideoItem(
      id: map['id'] as int?,
      normalizedKey: (map['normalized_key'] as String?) ?? '',
      title: (map['title'] as String?) ?? '',
      subtitle: (map['subtitle'] as String?) ?? '',
      coverUrl: (map['cover_url'] as String?) ?? '',
      typeName: (map['type_name'] as String?) ?? '',
      year: (map['year'] as String?) ?? '',
      releaseDate: (map['release_date'] as String?) ?? '',
      area: (map['area'] as String?) ?? '',
      director: (map['director'] as String?) ?? '',
      actors: (map['actors'] as String?) ?? '',
      remarks: (map['remarks'] as String?) ?? '',
      score: (map['score'] as String?) ?? '',
      doubanId: (map['douban_id'] as String?) ?? '',
      tags: (map['tags'] as String?) ?? '',
      summary: (map['summary'] as String?) ?? '',
      primarySourceName: (map['primary_source_name'] as String?) ?? '',
      inLibrary: ((map['in_library'] as int?) ?? 1) == 1,
      updatedAt: (map['updated_at'] as int?) ?? 0,
      sources: sources,
    );
  }
}
