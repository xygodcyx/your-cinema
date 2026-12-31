import '../data/models/video_models.dart';

/// 从分集标题中解析出的结构化信息（如 `第30集`、`4K第05集`、`S02E05`、`第177集(慕兰之战第30集)`）。
class ParsedEpisodeTitle {
  const ParsedEpisodeTitle({
    required this.raw,
    required this.episodeNumber,
    this.secondaryEpisodeNumber,
    this.seasonHint,
    this.arcHint = '',
    this.inlineSubtitle = '',
    this.dateCode = '',
    this.isSpecial = false,
    this.hasExplicitNumber = false,
  });

  final String raw;
  final int episodeNumber;
  final int? secondaryEpisodeNumber;
  final int? seasonHint;
  final String arcHint;
  final String inlineSubtitle;
  final String dateCode;
  final bool isSpecial;
  final bool hasExplicitNumber;
}

/// 从剧名/番剧名中解析出的系列根名、分季/年番编号、篇章名与变体标记。
class ParsedMediaTitle {
  const ParsedMediaTitle({
    required this.raw,
    required this.clean,
    required this.canonical,
    required this.baseTitle,
    required this.baseKey,
    this.arcName = '',
    this.arcCore = '',
    this.seasonNumber,
    this.nianfanNumber,
    this.isNianfan = false,
    this.variants = const {},
  });

  final String raw;
  final String clean;
  final String canonical;
  final String baseTitle;
  final String baseKey;
  final String arcName;
  final String arcCore;
  final int? seasonNumber;
  final int? nianfanNumber;
  final bool isNianfan;
  final Set<String> variants;

  bool get hasSeriesQualifier =>
      arcCore.isNotEmpty ||
      (seasonNumber != null && seasonNumber! > 1) ||
      nianfanNumber != null;

  bool get isSubArcOrLaterSeason =>
      arcCore.isNotEmpty ||
      (seasonNumber != null && seasonNumber! > 1) ||
      (nianfanNumber != null && nianfanNumber! > 1);
}

/// 候选平台专辑与目标影片的标题匹配结果。
class TitleMatchResult {
  const TitleMatchResult({
    required this.accepted,
    required this.score,
    this.isParentContainer = false,
    this.matchedViaAlias = false,
  });

  static const TitleMatchResult rejected = TitleMatchResult(
    accepted: false,
    score: -1000,
  );

  final bool accepted;
  final int score;
  final bool isParentContainer;
  final bool matchedViaAlias;
}

/// 从豆瓣别名 / 简介等解析出的跨季全局集数区间（如 `凡人修仙传 第125-152集`、`斗破苍穹年番 第106-157集`）。
class EpisodeRangeHint {
  const EpisodeRangeHint({
    required this.containerTitle,
    required this.containerKey,
    required this.startEpisode,
    required this.endEpisode,
  });

  final String containerTitle;
  final String containerKey;
  final int startEpisode;
  final int endEpisode;

  int get count => endEpisode - startEpisode + 1;
}

/// 跨平台统一的分集条目结构（已过滤预告/花絮等非正片内容）。
class PlatformEpisode {
  const PlatformEpisode({
    required this.id,
    required this.index,
    this.anchorId = '',
    this.epNumber,
    this.title = '',
    this.longTitle = '',
    this.unionTitle = '',
    this.durationSec,
    this.isExtra = false,
  });

  /// 平台拉取弹幕所需主标识：B站 cid / 爱奇艺 tvId / 腾讯 vid / 芒果 `cid:vid`
  final String id;

  /// 在「已过滤预告后的正片列表」中的 0-based 位置
  final int index;

  /// 平台用于锚定分集的 ID（如 B站 ep_id、爱奇艺 tvId、腾讯 vid）
  final String anchorId;

  /// 平台自身标注的集数编号（如 B站 title="206"、爱奇艺 order=1150、腾讯 title="158"）
  final int? epNumber;

  /// 分集完整标题（如 `第206话 慕兰之战30`、`斗破苍穹年番 第158话`）
  final String title;

  /// 分集副标题/篇章名（如 `慕兰之战30`、`星海飞驰序章1`、`外海风云1`）
  final String longTitle;

  /// 额外标识（如腾讯 `union_title`: `斗破苍穹年番2_98`）
  final String unionTitle;

  /// 分集时长（秒），用于与当前播放视频时长交叉核验
  final int? durationSec;

  /// 是否为花絮/预告/彩蛋等非正片条目
  final bool isExtra;

  String get displayLabel {
    final lt = longTitle.trim();
    if (epNumber != null && lt.isNotEmpty) {
      if (lt.contains('$epNumber') || lt.contains('第')) return lt;
      return '第$epNumber集 $lt';
    }
    if (lt.isNotEmpty) return lt;
    final t = title.trim();
    if (t.isNotEmpty) return t;
    if (epNumber != null) return '第$epNumber集';
    return '第${index + 1}集';
  }
}

/// 豆瓣锚点信息（官方分集起点 ID、别名全局区间、官方集数与别名）。
class DoubanAnchorInfo {
  const DoubanAnchorInfo({
    this.doubanId = '',
    this.title = '',
    this.year = '',
    this.episodesCount,
    this.akas = const [],
    this.rangeHints = const [],
    this.biliSeasonId,
    this.biliStartEpId,
    this.iqiyiAid,
    this.iqiyiStartTvid,
    this.qqCid,
    this.qqStartVid,
  });

  final String doubanId;
  final String title;
  final String year;
  final int? episodesCount;
  final List<String> akas;
  final List<EpisodeRangeHint> rangeHints;
  final int? biliSeasonId;
  final int? biliStartEpId;
  final String? iqiyiAid;
  final String? iqiyiStartTvid;
  final String? qqCid;
  final String? qqStartVid;
}

/// Bangumi 番组计划分集映射锚点（提供本地集数 `ep` <-> 全局累计集数 `sort`、分集名与时长）。
class BangumiEpisodeAnchor {
  const BangumiEpisodeAnchor({
    required this.subjectId,
    required this.subjectTitle,
    this.totalEpisodes,
    this.firstSort,
    this.epToSort = const {},
    this.sortToEp = const {},
    this.epToName = const {},
    this.epToDurationSec = const {},
    this.aliases = const [],
  });

  final int subjectId;
  final String subjectTitle;
  final int? totalEpisodes;
  final int? firstSort;
  final Map<int, int> epToSort;
  final Map<int, int> sortToEp;
  final Map<int, String> epToName;
  final Map<int, int> epToDurationSec;
  final List<String> aliases;
}

/// 当前播放线路的整体集数分布特征（用于判断源站是「从 1 开始分系列编号」还是「已沿用全局累计编号」）。
class SourceLineEpisodeStats {
  const SourceLineEpisodeStats({
    this.firstEpisodeNumber,
    this.lastEpisodeNumber,
    this.totalEpisodes,
    this.localPosition1Based,
  });

  final int? firstEpisodeNumber;
  final int? lastEpisodeNumber;
  final int? totalEpisodes;
  final int? localPosition1Based;

  static SourceLineEpisodeStats fromEpisodeTitles({
    required List<String> episodeTitles,
    required int currentIndex,
    int? explicitTotalEpisodes,
  }) {
    final total = explicitTotalEpisodes ??
        (episodeTitles.isNotEmpty ? episodeTitles.length : null);
    if (episodeTitles.isEmpty) {
      return SourceLineEpisodeStats(
        totalEpisodes: total,
        localPosition1Based: currentIndex >= 0 ? currentIndex + 1 : null,
      );
    }

    int? firstNum;
    int? lastNum;
    for (var i = 0; i < episodeTitles.length; i++) {
      final p = DanmakuEpisodeMatcher.parseEpisodeTitle(episodeTitles[i], i);
      if (p.hasExplicitNumber && !p.isSpecial) {
        firstNum = p.episodeNumber;
        break;
      }
    }
    for (var i = episodeTitles.length - 1; i >= 0; i--) {
      final p = DanmakuEpisodeMatcher.parseEpisodeTitle(episodeTitles[i], i);
      if (p.hasExplicitNumber && !p.isSpecial) {
        lastNum = p.episodeNumber;
        break;
      }
    }

    // 处理源站倒序排列（如最新集排在最前面：第30集..第1集）
    int? minNum = firstNum;
    int? maxNum = lastNum;
    if (firstNum != null && lastNum != null && firstNum > lastNum) {
      minNum = lastNum;
      maxNum = firstNum;
    }

    int? localPos;
    if (currentIndex >= 0 && currentIndex < episodeTitles.length) {
      final cur = DanmakuEpisodeMatcher.parseEpisodeTitle(
        episodeTitles[currentIndex],
        currentIndex,
      );
      if (cur.hasExplicitNumber && minNum != null && cur.episodeNumber >= minNum) {
        localPos = cur.episodeNumber - minNum + 1;
      } else if (firstNum != null &&
          lastNum != null &&
          firstNum > lastNum &&
          episodeTitles.length > 1) {
        localPos = episodeTitles.length - currentIndex;
      } else {
        localPos = currentIndex + 1;
      }
    } else if (currentIndex >= 0) {
      localPos = currentIndex + 1;
    }

    return SourceLineEpisodeStats(
      firstEpisodeNumber: minNum,
      lastEpisodeNumber: maxNum,
      totalEpisodes: total,
      localPosition1Based: localPos,
    );
  }
}

