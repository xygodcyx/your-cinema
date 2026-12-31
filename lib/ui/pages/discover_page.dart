import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/ui/responsive.dart';
import '../../data/charts/chart_catalog.dart';
import '../../data/models/chart_models.dart';
import '../../services/douban_chart_service.dart';
import '../widgets/loading_progress_bar.dart';
import '../widgets/poster_image.dart';
import '../widgets/skeleton.dart';
import '../widgets/swipe_navigation.dart';
import '../widgets/tactile_widgets.dart';
import 'chart_detail_page.dart';
import 'video_detail_page.dart';

class DiscoverPage extends StatefulWidget {
  const DiscoverPage({
    super.key,
    this.isActive = true,
    required this.onJumpSearch,
  });

  final bool isActive;
  final VoidCallback onJumpSearch;

  @override
  State<DiscoverPage> createState() => _DiscoverPageState();
}

class _DiscoverGroupState {
  final Map<String, List<ChartEntry>> railEntries = {};
  CancelToken? token;
  bool fetching = false;
  bool refreshing = false;
  bool completed = false;
  int loadDone = 0;
  int loadTotal = 0;
}

class _DiscoverPageState extends State<DiscoverPage>
    with AutomaticKeepAliveClientMixin {
  ChartGroup _selectedGroup = ChartGroup.core;
  String? _selectedStyleKey; // null = 全部横排，选定风格时原地切换三列海报网格
  late PageController _groupPageController;
  TabSwipeCoordinator? _registeredCoord;
  bool _initialLoaded = false;

  final Map<ChartGroup, _DiscoverGroupState> _groups = {
    for (final g in ChartGroup.values) g: _DiscoverGroupState(),
  };
  List<ChartEntry> _styleEntries = const [];
  CancelToken? _styleToken;
  bool _loadingStyle = false;
  bool _refreshingStyle = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _groupPageController = PageController(initialPage: _selectedGroup.index);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final coord = TabSwipeScope.maybeOf(context);
    if (coord != _registeredCoord) {
      _registeredCoord?.unregisterInnerPage(0, _groupPageController);
      _registeredCoord = coord;
      if (coord != null) {
        final fromRight = coord.consumePendingEdgeEntry(0);
        if (fromRight != null) {
          final target = fromRight
              ? ChartGroup.values.last
              : ChartGroup.values.first;
          if (target != _selectedGroup) {
            _selectedGroup = target;
            if (_groupPageController.hasClients) {
              _groupPageController.jumpToPage(target.index);
            } else {
              _groupPageController.dispose();
              _groupPageController = PageController(initialPage: target.index);
            }
          }
        }
        coord.registerInnerPage(
          0,
          InnerTabRegistration(
            controller: _groupPageController,
            tabCount: ChartGroup.values.length,
            onJumpToTab: _jumpToGroupFromSwipe,
          ),
        );
      }
    }
    if (!_initialLoaded) {
      _initialLoaded = true;
      _ensureGroupLoaded(_selectedGroup);
    }
  }

  void _jumpToGroupFromSwipe(int idx) {
    final next = ChartGroup.values[idx.clamp(0, ChartGroup.values.length - 1)];
    if (_selectedGroup != next && mounted) {
      setState(() => _selectedGroup = next);
    }
    if (_groupPageController.hasClients) {
      _groupPageController.jumpToPage(next.index);
    }
    _ensureGroupLoaded(next);
  }

  void _selectGroupByTap(ChartGroup next) {
    if (next == _selectedGroup) return;
    _registeredCoord?.resetActiveDrag();
    final prev = _selectedGroup;
    setState(() => _selectedGroup = next);
    if (_groupPageController.hasClients) {
      if ((next.index - prev.index).abs() == 1) {
        _groupPageController.animateToPage(
          next.index,
          duration: const Duration(milliseconds: 220),
          curve: Curves.fastEaseInToSlowEaseOut,
        );
      } else {
        _groupPageController.jumpToPage(next.index);
      }
    }
    _ensureGroupLoaded(next);
  }

  void _ensureGroupLoaded(ChartGroup group) {
    for (final entry in _groups.entries) {
      if (entry.key == group) continue;
      final other = entry.value;
      if (other.fetching && !other.completed) {
        other.token?.cancel();
        other.fetching = false;
        other.refreshing = false;
        other.loadDone = 0;
        other.loadTotal = 0;
      }
    }
    final state = _groups[group]!;
    if (state.completed || state.fetching) return;
    _loadGroup(group);
  }

  Future<void> _loadGroup(ChartGroup group, {bool isRefresh = false}) async {
    final state = _groups[group]!;
    state.token?.cancel();
    if (group == ChartGroup.styles && !isRefresh) {
      _styleToken?.cancel();
    }
    final token = CancelToken();
    state.token = token;

    final svc = context.read<DoubanChartService>();
    final defs = ChartCatalog.byGroup(group);
    if (mounted) {
      setState(() {
        state.fetching = true;
        state.refreshing = isRefresh;
        state.loadDone = 0;
        state.loadTotal = defs.length;
      });
    }

    await svc.fetchGroupLive(
      group,
      limit: 15,
      cancelToken: token,
      onChartLoaded: (key, entries) {
        if (!mounted || token.isCancelled) return;
        setState(() {
          if (entries.isNotEmpty || !state.railEntries.containsKey(key)) {
            state.railEntries[key] = entries;
          }
        });
      },
      onProgress: (done, total) {
        if (!mounted || token.isCancelled) return;
        setState(() {
          state.loadDone = done;
          state.loadTotal = total;
        });
      },
    );

    if (!mounted || token.isCancelled) return;
    setState(() {
      state.fetching = false;
      state.refreshing = false;
      state.completed = true;
      state.loadDone = 0;
      state.loadTotal = 0;
    });
  }

  Future<void> _reloadSingleRail(ChartGroup group, ChartDefinition def) async {
    final state = _groups[group]!;
    final svc = context.read<DoubanChartService>();
    final entries = await svc.refreshChart(def, limit: 15);
    if (!mounted || entries.isEmpty) return;
    setState(() {
      state.railEntries[def.key] = entries;
    });
  }

  Future<void> _selectStyle(String? key) async {
    _styleToken?.cancel();
    final preloaded = key != null
        ? (_groups[ChartGroup.styles]!.railEntries[key] ?? const <ChartEntry>[])
        : const <ChartEntry>[];
    setState(() {
      _selectedStyleKey = key;
      _styleEntries = preloaded;
      _loadingStyle = key != null;
      _refreshingStyle = false;
    });
    if (key == null) return;

    final token = CancelToken();
    _styleToken = token;
    final svc = context.read<DoubanChartService>();
    final all = await svc.loadChart(
      key,
      cancelToken: token,
      onPartial: (partial) {
        if (!mounted || token.isCancelled || _selectedStyleKey != key) return;
        setState(() {
          _styleEntries = partial;
          _loadingStyle = false;
        });
      },
    );
    if (!mounted || token.isCancelled || _selectedStyleKey != key) return;
    setState(() {
      if (all.isNotEmpty) {
        _styleEntries = all;
        _groups[ChartGroup.styles]!.railEntries[key] = all.take(15).toList();
      }
      _loadingStyle = false;
    });
  }

  bool get _isCurrentRefreshing =>
      (_selectedGroup == ChartGroup.styles && _selectedStyleKey != null)
          ? _refreshingStyle
          : _groups[_selectedGroup]!.refreshing;

  Future<void> _refreshCurrentGroup() async {
    if (_isCurrentRefreshing) return;
    if (_selectedGroup == ChartGroup.styles && _selectedStyleKey != null) {
      final key = _selectedStyleKey!;
      final def = ChartCatalog.byKey(key);
      if (def == null) return;
      _styleToken?.cancel();
      final token = CancelToken();
      _styleToken = token;
      setState(() => _refreshingStyle = true);
      final svc = context.read<DoubanChartService>();
      final fresh = await svc.refreshChart(
        def,
        cancelToken: token,
        onPartial: (partial) {
          if (!mounted || token.isCancelled || _selectedStyleKey != key) return;
          setState(() => _styleEntries = partial);
        },
      );
      if (!mounted || token.isCancelled) return;
      setState(() {
        if (fresh.isNotEmpty) {
          if (_selectedStyleKey == key) {
            _styleEntries = fresh;
          }
          _groups[ChartGroup.styles]!.railEntries[def.key] =
              fresh.take(15).toList();
        }
        _refreshingStyle = false;
      });
      return;
    }

    await _loadGroup(_selectedGroup, isRefresh: true);
  }

  @override
  void dispose() {
    _registeredCoord?.unregisterInnerPage(0, _groupPageController);
    for (final state in _groups.values) {
      state.token?.cancel();
    }
    _styleToken?.cancel();
    _groupPageController.dispose();
    super.dispose();
  }

  void _openChart(ChartDefinition def, {List<ChartEntry>? initialEntries}) {
    Navigator.of(context).push(
      SmoothPageRoute<void>(
        builder: (_) => ChartDetailPage(
          definition: def,
          initialEntries: initialEntries,
        ),
      ),
    );
  }

  void _openDetail(ChartEntry entry) {
    Navigator.of(context).push(
      SmoothPageRoute<void>(
        builder: (_) => VideoDetailPage.fromChart(entry: entry),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final cs = Theme.of(context).colorScheme;
    final isDesktop = AppBreakpoints.isDesktop(context);
    final hasTabScope = TabSwipeScope.maybeOf(context) != null;
    final refreshing = _isCurrentRefreshing;

    return Scaffold(
      appBar: AppBar(
        toolbarHeight: isDesktop ? 56 : 50,
        titleSpacing: isDesktop ? 16 : 12,
        title: Align(
          alignment: Alignment.centerLeft,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: isDesktop ? 440 : double.infinity,
            ),
            child: GestureDetector(
              onTap: widget.onJumpSearch,
              child: Container(
                height: 36,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: BoxDecoration(
                  color: cs.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.search_rounded,
                      size: 18,
                      color: cs.onSurfaceVariant,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '搜片名 / 拼音 / 导演',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: cs.onSurfaceVariant,
                              fontSize: 13,
                            ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        actions: [
          if (isDesktop)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: SegmentedButton<ChartGroup>(
                showSelectedIcon: false,
                style: const ButtonStyle(
                  visualDensity: VisualDensity.compact,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                segments: ChartGroup.values
                    .map(
                      (g) => ButtonSegment<ChartGroup>(
                        value: g,
                        label: Text(g.label),
                      ),
                    )
                    .toList(),
                selected: {_selectedGroup},
                onSelectionChanged: (set) => _selectGroupByTap(set.first),
              ),
            ),
          IconButton(
            tooltip: '刷新',
            onPressed: refreshing ? null : _refreshCurrentGroup,
            icon: refreshing
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.refresh_rounded, size: 21),
          ),
        ],
      ),
      body: Column(
        children: [
          if (!isDesktop)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 2, 12, 6),
              child: SizedBox(
                width: double.infinity,
                child: SegmentedButton<ChartGroup>(
                  showSelectedIcon: false,
                  style: const ButtonStyle(
                    visualDensity: VisualDensity.compact,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  segments: ChartGroup.values
                      .map(
                        (g) => ButtonSegment<ChartGroup>(
                          value: g,
                          label: Text(g.label),
                        ),
                      )
                      .toList(),
                  selected: {_selectedGroup},
                  onSelectionChanged: (set) => _selectGroupByTap(set.first),
                ),
              ),
            ),
          Expanded(
            child: PageView(
              controller: _groupPageController,
              physics: hasTabScope
                  ? const NeverScrollableScrollPhysics(
                      parent: ClampingScrollPhysics(),
                    )
                  : const ClampingScrollPhysics(),
              onPageChanged: (idx) {
                final next = ChartGroup.values[idx];
                if (next != _selectedGroup) {
                  setState(() => _selectedGroup = next);
                }
                _ensureGroupLoaded(next);
              },
              children: [
                for (final group in ChartGroup.values)
                  KeepAlivePage(
                    child: _buildGroupBody(group, cs),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildGroupBody(ChartGroup group, ColorScheme cs) {
    final defs = ChartCatalog.byGroup(group);
    final state = _groups[group]!;
    final isStyles = group == ChartGroup.styles;
    final showStyleGrid = isStyles && _selectedStyleKey != null;

    return Column(
      children: [
        // 风格片单筛选标签位于「片单」子页内部，左右切页时随页平滑滑入，无高度跳变
        if (isStyles)
          HorizontalSwipeExclusion(
            child: SizedBox(
              height: 38,
              child: ListView.separated(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
                scrollDirection: Axis.horizontal,
                physics: const ClampingScrollPhysics(),
                itemCount: defs.length + 1,
                separatorBuilder: (_, _) => const SizedBox(width: 6),
                itemBuilder: (_, i) {
                  if (i == 0) {
                    return _CompactTagPill(
                      label: '全部',
                      selected: _selectedStyleKey == null,
                      onTap: () => _selectStyle(null),
                    );
                  }
                  final def = defs[i - 1];
                  return _CompactTagPill(
                    label: def.title,
                    selected: _selectedStyleKey == def.key,
                    onTap: () => _selectStyle(def.key),
                  );
                },
              ),
            ),
          ),
        if (showStyleGrid && _refreshingStyle)
          const LoadingProgressBar(label: '更新片单')
        else if (!showStyleGrid && state.refreshing)
          LoadingProgressBar(
            label: '更新榜单',
            progress: state.loadTotal > 0
                ? state.loadDone / state.loadTotal
                : null,
            detail: state.loadTotal > 0
                ? '${state.loadDone}/${state.loadTotal}'
                : null,
          )
        else if (!showStyleGrid &&
            (state.fetching ||
                (state.loadTotal > 0 && state.loadDone < state.loadTotal)))
          LoadingProgressBar(
            label: '加载榜单',
            progress: state.loadTotal > 0
                ? state.loadDone / state.loadTotal
                : null,
            detail: state.loadTotal > 0
                ? '${state.loadDone}/${state.loadTotal}'
                : null,
          )
        else if (showStyleGrid && _loadingStyle)
          const LoadingProgressBar(label: '加载片单'),
        Expanded(
          child: showStyleGrid
              ? RefreshIndicator(
                  onRefresh: _refreshCurrentGroup,
                  child: _buildStyleGrid(_selectedStyleKey!, cs),
                )
              : (!state.completed && state.railEntries.isEmpty)
                  ? const SkeletonDiscoverRails(railCount: 3)
                  : RefreshIndicator(
                      onRefresh: () => _loadGroup(group, isRefresh: true),
                      child: ListView.builder(
                        padding: const EdgeInsets.only(top: 4, bottom: 20),
                        scrollCacheExtent: const ScrollCacheExtent.pixels(600),
                        itemCount: defs.length,
                        itemBuilder: (_, index) {
                          final def = defs[index];
                          return RepaintBoundary(
                            child: _ChartRailSection(
                              definition: def,
                              entries: state.railEntries[def.key] ?? const [],
                              isLoading: state.fetching,
                              onRetry: () => _reloadSingleRail(group, def),
                              onOpenAll: () => _openChart(def),
                              onTapEntry: _openDetail,
                            ),
                          );
                        },
                      ),
                    ),
        ),
      ],
    );
  }

  Widget _buildStyleGrid(String styleKey, ColorScheme cs) {
    final entries = _styleEntries;
    final def = ChartCatalog.byKey(styleKey);
    if (_loadingStyle && entries.isEmpty) {
      return const SkeletonPosterGrid(count: 9);
    }
    if (entries.isEmpty) {
      return CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '暂无影片',
                    style: TextStyle(color: cs.onSurfaceVariant),
                  ),
                  const SizedBox(height: 8),
                  TextButton(
                    onPressed: _refreshCurrentGroup,
                    child: const Text('重试'),
                  ),
                ],
              ),
            ),
          ),
        ],
      );
    }

    return CustomScrollView(
      slivers: [
        if (def != null)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 8, 4),
              child: Row(
                children: [
                  Text(
                    '${def.title} ${entries.length}',
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(
                          color: cs.onSurfaceVariant,
                          fontWeight: FontWeight.w600,
                        ),
                  ),
                  const Spacer(),
                  TextButton(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    onPressed: () => _openChart(
                      def,
                      initialEntries: entries.isNotEmpty ? entries : null,
                    ),
                    child: const Text('列表模式'),
                  ),
                ],
              ),
            ),
          ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(12, 2, 12, 20),
          sliver: SliverLayoutBuilder(
            builder: (ctx, constraints) {
              final cols =
                  AppBreakpoints.posterGridColumns(constraints.crossAxisExtent);
              return SliverGrid(
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: cols,
                  mainAxisSpacing: 12,
                  crossAxisSpacing: 10,
                  childAspectRatio: 0.57,
                ),
                delegate: SliverChildBuilderDelegate(
                  (_, i) => _CompactPosterTile(
                    entry: entries[i],
                    onTap: () => _openDetail(entries[i]),
                  ),
                  childCount: entries.length,
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _CompactTagPill extends StatelessWidget {
  const _CompactTagPill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 170),
          curve: Curves.easeOutCubic,
          decoration: BoxDecoration(
            color: selected ? cs.primary : cs.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(16),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
          child: Center(
            child: AnimatedDefaultTextStyle(
              duration: const Duration(milliseconds: 170),
              curve: Curves.easeOutCubic,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                color: selected ? cs.onPrimary : cs.onSurfaceVariant,
              ),
              child: Text(label),
            ),
          ),
        ),
      ),
    );
  }
}

class _ChartRailSection extends StatelessWidget {
  const _ChartRailSection({
    required this.definition,
    required this.entries,
    required this.isLoading,
    required this.onRetry,
    required this.onOpenAll,
    required this.onTapEntry,
  });

  final ChartDefinition definition;
  final List<ChartEntry> entries;
  final bool isLoading;
  final VoidCallback onRetry;
  final VoidCallback onOpenAll;
  final ValueChanged<ChartEntry> onTapEntry;

  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final isDesktop = AppBreakpoints.isDesktop(context);
    final tileW = isDesktop ? 124.0 : 96.0;
    final posterH = isDesktop ? 174.0 : 136.0;
    final railH = isDesktop ? 218.0 : 176.0;
    final hPad = isDesktop ? 16.0 : 12.0;

    return Padding(
      padding: EdgeInsets.only(bottom: isDesktop ? 16 : 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(hPad, 0, isDesktop ? 8 : 4, 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    definition.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: tt.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                      fontSize: isDesktop ? 16 : 15,
                    ),
                  ),
                ),
                InkWell(
                  borderRadius: BorderRadius.circular(6),
                  onTap: onOpenAll,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '全部',
                          style: tt.labelMedium?.copyWith(
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                        Icon(
                          Icons.chevron_right_rounded,
                          size: 16,
                          color: cs.onSurfaceVariant,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          // 横向视频列表始终只负责自身滚动：即使滑到边界也停住，
          // 不参与切页手势，避免切换分类后再次滑动列表时误触页面切换。
          HorizontalSwipeExclusion(
            child: SizedBox(
              height: railH,
              child: entries.isEmpty
                  ? (isLoading
                      ? const SkeletonPosterRow()
                      : Center(
                          child: TextButton(
                            onPressed: onRetry,
                            child: const Text('重试'),
                          ),
                        ))
                  : ListView.separated(
                      padding: EdgeInsets.symmetric(horizontal: hPad),
                      scrollDirection: Axis.horizontal,
                      physics: const ClampingScrollPhysics(),
                      itemCount: entries.length,
                      separatorBuilder: (_, _) =>
                          SizedBox(width: isDesktop ? 12 : 8),
                      itemBuilder: (_, i) => SizedBox(
                        width: tileW,
                        child: _CompactPosterTile(
                          entry: entries[i],
                          posterHeight: posterH,
                          onTap: () => onTapEntry(entries[i]),
                        ),
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CompactPosterTile extends StatelessWidget {
  const _CompactPosterTile({
    required this.entry,
    required this.onTap,
    this.posterHeight,
  });

  final ChartEntry entry;
  final VoidCallback onTap;
  final double? posterHeight;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;

    final poster = Stack(
      fit: posterHeight == null ? StackFit.expand : StackFit.loose,
      children: [
        PosterImage(
          url: entry.coverUrl,
          width: double.infinity,
          height: posterHeight,
          borderRadius: 7,
        ),
        Positioned(
          left: 4,
          top: 4,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
            decoration: BoxDecoration(
              color: entry.rank <= 3
                  ? cs.primary
                  : Colors.black.withValues(alpha: 0.7),
              borderRadius: BorderRadius.circular(4),
            ),
            child: Text(
              '#${entry.rank}',
              style: TextStyle(
                color: entry.rank <= 3 ? cs.onPrimary : Colors.white,
                fontSize: 9.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
        if (entry.score.isNotEmpty)
          Positioned(
            right: 4,
            bottom: 4,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.74),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(
                entry.score,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
      ],
    );

    return TactilePress(
      borderRadius: 7,
      pressScale: 0.965,
      hoverScale: 1.025,
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (posterHeight != null)
            SizedBox(height: posterHeight, child: poster)
          else
            Expanded(child: poster),
          const SizedBox(height: 4),
          Text(
            entry.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: tt.bodySmall?.copyWith(
              fontWeight: FontWeight.w600,
              fontSize: 12,
            ),
          ),
          if (entry.year.isNotEmpty)
            Text(
              entry.year,
              maxLines: 1,
              style: tt.labelSmall?.copyWith(
                color: cs.onSurfaceVariant,
                fontSize: 10.5,
              ),
            ),
        ],
      ),
    );
  }
}
