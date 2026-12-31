import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../data/charts/chart_catalog.dart';
import '../../data/models/chart_models.dart';
import '../../services/douban_chart_service.dart';
import '../widgets/poster_image.dart';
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
  final Map<String, List<ChartEntry>> _railCache = {};
  bool _initializing = true;
  bool _refreshing = false;

  @override
  void initState() {
    super.initState();
    _loadCurrentGroup();
  }

  Future<void> _loadCurrentGroup() async {
    final svc = context.read<DoubanChartService>();
    await svc.ensureSeededFromAsset();
    final defs = ChartCatalog.byGroup(_selectedGroup);
    final loaded = <String, List<ChartEntry>>{};
    await Future.wait(
      defs.map((def) async {
        loaded[def.key] = await svc.loadChart(def.key, limit: 15);
      }),
    );
    if (!mounted) return;
    setState(() {
      _railCache.addAll(loaded);
      _initializing = false;
    });
  }

  Future<void> _refreshCurrentGroup() async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    final svc = context.read<DoubanChartService>();
    await svc.refreshGroup(_selectedGroup);
    await _loadCurrentGroup();
    if (!mounted) return;
    setState(() => _refreshing = false);
  }

  void _openChart(ChartDefinition def) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ChartDetailPage(definition: def),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final defs = ChartCatalog.byGroup(_selectedGroup);
    final cs = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text('发现'),
        actions: [
          IconButton(
            tooltip: '搜索',
            onPressed: widget.onJumpSearch,
            icon: const Icon(Icons.search_rounded),
          ),
          IconButton(
            tooltip: '刷新榜单',
            onPressed: _refreshing ? null : _refreshCurrentGroup,
            icon: _refreshing
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
            child: SizedBox(
              width: double.infinity,
              child: SegmentedButton<ChartGroup>(
                showSelectedIcon: false,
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
                  setState(() => _selectedGroup = next);
                  _loadCurrentGroup();
                },
              ),
            ),
          ),
          Expanded(
            child: _initializing
                ? const Center(child: CircularProgressIndicator())
                : RefreshIndicator(
                    onRefresh: _refreshCurrentGroup,
                    child: ListView.builder(
                      padding: const EdgeInsets.only(bottom: 24),
                      itemCount: defs.length +
                          (_selectedGroup == ChartGroup.styles ? 1 : 0),
                      itemBuilder: (context, index) {
                        if (_selectedGroup == ChartGroup.styles && index == 0) {
                          return Padding(
                            padding: const EdgeInsets.fromLTRB(16, 2, 16, 14),
                            child: Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: defs
                                  .map(
                                    (def) => ActionChip(
                                      label: Text(def.title),
                                      onPressed: () => _openChart(def),
                                    ),
                                  )
                                  .toList(),
                            ),
                          );
                        }

                        final def = defs[
                            _selectedGroup == ChartGroup.styles
                                ? index - 1
                                : index];
                        final entries = _railCache[def.key] ?? const [];
                        return _ChartRailSection(
                          definition: def,
                          entries: entries,
                          onOpenAll: () => _openChart(def),
                          onTapEntry: (entry) {
                            Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                builder: (_) =>
                                    VideoDetailPage.fromChart(entry: entry),
                              ),
                            );
                          },
                          mutedColor: cs.onSurfaceVariant,
                        );
                      },
                    ),
                  ),
          ),
        ],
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
    required this.mutedColor,
  });

  final ChartDefinition definition;
  final List<ChartEntry> entries;
  final VoidCallback onOpenAll;
  final ValueChanged<ChartEntry> onTapEntry;
  final Color mutedColor;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;

    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 8, 8),
            child: Row(
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Flexible(
                        child: Text(
                          definition.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: tt.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        definition.sourceLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: tt.labelSmall?.copyWith(color: mutedColor),
                      ),
                    ],
                  ),
                ),
                TextButton(
                  onPressed: onOpenAll,
                  child: const Text('全部'),
                ),
              ],
            ),
          ),
          SizedBox(
            height: 214,
            child: entries.isEmpty
                ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
                : ListView.separated(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    scrollDirection: Axis.horizontal,
                    itemCount: entries.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 10),
                    itemBuilder: (_, i) {
                      final e = entries[i];
                      return SizedBox(
                        width: 108,
                        child: InkWell(
                          borderRadius: BorderRadius.circular(8),
                          onTap: () => onTapEntry(e),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Stack(
                                children: [
                                  PosterImage(
                                    url: e.coverUrl,
                                    width: 108,
                                    height: 152,
                                    borderRadius: 8,
                                  ),
                                  Positioned(
                                    left: 5,
                                    top: 5,
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 5,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        color: e.rank <= 3
                                            ? cs.primary
                                            : Colors.black
                                                .withValues(alpha: 0.72),
                                        borderRadius: BorderRadius.circular(4),
                                      ),
                                      child: Text(
                                        '#${e.rank}',
                                        style: TextStyle(
                                          color: e.rank <= 3
                                              ? cs.onPrimary
                                              : Colors.white,
                                          fontSize: 10,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ),
                                  ),
                                  if (e.score.isNotEmpty)
                                    Positioned(
                                      right: 5,
                                      bottom: 5,
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 5,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color: Colors.black
                                              .withValues(alpha: 0.75),
                                          borderRadius:
                                              BorderRadius.circular(4),
                                        ),
                                        child: Text(
                                          e.score,
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              Text(
                                e.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: tt.bodySmall?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                [
                                  if (e.year.isNotEmpty) e.year,
                                  if (e.director.isNotEmpty) e.director,
                                ].join(' · '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: tt.labelSmall?.copyWith(
                                  color: mutedColor,
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
