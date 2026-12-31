import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

class PublicComment {
  const PublicComment({
    required this.videoKey,
    required this.source,
    required this.author,
    this.avatarUrl = '',
    this.ratingStars = 0,
    required this.content,
    this.likes = 0,
    this.createdText = '',
    this.kind = 'short',
    this.title = '',
    this.externalId = '',
    required this.fetchedAt,
  });

  final String videoKey;
  final String source; // 豆瓣 | B站
  final String author;
  final String avatarUrl;
  final int ratingStars; // 0..5 (0 = 无评分)
  final String content;
  final int likes;
  final String createdText;
  final String kind; // short | long
  final String title; // 长评标题
  final String externalId; // 长评远端 ID（用于按需加载完整全文）
  final int fetchedAt;

  bool get isLong => kind == 'long';

  PublicComment copyWith({
    String? content,
    int? fetchedAt,
  }) {
    return PublicComment(
      videoKey: videoKey,
      source: source,
      author: author,
      avatarUrl: avatarUrl,
      ratingStars: ratingStars,
      content: content ?? this.content,
      likes: likes,
      createdText: createdText,
      kind: kind,
      title: title,
      externalId: externalId,
      fetchedAt: fetchedAt ?? this.fetchedAt,
    );
  }

  Map<String, Object?> toMap() => {
        'video_key': videoKey,
        'source': source,
        'author': author,
        'avatar_url': avatarUrl,
        'rating_stars': ratingStars,
        'content': content,
        'likes': likes,
        'created_text': createdText,
        'kind': kind,
        'title': title,
        'external_id': externalId,
        'fetched_at': fetchedAt,
      };

  factory PublicComment.fromMap(Map<String, Object?> map) {
    return PublicComment(
      videoKey: (map['video_key'] as String?) ?? '',
      source: (map['source'] as String?) ?? '',
      author: (map['author'] as String?) ?? '',
      avatarUrl: (map['avatar_url'] as String?) ?? '',
      ratingStars: (map['rating_stars'] as int?) ?? 0,
      content: (map['content'] as String?) ?? '',
      likes: (map['likes'] as int?) ?? 0,
      createdText: (map['created_text'] as String?) ?? '',
      kind: (map['kind'] as String?) ?? 'short',
      title: (map['title'] as String?) ?? '',
      externalId: (map['external_id'] as String?) ?? '',
      fetchedAt: (map['fetched_at'] as int?) ?? 0,
    );
  }
}

enum DanmakuMode {
  scroll,
  top,
  bottom;

  int get code => switch (this) {
        DanmakuMode.scroll => 1,
        DanmakuMode.top => 5,
        DanmakuMode.bottom => 4,
      };

  static DanmakuMode fromCode(int code) {
    if (code == 5) return DanmakuMode.top;
    if (code == 4) return DanmakuMode.bottom;
    return DanmakuMode.scroll;
  }
}

class DanmakuItem {
  const DanmakuItem({
    required this.timeMs,
    required this.text,
    this.mode = DanmakuMode.scroll,
    this.colorValue = 0xFFFFFFFF,
    this.source = '',
  });

  final int timeMs;
  final String text;
  final DanmakuMode mode;
  final int colorValue;
  final String source; // B站 | 爱奇艺 | 腾讯 | 芒果

  /// 紧凑编码：每条一行 `timeMs\tmodeCode\tcolorHex\tsource\ttext`
  static Uint8List encodeCompressed(List<DanmakuItem> items) {
    final buf = StringBuffer();
    for (final d in items) {
      final safeText = d.text.replaceAll('\n', ' ').replaceAll('\t', ' ').trim();
      if (safeText.isEmpty) continue;
      buf
        ..write(d.timeMs)
        ..write('\t')
        ..write(d.mode.code)
        ..write('\t')
        ..write((d.colorValue & 0xFFFFFF).toRadixString(16))
        ..write('\t')
        ..write(d.source)
        ..write('\t')
        ..writeln(safeText);
    }
    return Uint8List.fromList(gzip.encode(utf8.encode(buf.toString())));
  }

  static List<DanmakuItem> decodeCompressed(Uint8List bytes) {
    if (bytes.isEmpty) return const [];
    final raw = utf8.decode(gzip.decode(bytes), allowMalformed: true);
    final lines = const LineSplitter().convert(raw);
    final out = <DanmakuItem>[];
    for (final line in lines) {
      if (line.isEmpty) continue;
      final parts = line.split('\t');
      if (parts.length < 5) continue;
      final timeMs = int.tryParse(parts[0]) ?? 0;
      final mode = DanmakuMode.fromCode(int.tryParse(parts[1]) ?? 1);
      final rgb = int.tryParse(parts[2], radix: 16) ?? 0xFFFFFF;
      final source = parts[3];
      final text = parts.length > 5 ? parts.sublist(4).join(' ') : parts[4];
      if (text.isEmpty) continue;
      out.add(
        DanmakuItem(
          timeMs: timeMs,
          text: text,
          mode: mode,
          colorValue: 0xFF000000 | (rgb & 0xFFFFFF),
          source: source,
        ),
      );
    }
    return out;
  }
}

class DanmakuBundle {
  const DanmakuBundle({
    required this.cacheKey,
    required this.items,
    required this.sourceCounts,
    required this.updatedAt,
    this.matchedEpisodeLabel = '',
    this.matchedEpisodeNumber,
  });

  final String cacheKey;
  final List<DanmakuItem> items;
  final Map<String, int> sourceCounts;
  final int updatedAt;
  final String matchedEpisodeLabel;
  final int? matchedEpisodeNumber;

  int get totalCount => items.length;

  String get sourcesSummary {
    if (sourceCounts.isEmpty) return '';
    return sourceCounts.entries.map((e) => '${e.key} ${e.value}').join('  ');
  }

  static Map<String, int> parseSourcesSummary(String raw) {
    final out = <String, int>{};
    if (raw.trim().isEmpty) return out;
    for (final token in raw.split(RegExp(r'\s{2,}'))) {
      final parts = token.trim().split(' ');
      if (parts.length >= 2) {
        final cnt = int.tryParse(parts.last);
        if (cnt != null) {
          out[parts.sublist(0, parts.length - 1).join(' ')] = cnt;
        }
      }
    }
    return out;
  }
}
