import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../data/charts/chart_catalog.dart';
import '../../data/models/chart_models.dart';
import '../../services/douban_chart_service.dart';
import '../widgets/loading_progress_bar.dart';
import '../widgets/poster_image.dart';
import '../widgets/skeleton.dart';
import 'chart_detail_page.dart';
import 'video_detail_page.dart';

class DiscoverPage extends StatefulWidget {
  const DiscoverPage({
    super.key,
    required this.onJumpSearch,
  });

  final VoidCallback onJumpSearch;

  @override
  State<DiscoverPage> createState() => _DiscoverPageState();
}

class _DiscoverPageState extends State<DiscoverPage> {
  ChartGroup _selectedGroup = ChartGroup.core;
  String? _selectedStyleKey; // null = 全部横排，选定风格时原地切换三列海报网格
  final Map<String, List<ChartEntry>> _railCache = {};
  final Map<String, List<ChartEntry>> _fullStyleCache = {};
  bool _initializing = true;
  int _initDone = 0;
  int _initTotal = 0;
  bool _refreshing = false;
  int _refreshDone = 0;
  int _refreshTotal = 0;

  @override
  void initState() {
    super.initState();
    _loadCurrentGroup();
  }

  Future<void> _loadCurrentGroup() async {
    final svc = context.read<DoubanChartService>();
    final defs = ChartCatalog.byGroup(_selectedGroup);
    if (_initializing && mounted) {
      setState(() {
        _initDone = 0;
        _initTotal = defs.length;
      });
    }
    await svc.ensureSeededFromAsset();
    final loaded = <String, List<ChartEntry>>{};
    var done = 0;
    await Future.wait(
      defs.map((def) async {
        loaded[def.key] = await svc.loadChart(def.key, limit: 15);
        done++;
        if (_initializing && mounted) {
          setState(() => _initDone = done);
        }
      }),
    );
    if (!mounted) return;
    setState(() {
      _railCache.addAll(loaded);
      _initializing = false;
    });
  }

  Future<void> _selectStyle(String? key) async {
    setState(() => _selectedStyleKey = key);
    if (key == null || _fullStyleCache.containsKey(key)) return;
    final svc = context.read<DoubanChartService>();
    final all = await svc.loadChart(key);
    if (!mounted) return;
    setState(() => _fullStyleCache[key] = all);
  }

  Future<void> _refreshCurrentGroup() async {
    if (_refreshing) return;
    setState(() {
      _refreshing = true;
      _refreshDone = 0;
      _refreshTotal = 0;
    });
    final svc = context.read<DoubanChartService>();
    if (_selectedGroup == ChartGroup.styles && _selectedStyleKey != null) {
      final def = ChartCatalog.byKey(_selectedStyleKey!);
      if (def != null) {
        final fresh = await svc.refreshChart(def);
        if (mounted) {
          setState(() {
            _fullStyleCache[def.key] = fresh;
            _railCache[def.key] = fresh.take(15).toList();
          });
        }
      }
    } else {
      await svc.refreshGroup(
        _selectedGroup,
        onProgress: (done, total) {
          if (!mounted) return;
          setState(() {
            _refreshDone = done;
            _refreshTotal = total;
          });
        },
      );
      await _loadCurrentGroup();
    }
    if (!mounted) return;
    setState(() {
      _refreshing = false;
      _refreshDone = 0;
      _refreshTotal = 0;
    });
  }