/// 自适应集数匹配上下文。
class AdaptiveEpisodeContext {
  const AdaptiveEpisodeContext({
    required this.userTitle,
    required this.userEpisode,
    this.sourceStats = const SourceLineEpisodeStats(),
    this.year = '',
    this.subtitle = '',
    this.playingDurationSec,
    this.manualEpisodeOffset = 0,
    this.douban,
    this.bangumi,
  });

  final ParsedMediaTitle userTitle;
  final ParsedEpisodeTitle userEpisode;
  final SourceLineEpisodeStats sourceStats;
  final String year;
  final String subtitle;
  final int? playingDurationSec;
  final int manualEpisodeOffset;
  final DoubanAnchorInfo? douban;
  final BangumiEpisodeAnchor? bangumi;

  /// 收集可用于在平台连续合集中检索篇章名的关键词（含主标题篇章名、豆瓣/Bangumi 别名中的篇章名）。
  List<String> collectArcKeywords() {
    final seen = <String>{};
    final out = <String>[];

    void addCandidate(String rawArc) {
      final core = DanmakuEpisodeMatcher.normalizeArcCore(rawArc);
      if (core.length >= 2 && seen.add(core)) {
        out.add(core);
      }
    }

    if (userTitle.arcCore.isNotEmpty) {
      addCandidate(userTitle.arcCore);
    }
    if (userEpisode.arcHint.isNotEmpty) {
      addCandidate(userEpisode.arcHint);
    }
    if (subtitle.isNotEmpty) {
      for (final part in subtitle.split(RegExp(r'[,，/、|]+'))) {
        final p = DanmakuEpisodeMatcher.parseMediaTitle(part);
        if (p.arcCore.isNotEmpty) addCandidate(p.arcCore);
      }
    }
    if (douban != null) {
      final dp = DanmakuEpisodeMatcher.parseMediaTitle(douban!.title);
      if (dp.arcCore.isNotEmpty) addCandidate(dp.arcCore);
      for (final aka in douban!.akas) {
        final ap = DanmakuEpisodeMatcher.parseMediaTitle(aka);
        if (ap.arcCore.isNotEmpty &&
            (ap.baseKey == userTitle.baseKey || ap.baseKey.isEmpty)) {
          addCandidate(ap.arcCore);
        }
      }
    }
    if (bangumi != null) {
      final bp = DanmakuEpisodeMatcher.parseMediaTitle(bangumi!.subjectTitle);
      if (bp.arcCore.isNotEmpty) addCandidate(bp.arcCore);
      for (final alias in bangumi!.aliases) {
        final ap = DanmakuEpisodeMatcher.parseMediaTitle(alias);
        if (ap.arcCore.isNotEmpty) {
          addCandidate(ap.arcCore);
        } else {
          // 例如别名「凡人慕兰之战」：去掉系列简称前缀
          final normAlias = TextNormalizer.normalize(alias);
          if (userTitle.baseKey.length >= 2) {
            final shortBase = userTitle.baseKey.substring(0, 2);
            if (normAlias.startsWith(shortBase) &&
                normAlias.length > shortBase.length + 1) {
              addCandidate(normAlias.substring(shortBase.length));
            }
          }
        }
      }
    }
    return out;
  }
}

/// 平台内单集匹配结果。
class ResolvedEpisodeMatch {
  const ResolvedEpisodeMatch({
    required this.episode,
    required this.score,
    required this.strategy,
  });

  final PlatformEpisode episode;
  final int score;
  final String strategy;
}

/// 自适应集数与系列匹配核心引擎（纯函数实现，无网络副作用，便于全面单元测试）。
class DanmakuEpisodeMatcher {
  static final RegExp _qualityNoiseRegex = RegExp(
    r'(?:^|[\s\[\(（【\-_])(?:4K|8K|2K|2160P|1080P|720P|480P|60FPS|120FPS|HDR10\+?|HDR|10BIT|H\.?265|H\.?264|HEVC|AVC|AAC|DD5\.?1|HD|BD|TC|TS|DVD|CAM|WEB-?DL|WEBRIP|BLURAY|BLU-?RAY|REMUX)(?=$|[\s\]\)）】\-_\u4E00-\u9FA5])',
    caseSensitive: false,
  );

  static final RegExp _extraKeywordRegex = RegExp(
    r'(预告|花絮|彩蛋|专访|特辑|幕后|片花|看点|抢先看|导视|宣发|宣传片|MV|OP|ED|PV|CM|采访|发布会|先导片|先导|精彩看点)',
    caseSensitive: false,
  );

  static final RegExp _specialEpisodeRegex = RegExp(
    r'(?:番外|特别篇|SP\s*\d*|OVA\s*\d*|OAD\s*\d*|先导片?|彩蛋|花絮|预告|PV\s*\d*|总集篇|特典)',
    caseSensitive: false,
  );

  static const Set<String> _hardVariantFlags = {
    'dynamic_comic',
    'audiobook',
    'commentary',
    'compilation',
    'movie',
    'special',
  };

  /// 解析中文或阿拉伯数字（支持 `01`..`2000` 与 `一`..`九百九十九`）。
  static int? parseChineseOrArabicInt(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return null;
    final direct = int.tryParse(s);
    if (direct != null) return direct;

    const digits = <String, int>{
      '零': 0,
      '〇': 0,
      '一': 1,
      '二': 2,
      '两': 2,
      '兩': 2,
      '三': 3,
      '四': 4,
      '五': 5,
      '六': 6,
      '七': 7,
      '八': 8,
      '九': 9,
    };
    const units = <String, int>{
      '十': 10,
      '百': 100,
      '千': 1000,
    };

    var total = 0;
    var current = 0;
    var matchedAny = false;
    for (var i = 0; i < s.length; i++) {
      final ch = s[i];
      if (digits.containsKey(ch)) {
        current = digits[ch]!;
        matchedAny = true;
      } else if (units.containsKey(ch)) {
        final unit = units[ch]!;
        matchedAny = true;
        if (current == 0) current = 1;
        total += current * unit;
        current = 0;
      } else {
        return null;
      }
    }
    if (!matchedAny) return null;
    return total + current;
  }

