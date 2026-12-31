import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/ui/responsive.dart';
import '../../data/db/app_database.dart';
import '../../data/models/celebrity_models.dart';
import '../../data/models/chart_models.dart';
import '../../data/models/video_models.dart';
import '../../services/celebrity_service.dart';
import '../../services/douban_chart_service.dart';
import '../widgets/loading_progress_bar.dart';
import '../widgets/poster_image.dart';
import '../widgets/skeleton.dart';
import '../widgets/swipe_navigation.dart';
import '../widgets/video_meta_card.dart';
import 'video_detail_page.dart';

enum _WorkRoleFilter { all, actor, director }

/// 影人（演员 / 导演）详细页：
/// - 展示头像、姓名、职业身份、基本资料；
/// - 作品列表支持按「全部 / 演员 / 导演」分类切换；
/// - 点击作品可直接进入在线详细页。
class CelebrityDetailPage extends StatefulWidget {
  const CelebrityDetailPage({
    super.key,
    required this.name,
    this.celebrityId = '',
    this.avatarUrl = '',
    this.latinName = '',
    this.character = '',
    this.roles = const [],
    this.initialWorks = const [],
  });

  factory CelebrityDetailPage.fromCredit(CelebrityCredit credit) {
    final roles = <String>[...credit.roles];
    if (roles.isEmpty && credit.category.trim().isNotEmpty) {
      roles.add(credit.category.trim());
    }
    return CelebrityDetailPage(
      name: credit.name,
      celebrityId: credit.id,
      avatarUrl: credit.avatarUrl,
      latinName: credit.latinName,
      character: credit.simpleCharacter.trim().isNotEmpty
          ? credit.simpleCharacter.trim()
          : credit.character.trim(),
      roles: roles,
    );
  }

  final String name;
  final String celebrityId;
  final String avatarUrl;
  final String latinName;
  final String character;
  final List<String> roles;
  final List<CelebrityWork> initialWorks;

  @override
  State<CelebrityDetailPage> createState() => _CelebrityDetailPageState();
}

class _CelebrityDetailPageState extends State<CelebrityDetailPage> {
  CelebrityDetail? _detail;
  List<CelebrityWork> _works = const [];
  int _totalWorks = 0;
  bool _loading = true;
  bool _loadingMore = false;
  CancelToken? _token;
  _WorkRoleFilter _filter = _WorkRoleFilter.all;

  @override
  void initState() {
    super.initState();
    _works = List<CelebrityWork>.from(widget.initialWorks);
    _totalWorks = _works.length;
    _load();
  }

  @override
  void dispose() {
    _token?.cancel();
    super.dispose();
  }

  Future<List<CelebrityWork>> _loadLocalWorksFallback() async {
    if (widget.initialWorks.isNotEmpty) {
      return widget.initialWorks;
    }
    final chartSvc = context.read<DoubanChartService?>();
    final results = await Future.wait<dynamic>([
      AppDatabase.instance.getLibraryVideos(limit: 500),
      chartSvc?.loadAllStaticEntries() ??
          Future<List<ChartEntry>>.value(const <ChartEntry>[]),
    ]);
    final videos = results[0] as List<VideoItem>;
    final entries = results[1] as List<ChartEntry>;
    return CelebrityService.collectWorksForPerson(
      personName: widget.name,
      chartEntries: entries,
      libraryVideos: videos,
    );
  }

