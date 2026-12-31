import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:your_cinema/data/models/community_models.dart';
import 'package:your_cinema/services/danmaku_episode_matcher.dart';
import 'package:your_cinema/services/danmaku_service.dart';
import 'package:your_cinema/ui/widgets/danmaku_overlay.dart';
import 'package:your_cinema/ui/widgets/danmaku_settings_panel.dart';

/// 构造模拟 B站《凡人修仙传》完整连续 206 集正片列表（还原真实篇章与时长分布）
List<PlatformEpisode> _buildFanrenContinuousEpisodes() {
  final eps = <PlatformEpisode>[];
  void addArc(
    String prefix,
    int count,
    int startGlobal,
    int startAnchorId, {
    int baseDurationSec = 1200,
    bool zeroPad = false,
  }) {
    for (var i = 0; i < count; i++) {
      final global = startGlobal + i;
      final local = i + 1;
      final localStr = zeroPad ? local.toString().padLeft(2, '0') : '$local';
      eps.add(
        PlatformEpisode(
          id: '${4000000 + global}',
          anchorId: '${startAnchorId + i}',
          index: eps.length,
          epNumber: global,
          title: '第$global话 $prefix$localStr',
          longTitle: '$prefix$localStr',
          durationSec: (global == 206)
              ? 1262
              : (global == 73)
                  ? 1692
                  : (global == 77)
                      ? 1160
                      : baseDurationSec,
        ),
      );
    }
  }

  addArc('凡人风起天南', 17, 1, 733316);
  addArc('燕家堡之战', 4, 18, 733333);
  addArc('魔道争锋', 25, 22, 428988);
  addArc('再别天南', 14, 47, 471898);
  addArc('初入星海', 12, 61, 471912);
  addArc('星海飞驰序章', 4, 73, 762895);
  addArc('星海飞驰', 48, 77, 785516);
  addArc('外海风云', 28, 125, 1231533);
  addArc('重返天南', 24, 153, 1231561);
  addArc('慕兰之战', 30, 177, 3854801, zeroPad: true);
  return eps;
}