  /// 解析单集标题中的集数、季数、篇章提示与特殊集标记。
  static ParsedEpisodeTitle parseEpisodeTitle(
    String rawTitle,
    int episodeIndex,
  ) {
    final raw = rawTitle.trim();
    final fallbackEp = episodeIndex >= 0 ? episodeIndex + 1 : 1;
    if (raw.isEmpty) {
      return ParsedEpisodeTitle(raw: raw, episodeNumber: fallbackEp);
    }

    final isSpecial = _specialEpisodeRegex.hasMatch(raw);

    // 清理画质/编码噪点，避免 "4K第05集" 提取出 4 或 "1080P第12集" 提取出 1080
    var cleaned = raw
        .replaceAll(_qualityNoiseRegex, ' ')
        .replaceAll(RegExp(r'\b(?:4K|8K|1080P|720P|2160P|480P)\b', caseSensitive: false), ' ')
        .replaceAll(RegExp(r'(?:4K|8K|1080P|720P|2160P)(?=第|\d|[\u4E00-\u9FA5])', caseSensitive: false), ' ')
        .trim();

    // 提取可能的日期期号（如综艺 `20240512期` / `2024-05-12`）
    var dateCode = '';
    final dateM = RegExp(r'(20\d{2})[-./]?([01]\d)[-./]?([0-3]\d)').firstMatch(cleaned);
    if (dateM != null) {
      dateCode = '${dateM.group(1)}${dateM.group(2)}${dateM.group(3)}';
      cleaned = cleaned.replaceFirst(dateM.group(0)!, ' ').trim();
    }

    // 1. S02E05 / 第2季第05集
    final seMatch = RegExp(
      r'S(\d{1,2})\s*[-_.\s]*E(\d{1,4})',
      caseSensitive: false,
    ).firstMatch(cleaned);
    if (seMatch != null) {
      final sNum = int.tryParse(seMatch.group(1)!);
      final eNum = int.tryParse(seMatch.group(2)!);
      if (eNum != null && eNum > 0 && eNum <= 5000) {
        return ParsedEpisodeTitle(
          raw: raw,
          episodeNumber: eNum,
          seasonHint: sNum,
          dateCode: dateCode,
          isSpecial: isSpecial,
          hasExplicitNumber: true,
        );
      }
    }

    final cnSeasonEpMatch = RegExp(
      r'第\s*(\d{1,2}|[一二两三四五六七八九十]+)\s*[季部]\s*第?\s*(\d{1,4}|[一二两三四五六七八九十百千零〇]+)\s*[集话話期回]',
    ).firstMatch(cleaned);
    if (cnSeasonEpMatch != null) {
      final sNum = parseChineseOrArabicInt(cnSeasonEpMatch.group(1)!);
      final eNum = parseChineseOrArabicInt(cnSeasonEpMatch.group(2)!);
      if (eNum != null && eNum > 0 && eNum <= 5000) {
        return ParsedEpisodeTitle(
          raw: raw,
          episodeNumber: eNum,
          seasonHint: sNum,
          dateCode: dateCode,
          isSpecial: isSpecial,
          hasExplicitNumber: true,
        );
      }
    }

    // 2. 提取所有「第X集/话/期/回」（支持如 `第177集(慕兰之战第30集)` 的双集号）
    final explicitEpMatches = RegExp(
      r'第\s*(\d{1,4}(?:\.\d)?|[一二两三四五六七八九十百千零〇]+)\s*[集话話期回]',
    ).allMatches(cleaned).toList();
    if (explicitEpMatches.isNotEmpty) {
      final firstRaw = explicitEpMatches.first.group(1)!;
      final hasDecimal = firstRaw.contains('.');
      final primary = hasDecimal
          ? double.tryParse(firstRaw)?.floor()
          : parseChineseOrArabicInt(firstRaw);
      int? secondary;
      if (explicitEpMatches.length >= 2) {
        secondary = parseChineseOrArabicInt(explicitEpMatches[1].group(1)!);
      }
      if (primary != null && primary > 0 && primary <= 5000) {
        // 检查行内分集副标题（如 `第01集 云霄飞车杀人事件`）
        var inlineSub = '';
        final afterFirst = cleaned.substring(explicitEpMatches.first.end).trim();
        final subCleaned = afterFirst
            .replaceFirst(RegExp(r'^[\s\-:：·•]+'), '')
            .replaceAll(RegExp(r'^[（(].*?[）)]$'), '')
            .trim();
        if (subCleaned.isNotEmpty && !RegExp(r'^(正片|完结|大结局|END)$', caseSensitive: false).hasMatch(subCleaned)) {
          inlineSub = subCleaned;
        }
        // 检查前缀中的篇章提示（如 `慕兰之战第30集`）
        var arcHint = '';
        final beforeFirst = cleaned.substring(0, explicitEpMatches.first.start).trim();
        if (beforeFirst.length >= 2 && !RegExp(r'^(第|\d)').hasMatch(beforeFirst)) {
          arcHint = normalizeArcCore(beforeFirst);
        }
        return ParsedEpisodeTitle(
          raw: raw,
          episodeNumber: primary,
          secondaryEpisodeNumber: secondary,
          arcHint: arcHint,
          inlineSubtitle: inlineSub,
          dateCode: dateCode,
          isSpecial: isSpecial || hasDecimal,
          hasExplicitNumber: true,
        );
      }
    }

    // 3. EP05 / E05
    final epCodeMatch = RegExp(
      r'(?:^|[\s\-_（(])(?:EP|E)\s*(\d{1,4})\b',
      caseSensitive: false,
    ).firstMatch(cleaned);
    if (epCodeMatch != null) {
      final n = int.tryParse(epCodeMatch.group(1)!);
      if (n != null && n > 0 && n <= 5000) {
        return ParsedEpisodeTitle(
          raw: raw,
          episodeNumber: n,
          dateCode: dateCode,
          isSpecial: isSpecial,
          hasExplicitNumber: true,
        );
      }
    }

    // 4. `慕兰之战30` / `星海飞驰序章4` / `030` / `30`
    final trailingNumMatch = RegExp(
      r'^(.*?)(\d{1,4})(?:\s*(?:重制版|重置版|修复版|加长版|未删减|完结|大结局))?$',
    ).firstMatch(cleaned);
    if (trailingNumMatch != null) {
      final prefix = trailingNumMatch.group(1)!.trim();
      final numStr = trailingNumMatch.group(2)!;
      final n = int.tryParse(numStr);
      // 排除 4 位年份（如 1998..2035）误判为集数
      final looksLikeYear = numStr.length == 4 && n != null && n >= 1950 && n <= 2035;
      if (n != null && n > 0 && n <= 5000 && !looksLikeYear) {
        final arcHint = prefix.length >= 2 &&
                !RegExp(r'^(第|SP|OVA|OAD|PV|EP|E|正片|国语|粤语|中字|HD|BD|TC)', caseSensitive: false)
                    .hasMatch(prefix)
            ? normalizeArcCore(prefix)
            : '';
        return ParsedEpisodeTitle(
          raw: raw,
          episodeNumber: n,
          arcHint: arcHint,
          dateCode: dateCode,
          isSpecial: isSpecial,
          hasExplicitNumber: true,
        );
      }
    }

    // 5. 纯中文正片/电影标签（如 `HD中字`、`蓝光`、`正片`、`抢先版`）
    return ParsedEpisodeTitle(
      raw: raw,
      episodeNumber: fallbackEp,
      dateCode: dateCode,
      isSpecial: isSpecial,
      hasExplicitNumber: false,
    );
  }

  /// 清理篇章名尾部常见的虚词（`篇`/`章`/`部`/`卷`/`之`）以便跨站等价对比。
  static String normalizeArcCore(String raw) {
    var s = HtmlCleaner.strip(raw).trim();
    if (s.isEmpty) return '';
    s = s
        .replaceAll(RegExp(r'^[·•:：\-—_\s之]+'), '')
        .replaceAll(RegExp(r'[（(][^）)]*[）)]'), '')
        .replaceAll(RegExp(r'^(?:第[一二两三四五六七八九十\d]+[季部]|年番[一二两三四五六七八九十\d]*|新年番)\s*[之·•:：\-—\s]*'), '')
        .replaceAll(RegExp(r'(?:篇|章|卷)$'), '')
        .trim();
    return TextNormalizer.normalize(s);
  }

