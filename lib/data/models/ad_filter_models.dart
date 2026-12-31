import 'dart:convert';

import 'video_models.dart';

/// 标识某个视频在特定片源及分集下的广告过滤规则归属
class HlsAdRuleTarget {
  const HlsAdRuleTarget({
    required this.videoTitle,
    required this.mediaUrl,
    this.sourceName = '',
    this.playFrom = '',
    this.episodeTitle = '',
    this.episodeIndex = 0,
  });

  final String videoTitle;
  final String mediaUrl;
  final String sourceName;
  final String playFrom;
  final String episodeTitle;
  final int episodeIndex;

  /// 标准化媒体地址键（保留 scheme + host + port + path，剥离易变 query 与 fragment）
  static String normalizeMediaUrlKey(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return '';
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      return trimmed.toLowerCase();
    }
    final portPart = uri.hasPort ? ':${uri.port}' : '';
    return '${uri.scheme.toLowerCase()}://${uri.host.toLowerCase()}$portPart${uri.path}';
  }

  /// 标准化片源键：同时纳入片源名称与播放线路标识，严格区分不同片源
  static String normalizeSourceKey({
    required String sourceName,
    required String playFrom,
    required String mediaUrl,
  }) {
    final sName = sourceName.trim().toLowerCase();
    final pFrom = playFrom.trim().toLowerCase();
    if (sName.isNotEmpty && pFrom.isNotEmpty) {
      return '$sName::$pFrom';
    }
    if (sName.isNotEmpty) return sName;
    if (pFrom.isNotEmpty) return pFrom;
    final uri = Uri.tryParse(mediaUrl.trim());
    return uri?.host.toLowerCase() ?? '';
  }

  static String normalizeEpisodeKey(String episodeTitle, int episodeIndex) {
    final cleaned = episodeTitle
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'\s+'), '');
    if (cleaned.isNotEmpty) return cleaned;
    return 'ep_$episodeIndex';
  }

  String get mediaUrlKey => normalizeMediaUrlKey(mediaUrl);

  String get videoKey {
    final k = TextNormalizer.canonicalTitleKey(videoTitle);
    return k.isNotEmpty ? k : mediaUrlKey;
  }

  String get sourceKey => normalizeSourceKey(
        sourceName: sourceName,
        playFrom: playFrom,
        mediaUrl: mediaUrl,
      );

  String get episodeKey => normalizeEpisodeKey(episodeTitle, episodeIndex);

  String get ruleKey {
    final v = videoKey;
    final s = sourceKey;
    if (v.isNotEmpty && s.isNotEmpty) {
      return '$v|$s|$episodeKey';
    }
    return mediaUrlKey;
  }
}

/// 持久化保存的广告片段摘要快照
class HlsSavedAdSegment {
  const HlsSavedAdSegment({
    required this.id,
    required this.startMs,
    required this.endMs,
    required this.segmentCount,
    required this.isAd,
    this.isManualOverride = false,
  });

  final String id;
  final int startMs;
  final int endMs;
  final int segmentCount;
  final bool isAd;
  final bool isManualOverride;

  Map<String, Object?> toMap() => {
        'id': id,
        'start_ms': startMs,
        'end_ms': endMs,
        'segment_count': segmentCount,
        'is_ad': isAd,
        'is_manual': isManualOverride,
      };

  factory HlsSavedAdSegment.fromMap(Map<String, Object?> map) {
    return HlsSavedAdSegment(
      id: (map['id'] as String?) ?? '',
      startMs: (map['start_ms'] as num?)?.toInt() ?? 0,
      endMs: (map['end_ms'] as num?)?.toInt() ?? 0,
      segmentCount: (map['segment_count'] as num?)?.toInt() ?? 0,
      isAd: (map['is_ad'] as bool?) ?? true,
      isManualOverride: (map['is_manual'] as bool?) ?? false,
    );
  }
}

/// 持久化在本地数据库中的单个「视频 + 片源 + 分集」广告过滤规则记录
class HlsAdFilterRule {
  const HlsAdFilterRule({
    required this.ruleKey,
    required this.videoKey,
    required this.videoTitle,
    required this.sourceKey,
    required this.sourceName,
    required this.playFrom,
    required this.episodeKey,
    required this.episodeTitle,
    required this.mediaUrlKey,
    required this.overrides,
    required this.segments,
    required this.updatedAt,
  });

  final String ruleKey;
  final String videoKey;
  final String videoTitle;
  final String sourceKey;
  final String sourceName;
  final String playFrom;
  final String episodeKey;
  final String episodeTitle;
  final String mediaUrlKey;

  /// segmentId -> true（标记为广告并过滤）| false（手动恢复为正片）
  final Map<String, bool> overrides;

  /// 保存时记录的片段摘要列表
  final List<HlsSavedAdSegment> segments;
  final int updatedAt;

  Map<String, Object?> toMap() => {
        'rule_key': ruleKey,
        'video_key': videoKey,
        'video_title': videoTitle,
        'source_key': sourceKey,
        'source_name': sourceName,
        'play_from': playFrom,
        'episode_key': episodeKey,
        'episode_title': episodeTitle,
        'media_url_key': mediaUrlKey,
        'overrides_json': jsonEncode(overrides),
        'segments_json': jsonEncode([for (final s in segments) s.toMap()]),
        'updated_at': updatedAt,
      };

  factory HlsAdFilterRule.fromMap(Map<String, Object?> map) {
    final overrides = <String, bool>{};
    final rawOverrides = (map['overrides_json'] as String?) ?? '';
    if (rawOverrides.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawOverrides);
        if (decoded is Map) {
          for (final entry in decoded.entries) {
            final k = entry.key.toString();
            final v = entry.value;
            if (v is bool) {
              overrides[k] = v;
            }
          }
        }
      } catch (_) {}
    }

    final segments = <HlsSavedAdSegment>[];
    final rawSegments = (map['segments_json'] as String?) ?? '';
    if (rawSegments.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawSegments);
        if (decoded is List) {
          for (final item in decoded) {
            if (item is Map) {
              segments.add(
                HlsSavedAdSegment.fromMap(item.cast<String, Object?>()),
              );
            }
          }
        }
      } catch (_) {}
    }

    return HlsAdFilterRule(
      ruleKey: (map['rule_key'] as String?) ?? '',
      videoKey: (map['video_key'] as String?) ?? '',
      videoTitle: (map['video_title'] as String?) ?? '',
      sourceKey: (map['source_key'] as String?) ?? '',
      sourceName: (map['source_name'] as String?) ?? '',
      playFrom: (map['play_from'] as String?) ?? '',
      episodeKey: (map['episode_key'] as String?) ?? '',
      episodeTitle: (map['episode_title'] as String?) ?? '',
      mediaUrlKey: (map['media_url_key'] as String?) ?? '',
      overrides: Map<String, bool>.unmodifiable(overrides),
      segments: List<HlsSavedAdSegment>.unmodifiable(segments),
      updatedAt: (map['updated_at'] as int?) ?? 0,
    );
  }
}
