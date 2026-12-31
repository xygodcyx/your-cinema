import 'dart:async';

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
import 'celebrity_detail_page.dart';

enum _PeopleFilter { all, actor, director }

/// 按演员 / 导演分类的影人索引页：汇总内置榜单与本地片库中的影人作品
class PeoplePage extends StatefulWidget {
  const PeoplePage({super.key});

  @override
  State<PeoplePage> createState() => _PeoplePageState();
}

class _PeoplePageState extends State<PeoplePage> {
  final TextEditingController _searchCtrl = TextEditingController();
  List<CelebrityPersonSummary> _people = const [];
  bool _loading = true;
  String _query = '';
  _PeopleFilter _filter = _PeopleFilter.all;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final chartSvc = context.read<DoubanChartService?>();
    final results = await Future.wait<dynamic>([
      AppDatabase.instance.getLibraryVideos(limit: 500),
      chartSvc?.loadAllStaticEntries() ??
          Future<List<ChartEntry>>.value(const <ChartEntry>[]),
    ]);
    if (!mounted) return;
    final videos = results[0] as List<VideoItem>;
    final entries = results[1] as List<ChartEntry>;
    final people = CelebrityService.buildPeopleIndex(
      chartEntries: entries,
      libraryVideos: videos,
    );
    setState(() {
      _people = people;
      _loading = false;
    });
  }

  List<CelebrityPersonSummary> _filteredPeople() {
    final q = _query.trim();
    final normQ = TextNormalizer.normalize(q);
    return _people.where((p) {
      if (_filter == _PeopleFilter.actor && !p.isActor) return false;
      if (_filter == _PeopleFilter.director && !p.isDirector) return false;
      if (q.isEmpty) return true;
      if (p.name.toLowerCase().contains(q.toLowerCase())) return true;
      if (normQ.isNotEmpty &&
          TextNormalizer.normalize(p.name).contains(normQ)) {
        return true;
      }
      return p.works.any(
        (w) => w.title.toLowerCase().contains(q.toLowerCase()),
      );
    }).toList();
  }

  void _openPerson(CelebrityPersonSummary person) {
    final svc = context.read<CelebrityService?>();
    final cached = svc?.cachedCelebrityByName(person.name);
    final roles = <String>[
      ...person.roleLabels,
      ...?cached?.roles,
    ];
    Navigator.of(context).push(
      SmoothPageRoute<void>(
        builder: (_) => CelebrityDetailPage(
          name: person.name,
          celebrityId: cached?.id ?? '',
          avatarUrl: cached?.avatarUrl ?? '',
          latinName: cached?.latinName ?? '',
          roles: roles,
          initialWorks: person.works,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final filtered = _filteredPeople();
    final actorCount = _people.where((p) => p.isActor).length;
    final directorCount = _people.where((p) => p.isDirector).length;

    return SwipeBackWrapper(
      child: Scaffold(
        appBar: AppBar(title: const Text('演员与导演')),
        body: ResponsiveCenter(
          maxWidth: 1040,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
                child: SizedBox(
                  height: 38,
                  child: TextField(
                    controller: _searchCtrl,
                    onChanged: (v) => setState(() => _query = v),
                    decoration: InputDecoration(
                      hintText: '搜索演员 / 导演',
                      prefixIcon: const Icon(Icons.search_rounded, size: 18),
                      suffixIcon: _query.isNotEmpty
                          ? IconButton(
                              visualDensity: VisualDensity.compact,
                              onPressed: () {
                                _searchCtrl.clear();
                                setState(() => _query = '');
                              },
                              icon: const Icon(Icons.close_rounded, size: 16),
                            )
                          : null,
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                child: SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<_PeopleFilter>(
                    showSelectedIcon: false,
                    style: const ButtonStyle(
                      visualDensity: VisualDensity.compact,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    segments: [
                      ButtonSegment<_PeopleFilter>(
                        value: _PeopleFilter.all,
                        label: Text('全部 (${_people.length})'),
                      ),
                      ButtonSegment<_PeopleFilter>(
                        value: _PeopleFilter.actor,
                        label: Text('演员 ($actorCount)'),
                      ),
                      ButtonSegment<_PeopleFilter>(
                        value: _PeopleFilter.director,
                        label: Text('导演 ($directorCount)'),
                      ),
                    ],
                    selected: {_filter},
                    onSelectionChanged: (set) {
                      setState(() => _filter = set.first);
                    },
                  ),
                ),
              ),
              Expanded(
                child: _loading
                    ? const Column(
                        children: [
                          LoadingProgressBar(label: '加载影人'),
                          Expanded(child: SkeletonVideoCardList(count: 5)),
                        ],
                      )
                    : filtered.isEmpty
                        ? Center(
                            child: Text(
                              _query.trim().isNotEmpty
                                  ? '未找到匹配影人'
                                  : '暂无演员或导演信息',
                              style: TextStyle(color: cs.onSurfaceVariant),
                            ),
                          )
                        : ListView.separated(
                            keyboardDismissBehavior:
                                ScrollViewKeyboardDismissBehavior.onDrag,
                            padding: const EdgeInsets.fromLTRB(12, 2, 12, 20),
                            itemCount: filtered.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(height: 8),
                            itemBuilder: (_, idx) {
                              final person = filtered[idx];
                              return Card(
                                clipBehavior: Clip.antiAlias,
                                child: InkWell(
                                  onTap: () => _openPerson(person),
                                  child: Padding(
                                    padding: const EdgeInsets.all(10),
                                    child: Row(
                                      children: [
                                        _PersonAvatar(
                                          person: person,
                                          colorScheme: cs,
                                        ),
                                        const SizedBox(width: 10),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Row(
                                                children: [
                                                  Expanded(
                                                    child: Text(
                                                      person.name,
                                                      maxLines: 1,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                      style: tt.titleSmall
                                                          ?.copyWith(
                                                        fontWeight:
                                                            FontWeight.w700,
                                                      ),
                                                    ),
                                                  ),
                                                  for (final role
                                                      in person.roleLabels) ...[
                                                    const SizedBox(width: 4),
                                                    Container(
                                                      padding: const EdgeInsets
                                                          .symmetric(
                                                        horizontal: 6,
                                                        vertical: 1.5,
                                                      ),
                                                      decoration: BoxDecoration(
                                                        color: cs
                                                            .surfaceContainerHigh,
                                                        borderRadius:
                                                            BorderRadius
                                                                .circular(5),
                                                      ),
                                                      child: Text(
                                                        role,
                                                        style: tt.labelSmall
                                                            ?.copyWith(
                                                          color: cs
                                                              .onSurfaceVariant,
                                                          fontSize: 10.5,
                                                        ),
                                                      ),
                                                    ),
                                                  ],
                                                ],
                                              ),
                                              const SizedBox(height: 3),
                                              Text(
                                                '共 ${person.workCount} 部作品',
                                                style: tt.bodySmall?.copyWith(
                                                  color: cs.onSurfaceVariant,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        const SizedBox(width: 4),
                                        Icon(
                                          Icons.chevron_right_rounded,
                                          size: 20,
                                          color: cs.onSurfaceVariant,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PersonAvatar extends StatefulWidget {
  const _PersonAvatar({
    required this.person,
    required this.colorScheme,
  });

  final CelebrityPersonSummary person;
  final ColorScheme colorScheme;

  @override
  State<_PersonAvatar> createState() => _PersonAvatarState();
}

class _PersonAvatarState extends State<_PersonAvatar> {
  String _avatarUrl = '';
  bool _resolving = true;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(covariant _PersonAvatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.person.name != widget.person.name) {
      _avatarUrl = '';
      _resolving = true;
      _resolve();
    }
  }

  void _resolve() {
    final svc = context.read<CelebrityService?>();
    if (svc == null) {
      _resolving = false;
      return;
    }
    final cached = svc.cachedCelebrityByName(widget.person.name);
    if (cached != null && cached.avatarUrl.trim().isNotEmpty) {
      _avatarUrl = cached.avatarUrl.trim();
      _resolving = false;
      return;
    }
    unawaited(_resolveAsync(svc));
  }

  Future<void> _resolveAsync(CelebrityService svc) async {
    final name = widget.person.name;
    final worksWithId = widget.person.works
        .where((w) => w.doubanId.trim().isNotEmpty)
        .take(2)
        .toList();
    try {
      for (final work in worksWithId) {
        final credit = await svc.resolveCelebrityByName(
          name,
          subjectDoubanId: work.doubanId,
        );
        if (!mounted) return;
        if (credit != null && credit.avatarUrl.trim().isNotEmpty) {
          setState(() {
            _avatarUrl = credit.avatarUrl.trim();
            _resolving = false;
          });
          return;
        }
      }
      final credit = await svc.resolveCelebrityByName(name);
      if (!mounted) return;
      final fallbackUrl = credit?.avatarUrl.trim() ?? '';
      setState(() {
        _avatarUrl = fallbackUrl;
        _resolving = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _resolving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = widget.colorScheme;
    if (_avatarUrl.isNotEmpty) {
      return PosterImage(
        url: _avatarUrl,
        width: 48,
        height: 48,
        borderRadius: 24,
      );
    }
    if (_resolving) {
      return Container(
        width: 48,
        height: 48,
        decoration: BoxDecoration(
          color: cs.surfaceContainerHighest,
          shape: BoxShape.circle,
        ),
        alignment: Alignment.center,
        child: SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(
            strokeWidth: 1.8,
            color: cs.onSurfaceVariant,
          ),
        ),
      );
    }
    return CircleAvatar(
      radius: 24,
      backgroundColor: cs.primaryContainer,
      foregroundColor: cs.onPrimaryContainer,
      child: Text(
        widget.person.name.isEmpty ? '影' : widget.person.name.substring(0, 1),
        style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 17),
      ),
    );
  }
}