  Future<CelebrityProfileBundle?> _loadRemoteProfile(
    CelebrityService svc,
    CancelToken token,
  ) async {
    var celebrityId = widget.celebrityId.trim();
    CelebrityCredit? resolvedCredit;
    if (celebrityId.isEmpty) {
      final worksWithId = (widget.initialWorks.isNotEmpty
              ? widget.initialWorks
              : _works)
          .where((w) => w.doubanId.trim().isNotEmpty)
          .take(2)
          .toList();
      for (final work in worksWithId) {
        final credit = await svc.resolveCelebrityByName(
          widget.name,
          subjectDoubanId: work.doubanId,
          cancelToken: token,
        );
        if (token.isCancelled) return null;
        if (credit != null && credit.id.trim().isNotEmpty) {
          resolvedCredit = credit;
          celebrityId = credit.id.trim();
          break;
        }
      }
      if (celebrityId.isEmpty) {
        resolvedCredit = await svc.resolveCelebrityByName(
          widget.name,
          cancelToken: token,
        );
        if (token.isCancelled) return null;
        celebrityId = resolvedCredit?.id.trim() ?? '';
      }
    }
    if (celebrityId.isEmpty) return null;
    final bundle = await svc.fetchCelebrityProfile(
      celebrityId,
      cancelToken: token,
    );
    if (token.isCancelled) return null;
    if (bundle != null) {
      final detail = bundle.detail;
      if (resolvedCredit != null &&
          detail.avatarUrl.trim().isEmpty &&
          resolvedCredit.avatarUrl.trim().isNotEmpty) {
        return CelebrityProfileBundle(
          detail: CelebrityDetail(
            id: detail.id,
            name: detail.name.isNotEmpty
                ? detail.name
                : resolvedCredit.name,
            latinName: detail.latinName.isNotEmpty
                ? detail.latinName
                : resolvedCredit.latinName,
            avatarUrl: resolvedCredit.avatarUrl,
            shortInfo: detail.shortInfo,
            url: detail.url,
            roles: detail.roles,
            info: detail.info,
          ),
          worksPage: bundle.worksPage,
        );
      }
      return bundle;
    }
    if (resolvedCredit != null) {
      return CelebrityProfileBundle(
        detail: CelebrityDetail(
          id: celebrityId,
          name: resolvedCredit.name.isNotEmpty
              ? resolvedCredit.name
              : widget.name,
          latinName: resolvedCredit.latinName,
          avatarUrl: resolvedCredit.avatarUrl,
          roles: resolvedCredit.roles,
        ),
        worksPage: const CelebrityWorksPage(
          works: [],
          total: 0,
          start: 0,
        ),
      );
    }
    return null;
  }

  Future<void> _load() async {
    _token?.cancel();
    final token = CancelToken();
    _token = token;
    if (mounted) {
      setState(() {
        _loading = true;
      });
    }

    final svc = context.read<CelebrityService?>();
    final localFuture = _loadLocalWorksFallback();
    final remoteFuture =
        svc != null
            ? _loadRemoteProfile(svc, token)
            : Future<CelebrityProfileBundle?>.value(null);

    final results = await Future.wait<dynamic>([localFuture, remoteFuture]);
    if (!mounted || token.isCancelled) return;
    final localWorks = results[0] as List<CelebrityWork>;
    final remote = results[1] as CelebrityProfileBundle?;
    final remoteWorks = remote?.worksPage.works ?? const <CelebrityWork>[];
    final merged = CelebrityService.mergeWorks(remoteWorks, localWorks);
    final remoteTotal = remote?.worksPage.total ?? 0;
    setState(() {
      _detail = remote?.detail;
      _works = merged;
      _totalWorks = remoteTotal > merged.length ? remoteTotal : merged.length;
      _loading = false;
    });
  }

  Future<void> _loadMore() async {
    if (_loadingMore || widget.celebrityId.trim().isEmpty) return;
    final svc = context.read<CelebrityService?>();
    if (svc == null) return;
    setState(() => _loadingMore = true);
    final page = await svc.fetchCelebrityWorks(
      widget.celebrityId.trim(),
      start: _works.length,
      count: 30,
    );
    if (!mounted) return;
    final merged = CelebrityService.mergeWorks(_works, page.works);
    setState(() {
      _works = merged;
      _totalWorks = page.total > merged.length ? page.total : merged.length;
      _loadingMore = false;
    });
  }