  /// 将影片标题解析为结构化的「根剧名 + 季/年番 + 篇章 + 变体」。
  static ParsedMediaTitle parseMediaTitle(String rawTitle) {
    final stripped = HtmlCleaner.strip(rawTitle).trim();
    if (stripped.isEmpty) {
      return const ParsedMediaTitle(
        raw: '',
        clean: '',
        canonical: '',
        baseTitle: '',
        baseKey: '',
      );
    }

    final variants = <String>{};
    if (RegExp(r'(动态漫画|动态漫|有声漫画|漫剧)').hasMatch(stripped)) {
      variants.add('dynamic_comic');
    }
    if (RegExp(r'(有声剧|有声书|有声小说|广播剧|听书|评书)').hasMatch(stripped)) {
      variants.add('audiobook');
    }
    if (RegExp(r'(深度解读|历史解读|解说|解读|盘点|一口气看完|速看|精讲|拉片|影评|剧评)').hasMatch(stripped)) {
      variants.add('commentary');
    }
    if (RegExp(r'(总集篇|合集篇|合集版|特别剪辑版|特别编集版|剪辑版|导演剪辑版|精编版|精华版)').hasMatch(stripped)) {
      variants.add('compilation');
    }
    if (RegExp(r'(剧场版|大电影|电影版)').hasMatch(stripped)) {
      variants.add('movie');
    }
    if (RegExp(r'(番外|特别篇|先导篇|先导片|幕后|音乐会|交响|专访|花絮|OVA|OAD|\bSP\b)', caseSensitive: false).hasMatch(stripped)) {
      variants.add('special');
    }
    if (RegExp(r'(日语版|日配版|日配)').hasMatch(stripped)) {
      variants.add('dub_jp');
    }
    if (RegExp(r'(粤语版|粤配版|粤语|粤配)').hasMatch(stripped)) {
      variants.add('dub_yue');
    }
    if (RegExp(r'(中配版|中配)').hasMatch(stripped)) {
      variants.add('dub_cn');
    }
    if (RegExp(r'(重制版|重置版|2020版)').hasMatch(stripped)) {
      variants.add('remake');
    }
    if (RegExp(r'序章').hasMatch(stripped)) {
      variants.add('prologue');
    }

    // 清理画质/语言括号、媒体形式后缀（保留主剧名与篇章信息）
    var clean = stripped
        .replaceAll(RegExp(r'[《》【】\[\]]'), ' ')
        .replaceAll(
          RegExp(
            r'[（(][^）)]*(国语|粤语|英语|日语|中字|原声|中配|日配|粤配|普通话|HD|BD|4K|1080P|修复|未删减|加长|蓝光|抢先|TV版|动画版|动漫版)[^）)]*[）)]',
            caseSensitive: false,
          ),
          '',
        )
        .replaceAll(
          RegExp(
            r'\b(TC|TS|HD|BD|DVD|1080P|720P|4K)\b',
            caseSensitive: false,
          ),
          '',
        )
        .replaceAll(
          RegExp(
            r'(?:\s|^)(?:普通话|国语版?|粤语版?|粤配版?|日语版?|日配版?|中配版?|中字|抢先版|完整版|未删减版|高清版|动画版|动漫版|重制版|重置版|TV版)$',
            caseSensitive: false,
          ),
          '',
        )
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (clean.isEmpty) clean = stripped;

    final canonical = TextNormalizer.canonicalTitleKey(clean);
    var work = clean;

    // 剔除变体词汇，避免干扰 baseTitle / arcName 提取
    work = work
        .replaceAll(
          RegExp(r'(?:多人)?(?:有声剧|有声书|动态漫画|动态漫|特别剪辑版|特别编集版|导演剪辑版|总集篇|合集篇|剧场版|动画版|动漫版|普通话|日语版|粤语版|中配版|重制版)'),
          ' ',
        )
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

    // 提取年番（如 `年番4` / `年番三` / `新年番` / `年番`）
    var isNianfan = false;
    int? nianfanNum;
    final nianfanMatch = RegExp(r'(新)?年番\s*(\d{1,2}|[一二两三四五六七八九十]+)?').firstMatch(work);
    if (nianfanMatch != null) {
      isNianfan = true;
      final numRaw = nianfanMatch.group(2);
      if (numRaw != null && numRaw.isNotEmpty) {
        nianfanNum = parseChineseOrArabicInt(numRaw);
      }
      work = work.replaceFirst(nianfanMatch.group(0)!, ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    }

    // 提取显式季/部编号（如 `第二季`、`第4季`、`第12季`、`S2`、`Season 4`）
    int? seasonNum;
    final cnSeason = RegExp(r'第\s*(\d{1,2}|[一二两三四五六七八九十]+)\s*[季部]').firstMatch(work);
    if (cnSeason != null) {
      seasonNum = parseChineseOrArabicInt(cnSeason.group(1)!);
      work = work.replaceFirst(cnSeason.group(0)!, ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    } else {
      final enSeason = RegExp(r'(?:Season\s*|(?<=\s)S)(\d{1,2})\b', caseSensitive: false).firstMatch(work);
      if (enSeason != null) {
        seasonNum = int.tryParse(enSeason.group(1)!);
        work = work.replaceFirst(enSeason.group(0)!, ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
      }
    }

    // 提取 `baseTitle` 与 `arcName`
    var baseTitle = work;
    var arcName = '';

    // 1) 优先按显式标点分隔符拆分（中英文通用）：`凡人修仙传：星海飞驰`、`狐妖小红娘·镜花缘篇`、`The Dark Knight: ...`
    final punctSepMatch = RegExp(r'^(.+?)\s*[:：·•—|/｜]+\s*(.+)$').firstMatch(work);
    if (punctSepMatch != null) {
      var left = punctSepMatch.group(1)!.trim();
      var right = punctSepMatch.group(2)!.trim();
      right = right.replaceFirst(RegExp(r'^之+'), '').trim();
      if (left.length >= 2 && right.length >= 2) {
        baseTitle = left;
        arcName = right;
      }
    } else if (RegExp(r'[\u4E00-\u9FA5]').hasMatch(work)) {
      // 2) 含中文时按空格拆分：`凡人修仙传 慕兰之战`、`狐妖小红娘12 镜花缘篇`、`鬼灭之刃 柱训练篇`
      final wsSepMatch = RegExp(r'^(.+?)\s+(.+)$').firstMatch(work);
      if (wsSepMatch != null) {
        var left = wsSepMatch.group(1)!.trim();
        var right = wsSepMatch.group(2)!.trim();
        right = right.replaceFirst(RegExp(r'^之+'), '').trim();
        if (left.length >= 2 && right.length >= 2) {
          baseTitle = left;
          arcName = right;
        }
      } else {
        // 3) 无显式分隔符但含 `之` 连接篇章（如 `唐朝诡事录之西行`、`凡人修仙传之星海飞驰`）
        // 要求前缀至少 3 字且后缀至少 2 字，避免误拆 `鬼灭之刃`、`一人之下`、`天空之城`
        final zhiMatch = RegExp(r'^([\u4E00-\u9FA5a-zA-Z0-9]{3,})之([\u4E00-\u9FA5a-zA-Z0-9]{2,})$').firstMatch(work);
        if (zhiMatch != null) {
          baseTitle = zhiMatch.group(1)!.trim();
          arcName = zhiMatch.group(2)!.trim();
        }
      }
    }

    // 检查 `baseTitle` 末尾紧跟的短数字季号（如 `庆余年2`、`狐妖小红娘12`），排除四位年份（如 `歌手2024`）
    final trailingSeason = RegExp(r'^([\u4E00-\u9FA5a-zA-Z]{2,})(\d{1,2})$').firstMatch(baseTitle);
    if (trailingSeason != null) {
      final candidateNum = int.tryParse(trailingSeason.group(2)!);
      if (candidateNum != null && candidateNum >= 1 && candidateNum <= 25) {
        baseTitle = trailingSeason.group(1)!.trim();
        seasonNum ??= candidateNum;
      }
    }

    // 如果 arcName 以 `之` 开头（如 `年番3之外海风云` 剥离 `年番3` 后留下的 `之外海风云`）
    arcName = arcName.replaceFirst(RegExp(r'^之+'), '').trim();

    final baseKey = TextNormalizer.normalize(baseTitle);
    final arcCore = normalizeArcCore(arcName);

    return ParsedMediaTitle(
      raw: rawTitle,
      clean: clean,
      canonical: canonical,
      baseTitle: baseTitle,
      baseKey: baseKey.isEmpty ? canonical : baseKey,
      arcName: arcName,
      arcCore: arcCore,
      seasonNumber: seasonNum,
      nianfanNumber: nianfanNum,
      isNianfan: isNianfan,
      variants: variants,
    );
  }

  /// 从豆瓣 `aka` 列表或简介文本中解析显式的跨季全局集数区间：
  /// 例如 `凡人修仙传 第125-152集`、`斗破苍穹年番 第106-157集`、`吞噬星空 第86-130集`。
  static List<EpisodeRangeHint> parseEpisodeRangeHints(Iterable<String> texts) {
    final out = <EpisodeRangeHint>[];
    final seen = <String>{};
    final re = RegExp(
      r'^(.*?)\s*第\s*(\d{1,4})\s*[-~—–至到]\s*(\d{1,4})\s*[集话話]',
    );
    for (final raw in texts) {
      final s = HtmlCleaner.strip(raw).trim();
      if (s.isEmpty) continue;
      final m = re.firstMatch(s);
      if (m == null) continue;
      final start = int.tryParse(m.group(2)!);
      final end = int.tryParse(m.group(3)!);
      if (start == null || end == null || start <= 0 || end < start || end > 5000) {
        continue;
      }
      final containerTitle = m.group(1)!.trim();
      final containerKey = TextNormalizer.canonicalTitleKey(containerTitle);
      final fp = '$containerKey|$start-$end';
      if (!seen.add(fp)) continue;
      out.add(
        EpisodeRangeHint(
          containerTitle: containerTitle,
          containerKey: containerKey,
          startEpisode: start,
          endEpisode: end,
        ),
      );
    }
    return out;
  }

  /// 严格评估某个平台候选专辑/番剧是否匹配目标影片。
  static TitleMatchResult scoreCandidateTitle({
    required ParsedMediaTitle target,
    required String candidateTitle,
    List<String> candidateAliases = const [],
    String? candidateYear,
    String? targetYear,
    int? candidateEpisodeCount,
    int? targetEpisodeCount,
    bool allowDoubanSeasonAlias = false,
  }) {
    final cand = parseMediaTitle(candidateTitle);
    if (cand.canonical.isEmpty || target.canonical.isEmpty) {
      return TitleMatchResult.rejected;
    }

    // 1. 硬过滤变体不匹配（如目标不是动态漫/有声剧/解说/合集/剧场版，则直接拒绝）
    for (final flag in _hardVariantFlags) {
      if (cand.variants.contains(flag) && !target.variants.contains(flag)) {
        return TitleMatchResult.rejected;
      }
    }
    if (target.variants.contains('movie') && !cand.variants.contains('movie')) {
      // 目标明确是剧场版时，拒绝多集番剧
      if (candidateEpisodeCount != null && candidateEpisodeCount > 3) {
        return TitleMatchResult.rejected;
      }
    }

    // 非请求的配音版惩罚（不硬拒绝 `（日语）`，但 `日语版`/`粤配版` 降权或拒绝）
    var variantPenalty = 0;
    if (cand.variants.contains('dub_jp') && !target.variants.contains('dub_jp')) {
      return TitleMatchResult.rejected;
    }
    if (cand.variants.contains('dub_yue') && !target.variants.contains('dub_yue')) {
      return TitleMatchResult.rejected;
    }
    if (cand.variants.contains('dub_cn') && !target.variants.contains('dub_cn')) {
      variantPenalty -= 80;
    }
    if (cand.variants.contains('prologue') && !target.variants.contains('prologue')) {
      variantPenalty -= 180;
    }

    // 2. 完整规范标题完全一致
    if (cand.canonical == target.canonical) {
      return TitleMatchResult(
        accepted: true,
        score: 1000 + variantPenalty + _yearBonus(targetYear, candidateYear),
      );
    }

    // 3. 检查别名精确匹配（如 Bangumi infobox 别名 `凡人修仙传 慕兰之战篇`）
    if (candidateAliases.isNotEmpty) {
      for (final alias in candidateAliases) {
        final ap = parseMediaTitle(alias);
        if (ap.canonical.isEmpty) continue;
        if (ap.canonical == target.canonical) {
          return TitleMatchResult(
            accepted: true,
            score: 960 + variantPenalty + _yearBonus(targetYear, candidateYear),
            matchedViaAlias: true,
          );
        }
        if (target.arcCore.isNotEmpty &&
            ap.arcCore.isNotEmpty &&
            ap.arcCore == target.arcCore &&
            (ap.baseKey == target.baseKey ||
                cand.baseKey == target.baseKey ||
                _sharesPrefixBase(ap.baseKey, target.baseKey))) {
          return TitleMatchResult(
            accepted: true,
            score: 930 + variantPenalty + _yearBonus(targetYear, candidateYear),
            matchedViaAlias: true,
          );
        }
        if (target.baseKey == cand.baseKey &&
            target.arcCore.isNotEmpty &&
            TextNormalizer.normalize(alias).contains(target.arcCore)) {
          return TitleMatchResult(
            accepted: true,
            score: 910 + variantPenalty + _yearBonus(targetYear, candidateYear),
            matchedViaAlias: true,
          );
        }
      }
    }

    // 4. 根剧名必须一致（允许如 `斗破苍穹年番` 与 `斗破苍穹` 共享 baseKey）
    if (cand.baseKey != target.baseKey) {
      return TitleMatchResult.rejected;
    }

    final yBonus = _yearBonus(targetYear, candidateYear);
    final epBonus = _episodeCountBonus(targetEpisodeCount, candidateEpisodeCount);

    // Case A: 目标指定了篇章名（如 `凡人修仙传 慕兰之战`、`狐妖小红娘 镜花缘篇`、`鬼灭之刃 柱训练篇`、`唐朝诡事录之西行`）
    if (target.arcCore.isNotEmpty) {
      if (cand.arcCore.isNotEmpty) {
        if (cand.arcCore == target.arcCore) {
          return TitleMatchResult(
            accepted: true,
            score: 920 + variantPenalty + yBonus + epBonus,
          );
        }
        // 篇章名冲突（如 `刀匠村` vs `柱训练`、`长安` vs `西行`、`Dark Knight` vs `Dark Knight Rises`）
        return TitleMatchResult.rejected;
      }

      // 豆瓣/Bangumi 检索特例：如搜索 `凡人修仙传 慕兰之战` 返回 `凡人修仙传 年番4` / `第五季`
      if (allowDoubanSeasonAlias &&
          (cand.nianfanNumber != null || cand.seasonNumber != null)) {
        return TitleMatchResult(
          accepted: true,
          score: 680 + variantPenalty + yBonus + epBonus,
        );
      }

      // 候选没有篇章名，也没有冲突的显式单季编号（或本身是连续大合集/年番） -> 作为父级连续容器接受
      if (cand.seasonNumber == null && cand.nianfanNumber == null) {
        return TitleMatchResult(
          accepted: true,
          score: 450 + variantPenalty,
          isParentContainer: true,
        );
      }
      return TitleMatchResult.rejected;
    }

    // Case B: 目标指定了年番序号（如 `斗破苍穹 年番4`、`凡人修仙传 年番4`）
    if (target.nianfanNumber != null) {
      if (cand.nianfanNumber != null) {
        if (cand.nianfanNumber == target.nianfanNumber) {
          return TitleMatchResult(
            accepted: true,
            score: 940 + variantPenalty + yBonus + epBonus,
          );
        }
        return TitleMatchResult.rejected;
      }
      // 连续 `年番` 容器（如腾讯 `斗破苍穹年番` 含 200+ 集）
      if (cand.isNianfan && cand.arcCore.isEmpty && cand.seasonNumber == null) {
        return TitleMatchResult(
          accepted: true,
          score: 620 + variantPenalty,
          isParentContainer: true,
        );
      }
      // 根系列连续大容器（如 B站 `凡人修仙传` 含 206 集）
      if (!cand.isNianfan && cand.arcCore.isEmpty && cand.seasonNumber == null) {
        return TitleMatchResult(
          accepted: true,
          score: 450 + variantPenalty,
          isParentContainer: true,
        );
      }
      return TitleMatchResult.rejected;
    }

    // Case C: 目标仅标注了泛指 `年番`（如 `斗破苍穹 年番`）
    if (target.isNianfan) {
      if (cand.isNianfan && cand.nianfanNumber == null && cand.arcCore.isEmpty) {
        return TitleMatchResult(
          accepted: true,
          score: 940 + variantPenalty + yBonus + epBonus,
        );
      }
      if (!cand.isNianfan && cand.seasonNumber == null && cand.arcCore.isEmpty) {
        return TitleMatchResult(
          accepted: true,
          score: 520 + variantPenalty,
          isParentContainer: true,
        );
      }
      return TitleMatchResult.rejected;
    }

    // Case D: 目标指定了季数（如 `庆余年 第二季`、`吞噬星空 第四季`、`完美世界 第一季`）
    if (target.seasonNumber != null) {
      final ts = target.seasonNumber!;
      if (cand.seasonNumber != null) {
        if (cand.seasonNumber == ts) {
          return TitleMatchResult(
            accepted: true,
            score: 940 + variantPenalty + yBonus + epBonus,
          );
        }
        return TitleMatchResult.rejected;
      }
      if (ts == 1 && cand.arcCore.isEmpty && !cand.isNianfan) {
        return TitleMatchResult(
          accepted: true,
          score: 880 + variantPenalty + yBonus + epBonus,
        );
      }
      if (ts > 1 && cand.arcCore.isEmpty && cand.nianfanNumber == null) {
        // 连续母合集（如 `吞噬星空` 对应 `吞噬星空 第四季`）
        return TitleMatchResult(
          accepted: true,
          score: 420 + variantPenalty,
          isParentContainer: true,
        );
      }
      return TitleMatchResult.rejected;
    }

    // Case E: 目标没有篇章/分季限定（如 `凡人修仙传`、`名侦探柯南`、`庆余年`、`遮天`、`仙逆`）
    if (cand.arcCore.isNotEmpty) {
      // 拒绝衍生/续作/特定篇章（如 `名侦探柯南：犯人犯泽先生`、`唐朝诡事录之西行` 冒充 `唐朝诡事录`）
      return TitleMatchResult.rejected;
    }
    if (cand.nianfanNumber != null && cand.nianfanNumber! > 1) {
      return TitleMatchResult.rejected;
    }
    if (cand.seasonNumber != null && cand.seasonNumber! > 1) {
      return TitleMatchResult.rejected;
    }
    if (cand.seasonNumber == 1) {
      return TitleMatchResult(
        accepted: true,
        score: 820 + variantPenalty + yBonus + epBonus,
      );
    }
    return TitleMatchResult(
      accepted: true,
      score: 950 + variantPenalty + yBonus + epBonus,
    );
  }

  static bool _sharesPrefixBase(String a, String b) {
    if (a.length < 2 || b.length < 2) return false;
    return a.startsWith(b.substring(0, 2)) || b.startsWith(a.substring(0, 2));
  }

  static int _yearBonus(String? targetYear, String? candidateYear) {
    final ty = _extractYear(targetYear);
    final cy = _extractYear(candidateYear);
    if (ty == null || cy == null) return 0;
    final diff = (ty - cy).abs();
    if (diff == 0) return 35;
    if (diff == 1) return 10;
    if (diff >= 3) return -30;
    return 0;
  }

  static int? _extractYear(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    final m = RegExp(r'(19\d{2}|20\d{2})').firstMatch(raw);
    return m == null ? null : int.tryParse(m.group(1)!);
  }

  static int _episodeCountBonus(int? targetCount, int? candCount) {
    if (targetCount == null || targetCount <= 1 || candCount == null || candCount <= 1) {
      return 0;
    }
    final diff = (targetCount - candCount).abs();
    if (diff == 0) return 30;
    if (diff <= 2) return 12;
    return 0;
  }

  /// 判断某个平台分集条目是否为预告/花絮/彩蛋等非正片内容。
  static bool isExtraEpisode({
    String title = '',
    String longTitle = '',
    String badge = '',
    int? sectionType,
    bool isTrailer = false,
  }) {
    if (isTrailer) return true;
    if (sectionType != null && sectionType != 0) return true;
    if (badge.contains('预告') || badge.contains('花絮') || badge.contains('PV')) {
      return true;
    }
    final combined = '$title $longTitle'.trim();
    if (combined.isEmpty) return false;
    // 如果本身没有正片集数却含彩蛋/专访/花絮/预告字样，判定为非正片
    if (_extraKeywordRegex.hasMatch(combined)) {
      // B站部分正片标题可能含剧名里的词，但不会直接是 `预告`/`花絮`/`专访`/`彩蛋` 作为主体
      if (RegExp(r'(?:预告|花絮|彩蛋|专访|特辑|幕后|片花|看点|抢先看|导视|宣传片|先导片|PV\d*)', caseSensitive: false)
          .hasMatch(combined)) {
        return true;
      }
    }
    return false;
  }

  /// 在已过滤正片的平台分集列表中，综合多维信号自适应解析出与当前播放视频精确对应的分集：
  /// 1) 平台分集内篇章名匹配（含序章长度/时长自适应消歧，如 `慕兰之战30`、`星海飞驰序章1..4` vs `星海飞驰1..48`）；
  /// 2) 豆瓣官方播放链接直指起点 ID（如 B站 `ep3854801`、爱奇艺 `tvid`、腾讯 `vid`）；
  /// 3) 豆瓣别名中的跨季全局集数区间（如 `凡人修仙传 第125-152集`、`斗破苍穹年番 第106-157集`）；
  /// 4) Bangumi 官方分集 `ep -> sort` 与分集名/时长映射；
  /// 5) 反向分季适配（源站用全局编号 `第56-63集` 而平台按单季 `1-8` 编号）；
  /// 6) 时长一致性验证 + 越界保护（绝不静默 clamp 到最后一集）+ 手动集数偏移支持。
  static ResolvedEpisodeMatch? resolveEpisodeInList({
    required List<PlatformEpisode> episodes,
    required AdaptiveEpisodeContext context,
    required bool isParentContainer,
    required String platformAlbumTitle,
    String? platformAnchorId,
  }) {
    final realEps = episodes.where((e) => !e.isExtra).toList(growable: false);
    if (realEps.isEmpty) return null;

    final userEp = context.userEpisode;
    final stats = context.sourceStats;
    final localPos = stats.localPosition1Based ?? userEp.episodeNumber;
    final manualOffset = context.manualEpisodeOffset;

    // 确定该平台是否实际是一个连续多季合集（即使标题相似，如豆瓣直链 `season/28747` + `ep3854801`）
    final effectiveParentContainer = _inferIsParentContainer(
      declaredParent: isParentContainer,
      realEps: realEps,
      context: context,
      platformAnchorId: platformAnchorId,
    );

    if (!effectiveParentContainer) {
      return _resolveDirectSeasonEpisode(
        realEps: realEps,
        context: context,
        localPos: localPos,
        manualOffset: manualOffset,
      );
    }

    // ==================== 连续母合集自适应解析 ====================
    final candidates = <int, _ScoredCandidate>{};
    void addCandidate(int idx, int score, String strategy) {
      if (idx < 0 || idx >= realEps.length) return;
      final prev = candidates[idx];
      if (prev == null) {
        candidates[idx] = _ScoredCandidate(
          index: idx,
          score: score,
          strategies: [strategy],
        );
      } else {
        // 多信号达成一致时叠加共识奖励
        candidates[idx] = _ScoredCandidate(
          index: idx,
          score: prev.score + score + 35,
          strategies: [...prev.strategies, strategy],
        );
      }
    }

    // 信号 1：平台分集自带篇章名匹配（如 B站 `long_title="慕兰之战30"` / `外海风云1` / `星海飞驰序章1`）
    final arcKeywords = context.collectArcKeywords();
    if (arcKeywords.isNotEmpty) {
      _proposeByArcTitles(
        realEps: realEps,
        arcKeywords: arcKeywords,
        context: context,
        localPos: localPos,
        addCandidate: addCandidate,
      );
    }

    // 信号 2：豆瓣官方 vendor 直链起点 ID（如 B站 `ep3854801`、`ep1231533`、`ep762895`）
    if (platformAnchorId != null && platformAnchorId.isNotEmpty) {
      final anchorIdx = realEps.indexWhere((e) => e.anchorId == platformAnchorId);
      if (anchorIdx >= 0) {
        final anchorEpNum = realEps[anchorIdx].epNumber ?? (anchorIdx + 1);
        final targetIdx = _mapUserEpisodeWithAnchor(
          realEps: realEps,
          anchorIdx: anchorIdx,
          anchorEpNum: anchorEpNum,
          userEp: userEp,
          stats: stats,
          localPos: localPos,
        );
        if (targetIdx != null) {
          addCandidate(targetIdx, 115, 'douban_anchor_id');
        }
      }
    }

    // 信号 3：豆瓣别名中的全局集数区间（如 `斗破苍穹年番 第106-157集`、`吞噬星空 第86-130集`）
    final rangeHints = context.douban?.rangeHints ?? const <EpisodeRangeHint>[];
    if (rangeHints.isNotEmpty) {
      final pickedHint = selectBestRangeHint(
        hints: rangeHints,
        platformAlbumTitle: platformAlbumTitle,
        platformMaxEp: _maxEpisodeNumber(realEps),
        sourceTotalEpisodes: stats.totalEpisodes,
      );
      if (pickedHint != null) {
        final globalEp = _resolveGlobalEpFromStart(
          startEp: pickedHint.startEpisode,
          endEp: pickedHint.endEpisode,
          userEp: userEp,
          stats: stats,
          localPos: localPos,
        );
        final idx = _findIndexByEpisodeNumber(realEps, globalEp);
        if (idx != null) {
          addCandidate(idx, 105, 'douban_aka_range');
        }
      }
    }

    // 信号 4：Bangumi 官方分集 `ep -> sort` 与分集名映射
    final bgm = context.bangumi;
    if (bgm != null && bgm.epToSort.isNotEmpty) {
      final firstSort = bgm.firstSort ?? bgm.epToSort.values.reduce((a, b) => a < b ? a : b);
      // 关键守卫：当在连续母合集里定位子篇章/后续季时，仅当 Bangumi 自身采用全局累计编号（firstSort > 1）
      // 才可用 `ep -> sort` 映射；若 Bangumi 从 1 重新计数（如《狐妖小红娘 镜花缘篇》sort=1..10），
      // 绝不能把它当成母合集第 1..10 集（否则会误拉第 1 季弹幕）！
      final bgmUsesGlobalNumbering = firstSort > 1;
      if (bgmUsesGlobalNumbering) {
        int? targetGlobalEp;
        if (userEp.hasExplicitNumber &&
            bgm.sortToEp.containsKey(userEp.episodeNumber) &&
            (stats.firstEpisodeNumber != null && stats.firstEpisodeNumber! >= firstSort - 2 ||
                userEp.episodeNumber >= firstSort)) {
          // 源站本身已采用全局编号
          targetGlobalEp = userEp.episodeNumber;
        } else {
          targetGlobalEp = bgm.epToSort[userEp.episodeNumber] ??
              bgm.epToSort[localPos] ??
              (firstSort + localPos - 1);
        }
        final idx = _findIndexByEpisodeNumber(realEps, targetGlobalEp);
        if (idx != null) {
          var bonus = 100;
          // 如果 Bangumi 总集数与源站集数吻合，进一步加分（区分 48 集星海飞驰与 52 集含序章）
          if (bgm.totalEpisodes != null &&
              stats.totalEpisodes != null &&
              (bgm.totalEpisodes! - stats.totalEpisodes!).abs() <= 1) {
            bonus += 25;
          }
          addCandidate(idx, bonus, 'bangumi_sort');
        }
      }

      // 分集副标题精确匹配（如 Bangumi `name="慕兰之战30"` 直接命中 B站 `long_title="慕兰之战30"`，跳过泛化“第X集”）
      final bgmName = bgm.epToName[userEp.episodeNumber] ?? bgm.epToName[localPos];
      if (bgmName != null &&
          bgmName.trim().length >= 3 &&
          !RegExp(r'^第?\s*\d+\s*[集话話期回]?$').hasMatch(bgmName.trim())) {
        final normBgmName = TextNormalizer.normalize(bgmName);
        for (var i = 0; i < realEps.length; i++) {
          final lt = TextNormalizer.normalize(realEps[i].longTitle);
          if (lt.isNotEmpty && lt == normBgmName) {
            addCandidate(i, 95, 'bangumi_ep_name');
            break;
          }
        }
      }
    }

    // 安全守卫：母合集若没有任何锚点/篇章/区间命中，绝不盲目回退到第 1..N 集污染弹幕！
    if (candidates.isEmpty) {
      if (manualOffset != 0) {
        final predicted = predictTargetEpisodeNumber(
          context: context,
          isParentContainer: true,
          platformAlbumTitle: platformAlbumTitle,
          platformMaxEp: _maxEpisodeNumber(realEps),
        );
        if (predicted != null) {
          final pIdx = _findIndexByEpisodeNumber(realEps, predicted);
          if (pIdx != null) {
            return ResolvedEpisodeMatch(
              episode: realEps[pIdx],
              score: 70,
              strategy: 'predicted_manual($manualOffset)',
            );
          }
        }
        final manualTarget = userEp.episodeNumber + manualOffset;
        final idx = _findIndexByEpisodeNumber(realEps, manualTarget);
        if (idx != null) {
          return ResolvedEpisodeMatch(
            episode: realEps[idx],
            score: 60,
            strategy: 'manual_offset',
          );
        }
      }
      // 仅当源站本身已经给出了明确的高位全局集号（如源站标题是 `凡人修仙传 慕兰之战`，但集号直接写 `第206集`）
      if (userEp.hasExplicitNumber &&
          stats.firstEpisodeNumber != null &&
          stats.firstEpisodeNumber! > 10 &&
          userEp.episodeNumber <= _maxEpisodeNumber(realEps)) {
        final idx = _findIndexByEpisodeNumber(realEps, userEp.episodeNumber);
        if (idx != null) {
          return ResolvedEpisodeMatch(
            episode: realEps[idx],
            score: 75,
            strategy: 'explicit_global_ep',
          );
        }
      }
      return null;
    }

    // 综合时长一致性打分，选出置信度最高的候选
    final playDur = context.playingDurationSec;
    _ScoredCandidate? best;
    for (final cand in candidates.values) {
      var totalScore = cand.score;
      final epDur = realEps[cand.index].durationSec;
      if (playDur != null && playDur > 60 && epDur != null && epDur > 60) {
        final diff = (playDur - epDur).abs();
        if (diff <= 15) {
          totalScore += 45;
        } else if (diff <= 45) {
          totalScore += 20;
        } else if (diff <= 90) {
          totalScore += 5;
        } else if (diff >= 180) {
          totalScore -= 40;
        }
      }
      final scored = _ScoredCandidate(
        index: cand.index,
        score: totalScore,
        strategies: cand.strategies,
      );
      if (best == null || scored.score > best.score) {
        best = scored;
      }
    }

    if (best == null) return null;

    // 应用用户手动集数微调（若有）
    final finalIdx = best.index + manualOffset;
    if (finalIdx < 0 || finalIdx >= realEps.length) return null;

    return ResolvedEpisodeMatch(
      episode: realEps[finalIdx],
      score: best.score,
      strategy: manualOffset == 0
          ? best.strategies.join('+')
          : '${best.strategies.join('+')}+manual($manualOffset)',
    );
  }

  /// 预测目标在某个连续平台上的全局集数（用于爱奇艺/腾讯分页 API 直接跳转到正确的第 N 页，避免拉取全部页面）。
  static int? predictTargetEpisodeNumber({
    required AdaptiveEpisodeContext context,
    required bool isParentContainer,
    required String platformAlbumTitle,
    int? platformMaxEp,
  }) {
    final userEp = context.userEpisode;
    final stats = context.sourceStats;
    final localPos = stats.localPosition1Based ?? userEp.episodeNumber;
    final manualOffset = context.manualEpisodeOffset;

    if (!isParentContainer) {
      var ep = userEp.episodeNumber;
      if (platformMaxEp != null &&
          platformMaxEp > 0 &&
          ep > platformMaxEp &&
          stats.firstEpisodeNumber != null &&
          stats.firstEpisodeNumber! > 1 &&
          localPos <= platformMaxEp) {
        ep = localPos;
      }
      final adjusted = ep + manualOffset;
      return adjusted > 0 ? adjusted : null;
    }

    // 1. 优先用豆瓣别名全局区间（如 `斗破苍穹年番 第158-219集`）
    final hints = context.douban?.rangeHints ?? const <EpisodeRangeHint>[];
    if (hints.isNotEmpty) {
      final picked = selectBestRangeHint(
        hints: hints,
        platformAlbumTitle: platformAlbumTitle,
        platformMaxEp: platformMaxEp ?? 5000,
        sourceTotalEpisodes: stats.totalEpisodes,
      );
      if (picked != null) {
        final g = _resolveGlobalEpFromStart(
          startEp: picked.startEpisode,
          endEp: picked.endEpisode,
          userEp: userEp,
          stats: stats,
          localPos: localPos,
        );
        final adjusted = g + manualOffset;
        return adjusted > 0 ? adjusted : null;
      }
    }

    // 2. Bangumi `ep -> sort`（仅当 Bangumi 采用全局累计编号 firstSort > 1 时有效）
    final bgm = context.bangumi;
    if (bgm != null && bgm.epToSort.isNotEmpty) {
      final firstSort = bgm.firstSort ?? bgm.epToSort.values.reduce((a, b) => a < b ? a : b);
      if (firstSort > 1) {
        int? g;
        if (userEp.hasExplicitNumber &&
            bgm.sortToEp.containsKey(userEp.episodeNumber) &&
            userEp.episodeNumber >= firstSort) {
          g = userEp.episodeNumber;
        } else {
          g = bgm.epToSort[userEp.episodeNumber] ??
              bgm.epToSort[localPos] ??
              (firstSort + localPos - 1);
        }
        final adjusted = g + manualOffset;
        return adjusted > 0 ? adjusted : null;
      }
    }

    // 3. 若用户显式使用全局集号或手动偏移
    if (manualOffset != 0) {
      final adjusted = userEp.episodeNumber + manualOffset;
      return adjusted > 0 ? adjusted : null;
    }
    if (stats.firstEpisodeNumber != null && stats.firstEpisodeNumber! > 10) {
      return userEp.episodeNumber;
    }
    return null;
  }

  /// 在多个豆瓣 `aka` 集数区间中（如同时存在 `斗破苍穹年番 第158-219集` 和 `斗破苍穹 第218-279集`），
  /// 依据当前平台专辑标题与最大集数选出最匹配的一个区间。
  static EpisodeRangeHint? selectBestRangeHint({
    required List<EpisodeRangeHint> hints,
    required String platformAlbumTitle,
    required int platformMaxEp,
    int? sourceTotalEpisodes,
  }) {
    if (hints.isEmpty) return null;
    final albumKey = TextNormalizer.canonicalTitleKey(platformAlbumTitle);
    EpisodeRangeHint? best;
    var bestScore = -10000;

    for (final h in hints) {
      var score = 0;
      if (albumKey.isNotEmpty && h.containerKey.isNotEmpty) {
        if (h.containerKey == albumKey) {
          score += 100;
        } else if (albumKey.contains(h.containerKey) ||
            h.containerKey.contains(albumKey)) {
          score += 40;
        }
        // `年番` 一致性加权
        final albumHasNianfan = albumKey.contains('年番');
        final hintHasNianfan = h.containerKey.contains('年番');
        if (albumHasNianfan == hintHasNianfan) {
          score += 35;
        } else {
          score -= 35;
        }
      }
      if (platformMaxEp > 0) {
        if (h.startEpisode <= platformMaxEp) {
          score += 30;
          if (h.endEpisode <= platformMaxEp + 5) {
            score += 15;
          }
        } else {
          // 起点已超出该平台当前总集数，大幅扣分
          score -= 120;
        }
      }
      if (sourceTotalEpisodes != null && sourceTotalEpisodes > 0) {
        if ((h.count - sourceTotalEpisodes).abs() <= 2) {
          score += 15;
        }
      }
      if (score > bestScore) {
        bestScore = score;
        best = h;
      }
    }
    return best;
  }

  static bool _inferIsParentContainer({
    required bool declaredParent,
    required List<PlatformEpisode> realEps,
    required AdaptiveEpisodeContext context,
    required String? platformAnchorId,
  }) {
    if (declaredParent) return true;
    // 即使是通过豆瓣直链进入的 B站 season（如 `season/28747`），若满足以下任一特征，也属于连续母合集：
    // 1) 豆瓣 vendor 直指的起点 ID 不在列表头部（说明该季只是母合集中的后半段篇章）
    if (platformAnchorId != null && platformAnchorId.isNotEmpty) {
      final anchorIdx = realEps.indexWhere((e) => e.anchorId == platformAnchorId);
      if (anchorIdx > 0) return true;
    }
    // 2) 目标标题带篇章/分季限定，且平台分集数远超本季集数
    if (context.userTitle.hasSeriesQualifier) {
      final expectedCount =
          context.douban?.episodesCount ?? context.sourceStats.totalEpisodes;
      if (expectedCount != null &&
          expectedCount > 0 &&
          realEps.length > expectedCount + 12) {
        return true;
      }
      if ((context.douban?.rangeHints.any((h) => h.startEpisode > 1) ?? false) &&
          realEps.length > 40) {
        return true;
      }
      if (context.bangumi != null &&
          (context.bangumi!.firstSort ?? 1) > 1 &&
          realEps.length >= context.bangumi!.firstSort!) {
        return true;
      }
    }
    return false;
  }

  static ResolvedEpisodeMatch? _resolveDirectSeasonEpisode({
    required List<PlatformEpisode> realEps,
    required AdaptiveEpisodeContext context,
    required int localPos,
    required int manualOffset,
  }) {
    final userEp = context.userEpisode;
    final stats = context.sourceStats;
    final maxEp = _maxEpisodeNumber(realEps);

    // 1. 常规集数直接匹配
    var desiredEp = userEp.episodeNumber;

    // 2. 反向分季自适应：源站采用跨季全局集号（如 `鬼灭之刃 柱训练篇 第56-63集`），而平台该季为 `1-8`
    if (desiredEp > maxEp && maxEp > 0) {
      if (context.bangumi != null &&
          context.bangumi!.sortToEp.containsKey(desiredEp)) {
        final mappedLocal = context.bangumi!.sortToEp[desiredEp]!;
        if (mappedLocal >= 1 && mappedLocal <= maxEp) {
          desiredEp = mappedLocal;
        }
      } else if (stats.firstEpisodeNumber != null &&
          stats.firstEpisodeNumber! > 1 &&
          localPos >= 1 &&
          localPos <= maxEp) {
        desiredEp = localPos;
      }
    }

    // 3. 若单集标题含次级集号（如 `第206集(慕兰之战第30集)`）且主集号超出该分季平台范围
    if (desiredEp > maxEp &&
        userEp.secondaryEpisodeNumber != null &&
        userEp.secondaryEpisodeNumber! >= 1 &&
        userEp.secondaryEpisodeNumber! <= maxEp) {
      desiredEp = userEp.secondaryEpisodeNumber!;
    }

    // 4. 优先按平台显式 `epNumber` 精确查找（分页片断下先叠加 manualOffset 再查找）
    final hasExplicitNumbers = realEps.any((e) => e.epNumber != null);
    if (hasExplicitNumbers) {
      final adjustedEp = desiredEp + manualOffset;
      if (adjustedEp <= 0) return null;
      final idx = _findIndexByEpisodeNumber(realEps, adjustedEp);
      if (idx != null) {
        return ResolvedEpisodeMatch(
          episode: realEps[idx],
          score: 100,
          strategy: manualOffset == 0
              ? 'direct_ep'
              : 'direct_ep+manual($manualOffset)',
        );
      }
    }

    int? baseIdx = _findIndexByEpisodeNumber(realEps, desiredEp);

    // 5. 若平台未提供数字 epNumber（或标题为分集名），检查行内副标题或 1-based 顺序位置
    if (baseIdx == null && userEp.inlineSubtitle.length >= 2) {
      final subNorm = TextNormalizer.normalize(userEp.inlineSubtitle);
      for (var i = 0; i < realEps.length; i++) {
        final candNorm = TextNormalizer.normalize(
          '${realEps[i].longTitle} ${realEps[i].title}',
        );
        if (candNorm.contains(subNorm)) {
          baseIdx = i;
          break;
        }
      }
    }
    if (baseIdx == null &&
        !hasExplicitNumbers &&
        desiredEp >= 1 &&
        desiredEp <= realEps.length) {
      baseIdx = desiredEp - 1;
    }

    // 电影/单集特例（双方都只有 1 集正片）
    if (baseIdx == null &&
        realEps.length == 1 &&
        desiredEp == 1 &&
        manualOffset == 0) {
      baseIdx = 0;
    }

    if (baseIdx == null) return null;

    final finalIdx = baseIdx + manualOffset;
    if (finalIdx < 0 || finalIdx >= realEps.length) return null;

    return ResolvedEpisodeMatch(
      episode: realEps[finalIdx],
      score: 100,
      strategy: manualOffset == 0
          ? 'direct_ep'
          : 'direct_ep+manual($manualOffset)',
    );
  }

  static void _proposeByArcTitles({
    required List<PlatformEpisode> realEps,
    required List<String> arcKeywords,
    required AdaptiveEpisodeContext context,
    required int localPos,
    required void Function(int idx, int score, String strategy) addCandidate,
  }) {
    final userEp = context.userEpisode;
    final stats = context.sourceStats;

    for (final kw in arcKeywords) {
      final allArcIndices = <int>[];
      final mainArcIndices = <int>[]; // 排除「序章」后的正文篇章分集

      for (var i = 0; i < realEps.length; i++) {
        final ltNorm = TextNormalizer.normalize(realEps[i].longTitle);
        final tNorm = TextNormalizer.normalize(realEps[i].title);
        final uNorm = TextNormalizer.normalize(realEps[i].unionTitle);
        final matched = ltNorm.contains(kw) || tNorm.contains(kw) || uNorm.contains(kw);
        if (!matched) continue;
        allArcIndices.add(i);
        final isPrologue = realEps[i].longTitle.contains('序章') ||
            realEps[i].title.contains('序章');
        if (!isPrologue) {
          mainArcIndices.add(i);
        }
      }

      if (allArcIndices.isEmpty) continue;

      void evaluateBlock(
        List<int> block,
        String tag,
        int baseBonus, {
        required bool preferLocalTitleNum,
      }) {
        if (block.isEmpty) return;
        final firstEpNum = realEps[block.first].epNumber ?? (block.first + 1);
        final lastEpNum = realEps[block.last].epNumber ?? (block.last + 1);

        // 1) 若源站本身已经是全局编号（如 177..206）
        if (userEp.hasExplicitNumber &&
            userEp.episodeNumber >= firstEpNum &&
            userEp.episodeNumber <= lastEpNum) {
          for (final idx in block) {
            if (realEps[idx].epNumber == userEp.episodeNumber) {
              addCandidate(idx, 130 + baseBonus, '${tag}_global');
              return;
            }
          }
        }

        // 2) 在篇章内用局部集数匹配
        final targetLocal =
            (userEp.secondaryEpisodeNumber != null &&
                    userEp.secondaryEpisodeNumber! <= block.length)
                ? userEp.secondaryEpisodeNumber!
                : (userEp.episodeNumber <= block.length ? userEp.episodeNumber : localPos);

        // 仅正文篇章块尝试按副标题内局部集号精准命中（如 `慕兰之战30` / `外海风云1`）
        if (preferLocalTitleNum) {
          for (final idx in block) {
            final arcLocalNum = _extractArcLocalNumber(realEps[idx].longTitle, kw);
            if (arcLocalNum != null && arcLocalNum == targetLocal) {
              var bonus = baseBonus;
              if (stats.totalEpisodes != null &&
                  (block.length - stats.totalEpisodes!).abs() <= 1) {
                bonus += 35;
              }
              addCandidate(idx, 125 + bonus, '${tag}_local_title');
              return;
            }
          }
        }

        // 按篇章内相对顺序索引命中（含序章整体 52 集或无局部数字后缀的篇章）
        final rel = targetLocal - 1;
        if (rel >= 0 && rel < block.length) {
          var bonus = baseBonus;
          if (stats.totalEpisodes != null &&
              (block.length - stats.totalEpisodes!).abs() <= 1) {
            bonus += 35;
          }
          addCandidate(block[rel], 110 + bonus, '${tag}_offset');
        }
      }

      if (mainArcIndices.isNotEmpty && mainArcIndices.length != allArcIndices.length) {
        // 同时存在「序章 + 正文」（如星海飞驰序章 4 集 + 星海飞驰 48 集 = 52 集）
        // 两条候选分别以「跳过序章」与「包含序章」提交，交由总集数与播放时长自动消歧！
        final total = stats.totalEpisodes;
        final mainBias = (total != null && (mainArcIndices.length - total).abs() <= 1) ? 20 : 0;
        final allBias = (total != null && (allArcIndices.length - total).abs() <= 1) ? 20 : 0;
        evaluateBlock(mainArcIndices, 'arc_main', mainBias, preferLocalTitleNum: true);
        evaluateBlock(allArcIndices, 'arc_full', allBias, preferLocalTitleNum: false);
      } else {
        evaluateBlock(allArcIndices, 'arc', 10, preferLocalTitleNum: true);
      }
      // 命中首个高置信篇章关键词即可停止，避免次级别名干扰
      break;
    }
  }

  static int? _extractArcLocalNumber(String longTitle, String arcCore) {
    if (longTitle.isEmpty) return null;
    final norm = TextNormalizer.normalize(longTitle);
    final pos = norm.indexOf(arcCore);
    if (pos < 0) return null;
    final after = norm.substring(pos + arcCore.length);
    if (after.startsWith('序章')) return null;
    final m = RegExp(r'^第?(\d{1,3})').firstMatch(after);
    return m == null ? null : int.tryParse(m.group(1)!);
  }

  static int? _mapUserEpisodeWithAnchor({
    required List<PlatformEpisode> realEps,
    required int anchorIdx,
    required int anchorEpNum,
    required ParsedEpisodeTitle userEp,
    required SourceLineEpisodeStats stats,
    required int localPos,
  }) {
    // 源站已使用全局编号（例如首集就是第 177 集，当前播第 206 集）
    final sourceUsesGlobal = userEp.hasExplicitNumber &&
        ((stats.firstEpisodeNumber != null &&
                stats.firstEpisodeNumber! >= anchorEpNum - 2) ||
            userEp.episodeNumber >= anchorEpNum);
    if (sourceUsesGlobal) {
      return _findIndexByEpisodeNumber(realEps, userEp.episodeNumber);
    }

    final relEp = (userEp.secondaryEpisodeNumber != null &&
            userEp.secondaryEpisodeNumber! < anchorEpNum)
        ? userEp.secondaryEpisodeNumber!
        : (userEp.episodeNumber < anchorEpNum ? userEp.episodeNumber : localPos);
    final idx = anchorIdx + relEp - 1;
    if (idx < 0 || idx >= realEps.length) return null;
    return idx;
  }

  static int _resolveGlobalEpFromStart({
    required int startEp,
    required int endEp,
    required ParsedEpisodeTitle userEp,
    required SourceLineEpisodeStats stats,
    required int localPos,
  }) {
    final sourceUsesGlobal = userEp.hasExplicitNumber &&
        ((stats.firstEpisodeNumber != null &&
                stats.firstEpisodeNumber! >= startEp - 2) ||
            (userEp.episodeNumber >= startEp && userEp.episodeNumber <= endEp + 5));
    if (sourceUsesGlobal) return userEp.episodeNumber;
    final rel = userEp.hasExplicitNumber && userEp.episodeNumber <= (endEp - startEp + 10)
        ? userEp.episodeNumber
        : localPos;
    return startEp + rel - 1;
  }

  static int? _findIndexByEpisodeNumber(
    List<PlatformEpisode> realEps,
    int targetEpNum,
  ) {
    for (var i = 0; i < realEps.length; i++) {
      if (realEps[i].epNumber == targetEpNum) return i;
    }
    return null;
  }

  static int _maxEpisodeNumber(List<PlatformEpisode> realEps) {
    var best = 0;
    for (final e in realEps) {
      final n = e.epNumber ?? (e.index + 1);
      if (n > best) best = n;
    }
    return best;
  }
}

class _ScoredCandidate {
  const _ScoredCandidate({
    required this.index,
    required this.score,
    required this.strategies,
  });

  final int index;
  final int score;
  final List<String> strategies;
}