void main() {
  group('DanmakuEpisodeMatcher.parseEpisodeTitle', () {
    test('extracts exact episode number despite 4K/1080P/S02E05/Chinese numerals', () {
      expect(
        DanmakuEpisodeMatcher.parseEpisodeTitle('第30集', 29).episodeNumber,
        30,
      );
      expect(
        DanmakuEpisodeMatcher.parseEpisodeTitle('4K第05集', 4).episodeNumber,
        5,
      );
      expect(
        DanmakuEpisodeMatcher.parseEpisodeTitle('1080P第12集', 11).episodeNumber,
        12,
      );
      expect(
        DanmakuEpisodeMatcher.parseEpisodeTitle('HD中字', 0).episodeNumber,
        1,
      );
      expect(
        DanmakuEpisodeMatcher.parseEpisodeTitle('4K蓝光正片', 0).episodeNumber,
        1,
      );

      final se = DanmakuEpisodeMatcher.parseEpisodeTitle('S02E05', 4);
      expect(se.episodeNumber, 5);
      expect(se.seasonHint, 2);

      final cnSe = DanmakuEpisodeMatcher.parseEpisodeTitle('第2季第5集', 4);
      expect(cnSe.episodeNumber, 5);
      expect(cnSe.seasonHint, 2);

      expect(
        DanmakuEpisodeMatcher.parseEpisodeTitle('第三十集', 0).episodeNumber,
        30,
      );
      expect(
        DanmakuEpisodeMatcher.parseEpisodeTitle('第二百零六话', 0).episodeNumber,
        206,
      );

      final dual = DanmakuEpisodeMatcher.parseEpisodeTitle(
        '第206集(慕兰之战第30集)',
        29,
      );
      expect(dual.episodeNumber, 206);
      expect(dual.secondaryEpisodeNumber, 30);

      final arcEp = DanmakuEpisodeMatcher.parseEpisodeTitle('慕兰之战30', 29);
      expect(arcEp.episodeNumber, 30);
      expect(arcEp.arcHint, '慕兰之战');

      final special = DanmakuEpisodeMatcher.parseEpisodeTitle('番外1', 0);
      expect(special.isSpecial, isTrue);

      final variety = DanmakuEpisodeMatcher.parseEpisodeTitle('20240512期', 3);
      expect(variety.dateCode, '20240512');
      expect(variety.episodeNumber, 4);
    });
  });

  group('DanmakuEpisodeMatcher.parseMediaTitle & scoreCandidateTitle', () {
    test('parses franchise root, arc name, season, nianfan, and rejects noise variants', () {
      final mulan = DanmakuEpisodeMatcher.parseMediaTitle('凡人修仙传 慕兰之战');
      expect(mulan.baseTitle, '凡人修仙传');
      expect(mulan.arcCore, '慕兰之战');
      expect(mulan.isSubArcOrLaterSeason, isTrue);

      // 拒绝有声剧、动态漫画、解说、合集篇
      expect(
        DanmakuEpisodeMatcher.scoreCandidateTitle(
          target: mulan,
          candidateTitle: '《凡人修仙传》| 多人有声剧【人界篇 + 灵界篇】',
        ).accepted,
        isFalse,
      );

      final dp4 = DanmakuEpisodeMatcher.parseMediaTitle('斗破苍穹 年番4');
      expect(dp4.baseTitle, '斗破苍穹');
      expect(dp4.isNianfan, isTrue);
      expect(dp4.nianfanNumber, 4);

      expect(
        DanmakuEpisodeMatcher.scoreCandidateTitle(
          target: dp4,
          candidateTitle: '斗破苍穹 动态漫画 第5季',
        ).accepted,
        isFalse,
      );
      final dpParent = DanmakuEpisodeMatcher.scoreCandidateTitle(
        target: dp4,
        candidateTitle: '斗破苍穹年番',
      );
      expect(dpParent.accepted, isTrue);
      expect(dpParent.isParentContainer, isTrue);

      // 狐妖小红娘 镜花缘篇 精确命中 腾讯「狐妖小红娘12 镜花缘篇」，且把「狐妖小红娘」识别为母合集
      final huyao = DanmakuEpisodeMatcher.parseMediaTitle('狐妖小红娘 镜花缘篇');
      final qqHuyao = DanmakuEpisodeMatcher.scoreCandidateTitle(
        target: huyao,
        candidateTitle: '狐妖小红娘12 镜花缘篇',
      );
      expect(qqHuyao.accepted, isTrue);
      expect(qqHuyao.isParentContainer, isFalse);
      expect(qqHuyao.score, greaterThan(900));

      final iqHuyaoJp = DanmakuEpisodeMatcher.scoreCandidateTitle(
        target: huyao,
        candidateTitle: '狐妖小红娘日语版',
      );
      expect(iqHuyaoJp.accepted, isFalse);

      // 庆余年 第二季 匹配 庆余年2，拒绝 历史深度解读 与 庆余年第一季冲突
      final qyn2 = DanmakuEpisodeMatcher.parseMediaTitle('庆余年 第二季');
      expect(
        DanmakuEpisodeMatcher.scoreCandidateTitle(
          target: qyn2,
          candidateTitle: '庆余年2',
        ).accepted,
        isTrue,
      );
      expect(
        DanmakuEpisodeMatcher.scoreCandidateTitle(
          target: qyn2,
          candidateTitle: '庆余年 历史深度解读',
        ).accepted,
        isFalse,
      );

      // 唐朝诡事录之西行 拒绝 唐朝诡事录之长安
      final tgs = DanmakuEpisodeMatcher.parseMediaTitle('唐朝诡事录之西行');
      expect(tgs.baseTitle, '唐朝诡事录');
      expect(tgs.arcCore, '西行');
      expect(
        DanmakuEpisodeMatcher.scoreCandidateTitle(
          target: tgs,
          candidateTitle: '唐朝诡事录之长安',
        ).accepted,
        isFalse,
      );

      // 名侦探柯南 拒绝衍生番「犯人犯泽先生」，但接受「名侦探柯南 普通话」
      final conan = DanmakuEpisodeMatcher.parseMediaTitle('名侦探柯南');
      expect(
        DanmakuEpisodeMatcher.scoreCandidateTitle(
          target: conan,
          candidateTitle: '名侦探柯南：犯人犯泽先生',
        ).accepted,
        isFalse,
      );
      expect(
        DanmakuEpisodeMatcher.scoreCandidateTitle(
          target: conan,
          candidateTitle: '名侦探柯南 普通话',
        ).accepted,
        isTrue,
      );

      // 鬼灭之刃 柱训练篇 接受 腾讯「鬼灭之刃 柱训练篇（日语）」，拒绝「刀匠村篇」和「特别剪辑版」
      final knY = DanmakuEpisodeMatcher.parseMediaTitle('鬼灭之刃 柱训练篇');
      expect(knY.baseTitle, '鬼灭之刃');
      expect(knY.arcCore, '柱训练');
      expect(
        DanmakuEpisodeMatcher.scoreCandidateTitle(
          target: knY,
          candidateTitle: '鬼灭之刃 柱训练篇（日语）',
        ).accepted,
        isTrue,
      );
      expect(
        DanmakuEpisodeMatcher.scoreCandidateTitle(
          target: knY,
          candidateTitle: '鬼灭之刃 刀匠村篇',
        ).accepted,
        isFalse,
      );
      expect(
        DanmakuEpisodeMatcher.scoreCandidateTitle(
          target: knY,
          candidateTitle: '鬼灭之刃：柱训练篇 特别剪辑版',
        ).accepted,
        isFalse,
      );
    });
  });

  group('Adaptive multi-arc & multi-season episode resolution', () {
    test('aligns 《凡人修仙传 慕兰之战 第30集》 to global ep 206 (not ep 30!)', () {
      final biliEps = _buildFanrenContinuousEpisodes();
      final sourceTitles = [for (var i = 1; i <= 30; i++) '第${i.toString().padLeft(2, '0')}集'];

      // 1) 仅凭篇章副标题即可自适应定位到第 206 话（慕兰之战30）
      final ctxArcOnly = AdaptiveEpisodeContext(
        userTitle: DanmakuEpisodeMatcher.parseMediaTitle('凡人修仙传 慕兰之战'),
        userEpisode: DanmakuEpisodeMatcher.parseEpisodeTitle('第30集', 29),
        sourceStats: SourceLineEpisodeStats.fromEpisodeTitles(
          episodeTitles: sourceTitles,
          currentIndex: 29,
        ),
        playingDurationSec: 1261,
      );
      final matchArcOnly = DanmakuEpisodeMatcher.resolveEpisodeInList(
        episodes: biliEps,
        context: ctxArcOnly,
        isParentContainer: true,
        platformAlbumTitle: '凡人修仙传',
      );
      expect(matchArcOnly, isNotNull);
      expect(matchArcOnly!.episode.epNumber, 206);
      expect(matchArcOnly.episode.longTitle, '慕兰之战30');

      // 2) 当平台分集不含篇章副标题时，仅凭豆瓣 vendor ep_id 锚点 (3854801 -> 第177话) 也能精准命中 206
      final noLongTitleEps = [
        for (final e in biliEps)
          PlatformEpisode(
            id: e.id,
            anchorId: e.anchorId,
            index: e.index,
            epNumber: e.epNumber,
            title: '第${e.epNumber}话',
            durationSec: e.durationSec,
          ),
      ];
      final matchAnchorOnly = DanmakuEpisodeMatcher.resolveEpisodeInList(
        episodes: noLongTitleEps,
        context: ctxArcOnly,
        isParentContainer: true,
        platformAlbumTitle: '凡人修仙传',
        platformAnchorId: '3854801',
      );
      expect(matchAnchorOnly, isNotNull);
      expect(matchAnchorOnly!.episode.epNumber, 206);

      // 3) 仅凭 Bangumi ep->sort 映射 (30 -> 206) 也能精准命中 206
      final ctxBgmOnly = AdaptiveEpisodeContext(
        userTitle: DanmakuEpisodeMatcher.parseMediaTitle('凡人修仙传 慕兰之战'),
        userEpisode: DanmakuEpisodeMatcher.parseEpisodeTitle('第30集', 29),
        sourceStats: SourceLineEpisodeStats.fromEpisodeTitles(
          episodeTitles: sourceTitles,
          currentIndex: 29,
        ),
        playingDurationSec: 1261,
        bangumi: const BangumiEpisodeAnchor(
          subjectId: 607915,
          subjectTitle: '凡人修仙传 第五季',
          totalEpisodes: 52,
          firstSort: 177,
          epToSort: {1: 177, 30: 206},
          sortToEp: {177: 1, 206: 30},
          epToName: {30: '慕兰之战30'},
          epToDurationSec: {30: 1262},
        ),
      );
      final matchBgmOnly = DanmakuEpisodeMatcher.resolveEpisodeInList(
        episodes: noLongTitleEps,
        context: ctxBgmOnly,
        isParentContainer: true,
        platformAlbumTitle: '凡人修仙传',
      );
      expect(matchBgmOnly, isNotNull);
      expect(matchBgmOnly!.episode.epNumber, 206);

      // 4) 若源站本身已经采用全局编号 `第177集..第206集`，不会重复叠加偏移量！
      final globalSourceTitles = [for (var i = 177; i <= 206; i++) '第$i集'];
      final ctxAlreadyGlobal = AdaptiveEpisodeContext(
        userTitle: DanmakuEpisodeMatcher.parseMediaTitle('凡人修仙传 慕兰之战'),
        userEpisode: DanmakuEpisodeMatcher.parseEpisodeTitle('第206集', 29),
        sourceStats: SourceLineEpisodeStats.fromEpisodeTitles(
          episodeTitles: globalSourceTitles,
          currentIndex: 29,
        ),
        playingDurationSec: 1261,
      );
      final matchGlobal = DanmakuEpisodeMatcher.resolveEpisodeInList(
        episodes: biliEps,
        context: ctxAlreadyGlobal,
        isParentContainer: true,
        platformAlbumTitle: '凡人修仙传',
        platformAnchorId: '3854801',
      );
      expect(matchGlobal, isNotNull);
      expect(matchGlobal!.episode.epNumber, 206);
    });

    test('disambiguates 《凡人修仙传 星海飞驰》 52-ep (with 4-ep prologue) vs 48-ep (main only)', () {
      final biliEps = _buildFanrenContinuousEpisodes();
      final doubanXinghai = DoubanAnchorInfo(
        doubanId: '36139980',
        title: '凡人修仙传：星海飞驰',
        episodesCount: 52,
        akas: const ['凡人修仙传 第73-124集'],
        rangeHints: DanmakuEpisodeMatcher.parseEpisodeRangeHints(
          const ['凡人修仙传 第73-124集'],
        ),
        biliSeasonId: 28747,
        biliStartEpId: 762895,
      );

      // 源站 A 包含 4 集序章（共 52 集，第 1 集时长 1692s = 28分钟） -> 匹配 第73话 星海飞驰序章1
      final siteATitles = [for (var i = 1; i <= 52; i++) '第$i集'];
      final matchA = DanmakuEpisodeMatcher.resolveEpisodeInList(
        episodes: biliEps,
        context: AdaptiveEpisodeContext(
          userTitle: DanmakuEpisodeMatcher.parseMediaTitle('凡人修仙传 星海飞驰'),
          userEpisode: DanmakuEpisodeMatcher.parseEpisodeTitle('第01集', 0),
          sourceStats: SourceLineEpisodeStats.fromEpisodeTitles(
            episodeTitles: siteATitles,
            currentIndex: 0,
          ),
          playingDurationSec: 1690,
          douban: doubanXinghai,
        ),
        isParentContainer: true,
        platformAlbumTitle: '凡人修仙传',
        platformAnchorId: '762895',
      );
      expect(matchA, isNotNull);
      expect(matchA!.episode.epNumber, 73);
      expect(matchA.episode.longTitle, '星海飞驰序章1');

      // 源站 B 不含序章（共 48 集，第 1 集时长 1160s = 19分钟） -> 自动适配 第77话 星海飞驰1
      final siteBTitles = [for (var i = 1; i <= 48; i++) '第$i集'];
      final matchB = DanmakuEpisodeMatcher.resolveEpisodeInList(
        episodes: biliEps,
        context: AdaptiveEpisodeContext(
          userTitle: DanmakuEpisodeMatcher.parseMediaTitle('凡人修仙传 星海飞驰'),
          userEpisode: DanmakuEpisodeMatcher.parseEpisodeTitle('第01集', 0),
          sourceStats: SourceLineEpisodeStats.fromEpisodeTitles(
            episodeTitles: siteBTitles,
            currentIndex: 0,
          ),
          playingDurationSec: 1161,
          douban: doubanXinghai,
          bangumi: const BangumiEpisodeAnchor(
            subjectId: 406306,
            subjectTitle: '凡人修仙传 新年番',
            totalEpisodes: 48,
            firstSort: 77,
            epToSort: {1: 77, 2: 78},
            sortToEp: {77: 1, 78: 2},
            epToName: {1: '星海飞驰1'},
            epToDurationSec: {1: 1161},
          ),
        ),
        isParentContainer: true,
        platformAlbumTitle: '凡人修仙传',
        platformAnchorId: '762895',
      );
      expect(matchB, isNotNull);
      expect(matchB!.episode.epNumber, 77);
      expect(matchB.episode.longTitle, '星海飞驰1');
    });

    test('resolves 《斗破苍穹 年番4 第10集》 inside Tencent 《斗破苍穹年番》 using Douban aka range', () {
      final qqNianfanEps = [
        for (var i = 1; i <= 201; i++)
          PlatformEpisode(
            id: 'vid_$i',
            anchorId: 'vid_$i',
            index: i - 1,
            epNumber: i,
            title: '斗破苍穹年番 第$i话',
          ),
      ];
      final rangeHints = DanmakuEpisodeMatcher.parseEpisodeRangeHints(const [
        '斗破苍穹 年番 第158-219集',
        '斗破苍穹 第218-279集',
        '斗破苍穹 第八季',
      ]);
      expect(rangeHints.length, 2);

      final ctx = AdaptiveEpisodeContext(
        userTitle: DanmakuEpisodeMatcher.parseMediaTitle('斗破苍穹 年番4'),
        userEpisode: DanmakuEpisodeMatcher.parseEpisodeTitle('第10集', 9),
        sourceStats: SourceLineEpisodeStats.fromEpisodeTitles(
          episodeTitles: [for (var i = 1; i <= 62; i++) '第$i集'],
          currentIndex: 9,
        ),
        douban: DoubanAnchorInfo(
          title: '斗破苍穹 年番4',
          episodesCount: 62,
          rangeHints: rangeHints,
        ),
      );
      final match = DanmakuEpisodeMatcher.resolveEpisodeInList(
        episodes: qqNianfanEps,
        context: ctx,
        isParentContainer: true,
        platformAlbumTitle: '斗破苍穹年番',
      );
      expect(match, isNotNull);
      expect(match!.episode.epNumber, 167); // 158 + 10 - 1
      expect(match.episode.id, 'vid_167');
    });

    test('rejects unanchored parent container instead of returning wrong Season 1 danmaku', () {
      // 狐妖小红娘 镜花缘篇（第 158-167 集）面对 B站仅收录 1..102 集的母合集时，必须返回 null 而非错给第 3 集！
      final biliOldHuyao = [
        for (var i = 1; i <= 102; i++)
          PlatformEpisode(
            id: 'cid_$i',
            index: i - 1,
            epNumber: i,
            title: '第$i话',
          ),
      ];
      final ctx = AdaptiveEpisodeContext(
        userTitle: DanmakuEpisodeMatcher.parseMediaTitle('狐妖小红娘 镜花缘篇'),
        userEpisode: DanmakuEpisodeMatcher.parseEpisodeTitle('第03集', 2),
        douban: DoubanAnchorInfo(
          title: '狐妖小红娘·镜花缘篇',
          episodesCount: 10,
          rangeHints: DanmakuEpisodeMatcher.parseEpisodeRangeHints(
            const ['狐妖小红娘 第158-167集'],
          ),
        ),
        // 即使 Bangumi 对该分季从 1 重新计数（firstSort == 1），也不得误用去命中第 1 季母合集
        bangumi: const BangumiEpisodeAnchor(
          subjectId: 499999,
          subjectTitle: '狐妖小红娘 镜花缘篇',
          totalEpisodes: 10,
          firstSort: 1,
          epToSort: {1: 1, 2: 2, 3: 3},
          sortToEp: {1: 1, 2: 2, 3: 3},
        ),
      );
      final match = DanmakuEpisodeMatcher.resolveEpisodeInList(
        episodes: biliOldHuyao,
        context: ctx,
        isParentContainer: true,
        platformAlbumTitle: '狐妖小红娘',
      );
      expect(match, isNull);
    });

    test('handles reverse split (cumulative source ep 56..63 mapped to 1..8 platform season)', () {
      final biliHashira = [
        for (var i = 1; i <= 8; i++)
          PlatformEpisode(
            id: 'cid_$i',
            index: i - 1,
            epNumber: i,
            title: '第$i话',
          ),
      ];
      final sourceTitles = [for (var i = 56; i <= 63; i++) '第$i集'];
      final match = DanmakuEpisodeMatcher.resolveEpisodeInList(
        episodes: biliHashira,
        context: AdaptiveEpisodeContext(
          userTitle: DanmakuEpisodeMatcher.parseMediaTitle('鬼灭之刃 柱训练篇'),
          userEpisode: DanmakuEpisodeMatcher.parseEpisodeTitle('第58集', 2),
          sourceStats: SourceLineEpisodeStats.fromEpisodeTitles(
            episodeTitles: sourceTitles,
            currentIndex: 2,
          ),
        ),
        isParentContainer: false,
        platformAlbumTitle: '鬼灭之刃 柱训练篇',
      );
      expect(match, isNotNull);
      expect(match!.episode.epNumber, 3);
    });

    test('filters Bilibili trailers (section_type=1 / badge=预告) and avoids index drift or out-of-range clamping', () {
      final rawBiliEps = [
        {
          'id': 101,
          'cid': 1001,
          'title': '1',
          'long_title': '星海飞驰1',
          'show_title': '星海飞驰第1集预告',
          'badge': '预告',
          'section_type': 1,
          'duration': 31000,
        },
        {
          'id': 201,
          'cid': 2001,
          'title': '77',
          'long_title': '星海飞驰1',
          'show_title': '第77话 星海飞驰1',
          'badge': '会员',
          'section_type': 0,
          'duration': 1160000,
        },
        {
          'id': 202,
          'cid': 2002,
          'title': '79', // 故意缺失 78 模拟跳号
          'long_title': '星海飞驰3',
          'show_title': '第79话 星海飞驰3',
          'badge': '会员',
          'section_type': 0,
          'duration': 1170000,
        },
      ];
      final parsed = DanmakuService.parseBilibiliEpisodes(rawBiliEps);
      expect(parsed.length, 2);
      expect(parsed.map((e) => e.epNumber).toList(), [77, 79]);

      // 请求越界集数 99 时绝不静默 clamp 到 79
      final oob = DanmakuEpisodeMatcher.resolveEpisodeInList(
        episodes: parsed,
        context: AdaptiveEpisodeContext(
          userTitle: DanmakuEpisodeMatcher.parseMediaTitle('凡人修仙传'),
          userEpisode: DanmakuEpisodeMatcher.parseEpisodeTitle('第99集', 98),
        ),
        isParentContainer: false,
        platformAlbumTitle: '凡人修仙传',
      );
      expect(oob, isNull);
    });

    test('applies manual episode offset override cleanly', () {
      final biliEps = _buildFanrenContinuousEpisodes();
      final match = DanmakuEpisodeMatcher.resolveEpisodeInList(
        episodes: biliEps,
        context: AdaptiveEpisodeContext(
          userTitle: DanmakuEpisodeMatcher.parseMediaTitle('凡人修仙传 慕兰之战'),
          userEpisode: DanmakuEpisodeMatcher.parseEpisodeTitle('第29集', 28),
          manualEpisodeOffset: 1,
        ),
        isParentContainer: true,
        platformAlbumTitle: '凡人修仙传',
      );
      expect(match, isNotNull);
      expect(match!.episode.epNumber, 206);
    });
  });

  group('DanmakuSettingsPanel matched episode label & episode offset controls', () {
    testWidgets('shows matched episode label and triggers episode offset callbacks', (tester) async {
      var epOffset = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (_, setState) => DanmakuSettingsPanel(
                settings: const DanmakuSettings(),
                bundle: const DanmakuBundle(
                  cacheKey: 'k',
                  items: [],
                  sourceCounts: {'B站': 3600},
                  updatedAt: 0,
                  matchedEpisodeLabel: '慕兰之战30',
                  matchedEpisodeNumber: 206,
                ),
                loading: false,
                episodeOffset: epOffset,
                showEpisodeOffset: true,
                onEpisodeOffsetChanged: (v) => setState(() => epOffset = v),
                onChanged: (_) {},
                onRefresh: () {},
              ),
            ),
          ),
        ),
      );

      expect(find.text('集数校准'), findsOneWidget);
      expect(find.text('自动'), findsOneWidget);
      expect(find.textContaining('慕兰之战30'), findsOneWidget);

      await tester.tap(find.text('+1集'));
      await tester.pumpAndSettle();
      expect(epOffset, 1);
      expect(find.text('+1集'), findsNWidgets(2)); // 状态标签 + 按钮

      await tester.tap(find.text('重置'));
      await tester.pumpAndSettle();
      expect(epOffset, 0);
      expect(find.text('自动'), findsOneWidget);
    });
  });
}
