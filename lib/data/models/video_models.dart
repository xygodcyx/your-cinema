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
  static final RegExp _scriptStyleRegex = RegExp(
    r'<(script|style)\b[^>]*>[\s\S]*?</\1>',
    caseSensitive: false,
  );
  static final RegExp _blockBreakRegex = RegExp(
    r'<\s*(?:br\s*/?|/?(?:p|div|li|tr|h[1-6]|blockquote)\b[^>]*)>',
    caseSensitive: false,
  );
  static final RegExp _tagRegex = RegExp(r'<[^>]*>', multiLine: true);
  static final RegExp _cdataOpenRegex = RegExp(r'<!\[CDATA\[', caseSensitive: false);
  static final RegExp _cdataCloseRegex = RegExp(r'\]\]>');
  static final RegExp _bbCodeRegex = RegExp(
    r'\[/?(?:b|i|u|s|url|img|color|size|font|quote|align|center|left|right|code)(?:=[^\]]*)?\]',
    caseSensitive: false,
  );
  static final RegExp _numericDecEntityRegex = RegExp(r'&#(\d{1,6});');
  static final RegExp _numericHexEntityRegex =
      RegExp(r'&#[xX]([0-9a-fA-F]{1,6});');
  static final RegExp _invisibleCharsRegex = RegExp(
    r'[\u200B-\u200F\u202A-\u202E\u2060-\u206F\uFEFF\uFFFD\uE000-\uF8FF]',
  );
  static final RegExp _controlAllRegex = RegExp(r'[\x00-\x1F\x7F]');
  static final RegExp _controlKeepNewlineRegex =
      RegExp(r'[\x00-\x09\x0B\x0C\x0E-\x1F\x7F]');
  static final RegExp _decorativeSymbolsRegex = RegExp(
    r'[★☆◆◇■□●○▲△▼▽※¤§◎▪▫▶▷▸▹►◄♠♣♥♦❖✦✧✩✪✫✬✭✮✯✰]+',
  );
  static final RegExp _symbolRunsRegex = RegExp(r'([=\-_~*#+\\/])\1{2,}');
  static final RegExp _urlRegex = RegExp(
    r'(?:https?://[^\s\u4E00-\u9FA5<>"]+|www\.[a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)+[^\s\u4E00-\u9FA5<>"]*)',
    caseSensitive: false,
  );
  static final RegExp _placeholderSpamRegex = RegExp(
    r'(?:暂无(?:相关)?(?:剧情简介|剧情介绍|内容简介|内容|简介|剧情|介绍|描述|详情|信息|数据|说明)|无(?:相关)?(?:剧情简介|内容简介|内容|简介|剧情|介绍|描述|详情))',
  );
  static final RegExp _leadingLabelRegex = RegExp(
    r'^(?:[【\[]?\s*(?:剧情简介|内容简介|影片简介|电影简介|剧集简介|动漫简介|故事梗概|故事简介|剧情介绍|简\s*介|介\s*绍)\s*[】\]]?\s*[:：\-—]?\s*)+',
  );
  static final RegExp _adSentenceRegex = RegExp(
    r'(?:更多精彩.{0,12}(?:访问|关注|尽在|请到)|欢迎(?:来到|观看).{0,20}(?:影院|影视|在线|本站)|本站(?:提供|收录|所有)|手机在线观看|免费在线观看|高清完整版在线)',
  );
  static final RegExp _purePlaceholderRegex = RegExp(
    r'^(?:暂无|无|待补充|待更新|敬请期待|n/?a|null|none|undefined|\.+|…+)$',
    caseSensitive: false,
  );
  static final RegExp _hasWordCharRegex =
      RegExp(r'[\u4E00-\u9FA5a-zA-Z0-9]');
  static final RegExp _letterOrCjkRegex = RegExp(r'[\u4E00-\u9FA5a-zA-Z]');
  static final RegExp _spaceBeforeZhPunctRegex =
      RegExp(r'[ \t]+([，。！？：；、）】》”’])');
  static final RegExp _spaceAfterZhPunctRegex =
      RegExp(r'([，。！？：；、（【《“‘])[ \t]+');
  static final RegExp _spaceAfterCloseQuoteBeforeCjkRegex =
      RegExp(r'([）”】》’])[ \t]+(?=[\u4E00-\u9FA5])');
  static final RegExp _wsRegex = RegExp(r'\s+');
  static final RegExp _multiSpaceRegex = RegExp(r'[ \t]{2,}');
  static final RegExp _multiNewlineRegex = RegExp(r'\n{3,}');

  static String _decodeHtmlEntities(String input) {
    var s = input;
    for (var pass = 0; pass < 2; pass++) {
      final before = s;
      s = s
          .replaceAll('&nbsp;', ' ')
          .replaceAll(RegExp(r'&nbsp(?![a-zA-Z;])', caseSensitive: false), ' ')
          .replaceAll('&ensp;', ' ')
          .replaceAll('&emsp;', ' ')
          .replaceAll('&thinsp;', ' ')
          .replaceAll('&quot;', '"')
          .replaceAll('&apos;', "'")
          .replaceAll('&#39;', "'")
          .replaceAll('&ldquo;', '“')
          .replaceAll('&rdquo;', '”')
          .replaceAll('&lsquo;', '‘')
          .replaceAll('&rsquo;', '’')
          .replaceAll('&mdash;', '—')
          .replaceAll('&ndash;', '–')
          .replaceAll('&hellip;', '…')
          .replaceAll('&middot;', '·')
          .replaceAll('&bull;', '•')
          .replaceAll('&times;', '×')
          .replaceAll('&laquo;', '«')
          .replaceAll('&raquo;', '»')
          .replaceAll('&copy;', '©')
          .replaceAll('&reg;', '®')
          .replaceAll('&trade;', '™')
          .replaceAll('&lt;', '<')
          .replaceAll('&gt;', '>')
          .replaceAll('&amp;', '&');

      s = s.replaceAllMapped(_numericDecEntityRegex, (m) {
        final code = int.tryParse(m.group(1)!);
        return _decodeCodePoint(code);
      });
      s = s.replaceAllMapped(_numericHexEntityRegex, (m) {
        final code = int.tryParse(m.group(1)!, radix: 16);
        return _decodeCodePoint(code);
      });

      if (s == before) break;
    }
    return s;
  }

  static String _decodeCodePoint(int? code) {
    if (code == null || code <= 0 || code > 0x10FFFF) return '';
    if (code >= 0xD800 && code <= 0xDFFF) return '';
    if (code == 0xA0 || code == 0x3000 || code == 0x09) return ' ';
    if (code < 0x20 || code == 0x7F) return '';
    return String.fromCharCode(code);
  }

  static String strip(String? raw) {
    if (raw == null || raw.isEmpty) return '';
    var s = raw
        .replaceAll(_cdataOpenRegex, '')
        .replaceAll(_cdataCloseRegex, '')
        .replaceAll(_scriptStyleRegex, ' ');
    s = _decodeHtmlEntities(s);
    s = s
        .replaceAll(_tagRegex, ' ')
        .replaceAll('\u00A0', ' ')
        .replaceAll('\u3000', ' ')
        .replaceAll(_invisibleCharsRegex, '')
        .replaceAll(_controlAllRegex, ' ')
        .replaceAll(_wsRegex, ' ')
        .trim();
    return s;
  }

  /// 深度清洗影片简介：
  /// 1) 解码单/双重 HTML 实体与数字编码，移除标签、脚本、BBCode、不可见控制符与乱码装饰符；
  /// 2) 剔除「暂无内容」「暂无简介」等占位垃圾文本、外链广告与冗余「剧情简介：」前缀；
  /// 3) 折叠连续重复文本片段、去除重复句子与 `vod_blurb + vod_content` 截断重复前缀。
  static String cleanSynopsis(String? raw) {
    if (raw == null || raw.isEmpty) return '';

    var s = raw
        .replaceAll(r'\r\n', '\n')
        .replaceAll(r'\n', '\n')
        .replaceAll(r'\r', '\n')
        .replaceAll(r'\t', ' ')
        .replaceAll(RegExp(r'\\u3000|\\u00a0', caseSensitive: false), ' ')
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .replaceAll(_cdataOpenRegex, '')
        .replaceAll(_cdataCloseRegex, '')
        .replaceAll(_scriptStyleRegex, ' ');

    // 先处理原生 HTML 标签，再解码实体并二次清理实体编码过的标签（如 &lt;p&gt;）
    s = s.replaceAll(_blockBreakRegex, '\n').replaceAll(_tagRegex, '');
    s = _decodeHtmlEntities(s);
    s = s
        .replaceAll(_scriptStyleRegex, ' ')
        .replaceAll(_blockBreakRegex, '\n')
        .replaceAll(_tagRegex, '');

    s = s
        .replaceAll(_bbCodeRegex, '')
        .replaceAll('\u00A0', ' ')
        .replaceAll('\u3000', ' ')
        .replaceAll('\t', ' ')
        .replaceAll(_invisibleCharsRegex, '')
        .replaceAll(_controlKeepNewlineRegex, '')
        .replaceAll(_urlRegex, ' ')
        .replaceAll(_decorativeSymbolsRegex, ' ')
        .replaceAll(_symbolRunsRegex, ' ')
        .replaceAll(_placeholderSpamRegex, ' ');

    // 逐行清理空白与冗余前缀
    final rawLines = s.split('\n');
    final cleanedLines = <String>[];
    for (var line in rawLines) {
      line = line
          .replaceAll(_multiSpaceRegex, ' ')
          .replaceAllMapped(_spaceBeforeZhPunctRegex, (m) => m.group(1)!)
          .replaceAllMapped(_spaceAfterZhPunctRegex, (m) => m.group(1)!)
          .replaceAllMapped(
            _spaceAfterCloseQuoteBeforeCjkRegex,
            (m) => m.group(1)!,
          )
          .trim();
      if (line.isEmpty) continue;
      if (_purePlaceholderRegex.hasMatch(line)) continue;
      cleanedLines.add(line);
    }

    if (cleanedLines.isEmpty) return '';
    s = cleanedLines.join('\n');
    s = s.replaceFirst(_leadingLabelRegex, '').trim();
    if (s.isEmpty) return '';

    // 折叠连续重复文本片段（如源站拼接/刷屏的任意重复词句）
    s = _collapseConsecutiveRepeats(s);

    // 去除截断重复前缀与重复句子/段落
    s = _deduplicateSentencesAndPrefixes(s);

    // 二次清理残留空格、标点空白与空行
    final finalLines = <String>[];
    for (var line in s.split('\n')) {
      line = line
          .replaceAll(_multiSpaceRegex, ' ')
          .replaceAllMapped(_spaceBeforeZhPunctRegex, (m) => m.group(1)!)
          .replaceAllMapped(_spaceAfterZhPunctRegex, (m) => m.group(1)!)
          .replaceAllMapped(
            _spaceAfterCloseQuoteBeforeCjkRegex,
            (m) => m.group(1)!,
          )
          .replaceFirst(RegExp(r'^[,，.。;；:：、\s]+'), '')
          .trim();
      if (line.isEmpty) continue;
      if (_purePlaceholderRegex.hasMatch(line)) continue;
      if (!_hasWordCharRegex.hasMatch(line)) continue;
      finalLines.add(line);
    }

    s = finalLines.join('\n').replaceAll(_multiNewlineRegex, '\n\n').trim();
    s = s.replaceFirst(_leadingLabelRegex, '').trim();
    if (s.isEmpty ||
        _purePlaceholderRegex.hasMatch(s) ||
        !_hasWordCharRegex.hasMatch(s)) {
      return '';
    }
    return s;
  }

  /// 在两段候选简介中选择更干净、完整的一段（避免脏数据仅凭字符数更长而胜出）
  static String pickBetterSynopsis(String incoming, String existing) {
    final a = cleanSynopsis(incoming);
    final b = cleanSynopsis(existing);
    if (a.isEmpty) return b;
    if (b.isEmpty) return a;
    if (a == b) return b;

    final aTrunc = _looksTruncated(a);
    final bTrunc = _looksTruncated(b);
    if (aTrunc != bTrunc) {
      final full = aTrunc ? b : a;
      final part = aTrunc ? a : b;
      if (full.length >= (part.length * 0.7).round()) {
        return full;
      }
    }

    return _synopsisQualityScore(a) > _synopsisQualityScore(b) ? a : b;
  }

  static bool _looksTruncated(String text) =>
      text.endsWith('...') || text.endsWith('……') || text.endsWith('…');

  static int _synopsisQualityScore(String text) {
    final len = text.length;
    final cappedLen = len > 800 ? 800 : len;
    final uniqueChars = text.runes.toSet().length;
    final diversityBonus =
        len > 0 ? ((uniqueChars / len) * 120).round().clamp(0, 120) : 0;
    final truncPenalty = _looksTruncated(text) ? -60 : 0;
    return cappedLen + diversityBonus + truncPenalty;
  }

  /// 线性有界窗口扫描，折叠连续重复的文本片段，同时保留正常叠词（如「一步一步」「哈哈」）与数字（如「2020」「10000」）。
  static String _collapseConsecutiveRepeats(String text) {
    if (text.length < 6) return text;
    final out = StringBuffer();
    final n = text.length;
    var i = 0;

    while (i < n) {
      final ch = text.codeUnitAt(i);
      // 空白字符直接透传
      if (ch == 0x20 || ch == 0x0A || ch == 0x09) {
        out.writeCharCode(ch);
        i++;
        continue;
      }

      final maxLen = ((n - i) ~/ 2).clamp(0, 260);
      var collapsedLen = 0;
      var collapsedEnd = i;

      for (var unitLen = 2; unitLen <= maxLen; unitLen++) {
        // 寻找紧接在 unit 后（允许 0..2 个空格或换行）的重复起点
        var nextPos = i + unitLen;
        var sepSpaces = 0;
        while (nextPos < n &&
            sepSpaces < 2 &&
            (text.codeUnitAt(nextPos) == 0x20 ||
                text.codeUnitAt(nextPos) == 0x0A)) {
          nextPos++;
          sepSpaces++;
        }
        if (nextPos + unitLen > n) continue;
        if (text.codeUnitAt(nextPos) != ch) continue;

        final unit = text.substring(i, i + unitLen);
        if (!text.startsWith(unit, nextPos)) continue;
        if (!_isCollapsibleRepeatUnit(unit)) continue;

        var count = 2;
        var cursor = nextPos + unitLen;
        while (cursor < n) {
          var probe = cursor;
          var sp = 0;
          while (probe < n &&
              sp < 2 &&
              (text.codeUnitAt(probe) == 0x20 ||
                  text.codeUnitAt(probe) == 0x0A)) {
            probe++;
            sp++;
          }
          if (probe + unitLen <= n && text.startsWith(unit, probe)) {
            count++;
            cursor = probe + unitLen;
          } else {
            break;
          }
        }

        final minCount = unitLen >= 4 ? 2 : 3;
        if (count >= minCount) {
          collapsedLen = unitLen;
          collapsedEnd = cursor;
          break;
        }
      }

      if (collapsedLen > 0) {
        out.write(text.substring(i, i + collapsedLen));
        i = collapsedEnd;
      } else {
        out.writeCharCode(ch);
        i++;
      }
    }

    return out.toString();
  }

  static bool _isCollapsibleRepeatUnit(String unit) {
    final trimmed = unit.trim();
    if (trimmed.length < 2) return false;
    final letterMatches = _letterOrCjkRegex.allMatches(trimmed).length;
    if (letterMatches < 2) return false;
    final distinctNonSpace = trimmed.runes
        .where((r) => r != 0x20 && r != 0x0A && r != 0x09)
        .toSet();
    return distinctNonSpace.length >= 2;
  }

  static String _deduplicateSentencesAndPrefixes(String text) {
    var s = text.trim();
    if (s.length < 24) return s;

    // 1. 剔除 vod_blurb + vod_content 拼接导致的截断重复前缀（如「段小楼……段小楼与程蝶衣...」）
    final ellipsisMatch = RegExp(r'……|\.{3,}|…').firstMatch(s);
    if (ellipsisMatch != null && ellipsisMatch.start >= 12) {
      final beforeNorm = TextNormalizer.normalize(
        s.substring(0, ellipsisMatch.start),
      );
      final rest = s.substring(ellipsisMatch.end).trimLeft();
      if (beforeNorm.length >= 12 && rest.length > beforeNorm.length) {
        final restNorm = TextNormalizer.normalize(rest);
        if (restNorm.startsWith(beforeNorm) ||
            (beforeNorm.length >= 18 && restNorm.contains(beforeNorm))) {
          s = rest;
        }
      }
    }

    // 2. 拆分为句子并去重（保留原标点与段落换行，剔除重复长句与明显站内广告句）
    final parts = <String>[];
    final buf = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      final ch = s[i];
      buf.write(ch);
      if (ch == '。' ||
          ch == '！' ||
          ch == '？' ||
          ch == '!' ||
          ch == '?' ||
          ch == '\n') {
        parts.add(buf.toString());
        buf.clear();
      }
    }
    if (buf.isNotEmpty) {
      parts.add(buf.toString());
    }

    final seen = <String>[];
    final kept = <String>[];
    for (final rawPart in parts) {
      final trimmed = rawPart.trim();
      if (trimmed.isEmpty) continue;
      if (_adSentenceRegex.hasMatch(trimmed)) continue;

      final norm = TextNormalizer.normalize(trimmed);
      if (norm.length >= 10) {
        final isDup = seen.any(
          (prev) =>
              prev == norm ||
              (norm.length >= 16 && prev.contains(norm)),
        );
        if (isDup) continue;
        seen.add(norm);
      }
      kept.add(rawPart);
    }

    return kept.join('').trim();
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
  static bool _isPlayableUrl(String url, {required bool allowLocalPaths}) {
    if (url.startsWith('http://') || url.startsWith('https://')) return true;
    if (!allowLocalPaths) return false;
    if (url.startsWith('file://')) return true;
    if (url.startsWith('/') || url.startsWith(r'\\')) return true;
    return RegExp(r'^[A-Za-z]:[\\/]').hasMatch(url);
  }

  /// 解析苹果 CMS 播放地址格式：
  /// 线路间用 `$$$` 分隔，集数间用 `#` 分隔，名称与链接用 `$` 分隔。
  /// [allowLocalPaths] 用于离线下载线路解析本地文件路径。
  static List<EpisodeItem> parseSingleLine(
    String raw, {
    bool allowLocalPaths = false,
  }) {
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
          !_isPlayableUrl(url, allowLocalPaths: allowLocalPaths)) {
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

  List<EpisodeItem> get episodes => EpisodeParser.parseSingleLine(
        playUrlRaw,
        allowLocalPaths: playFrom == 'local',
      );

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
    if (speedKbps != null && speedKbps! > 0) {
      return speedKbps! >= 1024
          ? '${(speedKbps! / 1024).toStringAsFixed(1)}MB/s'
          : '${speedKbps!}KB/s';
    }
    return '${speedLatencyMs}ms';
  }

  String get displayLabel => sourceName;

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