  void _openChart(ChartDefinition def) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ChartDetailPage(definition: def),
      ),
    );
  }

  void _openDetail(ChartEntry entry) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => VideoDetailPage.fromChart(entry: entry),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final defs = ChartCatalog.byGroup(_selectedGroup);
    final cs = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 50,
        titleSpacing: 12,
        title: GestureDetector(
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
                if (_refreshing)
            LoadingProgressBar(
              label: '更新榜单',
              progress:
                  _refreshTotal > 0 ? _refreshDone / _refreshTotal : null,
              detail:
                  _refreshTotal > 0 ? '$_refreshDone/$_refreshTotal' : null,
            )
          else if (_initializing)
            LoadingProgressBar(
              label: '加载榜单',
              progress: _initTotal > 0 ? _initDone / _initTotal : null,
              detail: _initTotal > 0 ? '$_initDone/$_initTotal' : null,
            ),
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
        actions: [
          IconButton(
            tooltip: '刷新',
            onPressed: _refreshing ? null : _refreshCurrentGroup,
            icon: _refreshing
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
                onSelectionChanged: (set) {
                  final next = set.first;
                  if (next == _selectedGroup) return;
                  setState(() {
                    _selectedGroup = next;
                    _selectedStyleKey = null;
                  });
                  _loadCurrentGroup();
                },
              ),
            ),
          ),
          // 风格片单使用单行紧凑横向标签条，避免大面积占屏
          if (_selectedGroup == ChartGroup.styles)
            SizedBox(
              height: 38,
              child: ListView.separated(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
                scrollDirection: Axis.horizontal,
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
          if (_refreshing)
            LoadingProgressBar(
              label: '更新榜单',
              progress:
                  _refreshTotal > 0 ? _refreshDone / _refreshTotal : null,
              detail:
                  _refreshTotal > 0 ? '$_refreshDone/$_refreshTotal' : null,
            )
          else if (_initializing)
            LoadingProgressBar(
              label: '加载榜单',
              progress: _initTotal > 0 ? _initDone / _initTotal : null,
              detail: _initTotal > 0 ? '$_initDone/$_initTotal' : null,
            ),
          Expanded(
            child: _initializing
                ? const SkeletonDiscoverRails(railCount: 3)
                : RefreshIndicator(
                    onRefresh: _refreshCurrentGroup,
                    child: (_selectedGroup == ChartGroup.styles &&
                            _selectedStyleKey != null)
                        ? _buildStyleGrid(_selectedStyleKey!, cs)
                        : ListView.builder(
                            padding: const EdgeInsets.only(top: 4, bottom: 20),
                            itemCount: defs.length,
                            itemBuilder: (_, index) {
                              final def = defs[index];
                              return _ChartRailSection(
                                definition: def,
                                entries: _railCache[def.key] ?? const [],
                                onOpenAll: () => _openChart(def),
                                onTapEntry: _openDetail,
                              );
                            },
                          ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildStyleGrid(String styleKey, ColorScheme cs) {
    final entries =
        _fullStyleCache[styleKey] ?? _railCache[styleKey] ?? const [];
    final def = ChartCatalog.byKey(styleKey);
    if (entries.isEmpty) {
      return const SkeletonPosterGrid(count: 9);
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
                    onPressed: () => _openChart(def),
                    child: const Text('列表模式'),
                  ),
                ],
              ),
            ),
          ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(12, 2, 12, 20),
          sliver: SliverGrid(
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 3,
              mainAxisSpacing: 10,
              crossAxisSpacing: 8,
              childAspectRatio: 0.56,
            ),
            delegate: SliverChildBuilderDelegate(
              (_, i) => _CompactPosterTile(
                entry: entries[i],
                onTap: () => _openDetail(entries[i]),
              ),
              childCount: entries.length,
            ),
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
      color: selected ? cs.primary : cs.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
          child: Center(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                color: selected ? cs.onPrimary : cs.onSurfaceVariant,
              ),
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
    required this.onOpenAll,
    required this.onTapEntry,
  });

  final ChartDefinition definition;
  final List<ChartEntry> entries;
  final VoidCallback onOpenAll;
  final ValueChanged<ChartEntry> onTapEntry;

  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 4, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    definition.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: tt.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                      fontSize: 15,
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
          SizedBox(
            height: 176,
            child: entries.isEmpty
                ? const SkeletonPosterRow()
                : ListView.separated(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    scrollDirection: Axis.horizontal,
                    itemCount: entries.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 8),
                    itemBuilder: (_, i) => SizedBox(
                      width: 96,
                      child: _CompactPosterTile(
                        entry: entries[i],
                        posterHeight: 136,
                        onTap: () => onTapEntry(entries[i]),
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

    return InkWell(
      borderRadius: BorderRadius.circular(7),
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