  List<String> _displayRoles() {
    final out = <String>[];
    void add(String value) {
      final clean = value.trim();
      if (clean.isNotEmpty && !out.contains(clean)) out.add(clean);
    }

    for (final role in _detail?.roles ?? const <String>[]) {
      add(role);
    }
    for (final role in widget.roles) {
      add(role);
    }
    if (widget.character.contains('导演')) add('导演');
    if (widget.character.contains('演员') || widget.character.contains('饰')) {
      add('演员');
    }
    if (out.isEmpty) {
      if (_works.any((w) => w.isActing)) add('演员');
      if (_works.any((w) => w.isDirecting)) add('导演');
    }
    return out;
  }

  Future<void> _openWork(CelebrityWork work) async {
    final localId = work.localVideoId;
    if (localId != null) {
      try {
        final video = await AppDatabase.instance.getVideoById(localId);
        if (!mounted) return;
        if (video != null) {
          await Navigator.of(context).push(
            SmoothPageRoute<void>(
              builder: (_) => VideoDetailPage.fromVideo(video: video),
            ),
          );
          return;
        }
      } catch (_) {}
    }
    if (!mounted) return;
    await Navigator.of(context).push(
      SmoothPageRoute<void>(
        builder: (_) => VideoDetailPage.fromChart(
          entry: work.toChartEntry(),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final detail = _detail;
    final displayName =
        (detail?.name.trim().isNotEmpty ?? false) ? detail!.name : widget.name;
    final latinName = (detail?.latinName.trim().isNotEmpty ?? false)
        ? detail!.latinName
        : widget.latinName;
    final avatarUrl = (detail?.avatarUrl.trim().isNotEmpty ?? false)
        ? detail!.avatarUrl
        : widget.avatarUrl;
    final roles = _displayRoles();
    final info = detail?.info ?? const <CelebrityInfoItem>[];
    final shortInfo = detail?.shortInfo.trim() ?? '';

    final actingCount = _works.where((w) => w.isActing).length;
    final directingCount = _works.where((w) => w.isDirecting).length;
    final filtered = _works.where((w) {
      return switch (_filter) {
        _WorkRoleFilter.all => true,
        _WorkRoleFilter.actor => w.isActing,
        _WorkRoleFilter.director => w.isDirecting,
      };
    }).toList();

    return SwipeBackWrapper(
      child: Scaffold(
        appBar: AppBar(
          title: Text(displayName.isEmpty ? '影人详细' : displayName),
        ),
        body: ResponsiveCenter(
          maxWidth: 1040,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
            children: [
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: cs.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: cs.outlineVariant.withValues(alpha: 0.55),
                    width: 0.8,
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _CelebrityAvatar(
                          name: displayName,
                          avatarUrl: avatarUrl,
                          size: 92,
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                displayName,
                                style: tt.titleLarge?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              if (latinName.isNotEmpty) ...[
                                const SizedBox(height: 2),
                                Text(
                                  latinName,
                                  style: tt.bodySmall?.copyWith(
                                    color: cs.onSurfaceVariant,
                                  ),
                                ),
                              ],
                              if (roles.isNotEmpty) ...[
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  children: [
                                    for (final role in roles)
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                          vertical: 3,
                                        ),
                                        decoration: BoxDecoration(
                                          color: cs.primaryContainer,
                                          borderRadius:
                                              BorderRadius.circular(8),
                                        ),
                                        child: Text(
                                          role,
                                          style: tt.labelSmall?.copyWith(
                                            color: cs.onPrimaryContainer,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ],
                              if (shortInfo.isNotEmpty) ...[
                                const SizedBox(height: 8),
                                Text(
                                  shortInfo,
                                  style: tt.bodySmall?.copyWith(
                                    color: cs.onSurfaceVariant,
                                    height: 1.45,
                                  ),
                                ),
                              ] else if (widget.character.isNotEmpty) ...[
                                const SizedBox(height: 8),
                                Text(
                                  widget.character,
                                  style: tt.bodySmall?.copyWith(
                                    color: cs.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                    if (info.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      const Divider(height: 1),
                      const SizedBox(height: 10),
                      for (final item in info.take(8))
                        Padding(
                          padding: const EdgeInsets.only(bottom: 5),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              SizedBox(
                                width: 68,
                                child: Text(
                                  item.label,
                                  style: tt.labelSmall?.copyWith(
                                    color: cs.onSurfaceVariant,
                                  ),
                                ),
                              ),
                              Expanded(
                                child: Text(
                                  item.value,
                                  style: tt.bodySmall?.copyWith(
                                    color: cs.onSurface,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                    if (_loading && detail == null) ...[
                      const SizedBox(height: 8),
                      const LoadingProgressBar(
                        label: '加载影人资料',
                        padding: EdgeInsets.zero,
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 18),
              Row(
                children: [
                  Text(
                    '作品 (${filtered.length})',
                    style: tt.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                  ),
                  const Spacer(),
                  if (_loading)
                    const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 1.8),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              SegmentedButton<_WorkRoleFilter>(
                showSelectedIcon: false,
                style: const ButtonStyle(
                  visualDensity: VisualDensity.compact,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                segments: [
                  ButtonSegment<_WorkRoleFilter>(
                    value: _WorkRoleFilter.all,
                    label: Text('全部 (${_works.length})'),
                  ),
                  ButtonSegment<_WorkRoleFilter>(
                    value: _WorkRoleFilter.actor,
                    label: Text('演员 ($actingCount)'),
                  ),
                  ButtonSegment<_WorkRoleFilter>(
                    value: _WorkRoleFilter.director,
                    label: Text('导演 ($directingCount)'),
                  ),
                ],
                selected: {_filter},
                onSelectionChanged: (set) {
                  setState(() => _filter = set.first);
                },
              ),
              const SizedBox(height: 10),
              if (_loading && _works.isEmpty)
                const Column(
                  children: [
                    LoadingProgressBar(label: '加载作品'),
                    SkeletonVideoCardList(count: 4),
                  ],
                )
              else if (filtered.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 28),
                  child: Center(
                    child: Text(
                      '暂无相关作品',
                      style: TextStyle(color: cs.onSurfaceVariant),
                    ),
                  ),
                )
              else
                for (final work in filtered)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: VideoMetaCard(
                      title: work.title,
                      coverUrl: work.coverUrl,
                      score: work.score,
                      dateText: work.displayDate,
                      region: work.region,
                      genres: work.genres,
                      director: work.director,
                      actors: work.actors,
                      sourceBadges: [
                        if (work.roleLabel.isNotEmpty) work.roleLabel,
                      ],
                      onTap: () => _openWork(work),
                    ),
                  ),
              if (_works.length < _totalWorks && widget.celebrityId.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Center(
                    child: TextButton(
                      onPressed: _loadingMore ? null : _loadMore,
                      child: Text(
                        _loadingMore
                            ? '加载中'
                            : '加载更多 (${_totalWorks - _works.length})',
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CelebrityAvatar extends StatelessWidget {
  const _CelebrityAvatar({
    required this.name,
    required this.avatarUrl,
    required this.size,
  });

  final String name;
  final String avatarUrl;
  final double size;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final url = avatarUrl.trim();
    if (url.isEmpty) {
      return CircleAvatar(
        radius: size / 2,
        backgroundColor: cs.primaryContainer,
        foregroundColor: cs.onPrimaryContainer,
        child: Text(
          name.trim().isEmpty ? '影' : name.trim().substring(0, 1),
          style: TextStyle(
            fontSize: size * 0.36,
            fontWeight: FontWeight.w700,
          ),
        ),
      );
    }
    return PosterImage(
      url: url,
      width: size,
      height: size,
      borderRadius: size / 2,
    );
  }
}
