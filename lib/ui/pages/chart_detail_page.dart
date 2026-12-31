import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/ui/responsive.dart';
import '../../data/charts/chart_catalog.dart';
import '../../data/models/chart_models.dart';
import '../../services/douban_chart_service.dart';
import '../widgets/loading_progress_bar.dart';
import '../widgets/skeleton.dart';
import '../widgets/video_meta_card.dart';
import 'video_detail_page.dart';

class ChartDetailPage extends StatefulWidget {
  const ChartDetailPage({
    super.key,
    required this.definition,
  });

  final ChartDefinition definition;

  @override
  State<ChartDetailPage> createState() => _ChartDetailPageState();
}

class _ChartDetailPageState extends State<ChartDetailPage> {
  late ChartDefinition _currentDef;
  List<ChartEntry> _entries = const [];
  bool _loading = true;
  bool _refreshing = false;
  String _filter = '';
  final TextEditingController _filterCtrl = TextEditingController();
  CancelToken? _loadToken;

  @override
  void initState() {
    super.initState();
    _currentDef = widget.definition;
    _load();
  }

  Future<void> _load() async {
    _loadToken?.cancel();
    final token = CancelToken();
    _loadToken = token;
    setState(() {
      _entries = const [];
      _loading = true;
    });
    final svc = context.read<DoubanChartService>();
    final data = await svc.loadChart(
      _currentDef.key,
      cancelToken: token,
      onPartial: (partial) {
        if (!mounted || token.isCancelled) return;
        setState(() {
          _entries = partial;
          _loading = false;
        });
      },
    );
    if (!mounted || token.isCancelled) return;
    setState(() {
      _entries = data;
      _loading = false;
    });
  }

  Future<void> _switchCategory(ChartDefinition next) async {
    if (next.key == _currentDef.key) return;
    setState(() {
      _currentDef = next;
      _filter = '';
      _filterCtrl.clear();
    });
    await _load();
  }

  Future<void> _refresh() async {
    if (_refreshing) return;
    _loadToken?.cancel();
    final token = CancelToken();
    _loadToken = token;
    setState(() => _refreshing = true);
    final svc = context.read<DoubanChartService>();
    final data = await svc.refreshChart(
      _currentDef,
      cancelToken: token,
      onPartial: (partial) {
        if (!mounted || token.isCancelled) return;
        setState(() => _entries = partial);
      },
    );
    if (!mounted || token.isCancelled) return;
    setState(() {
      _entries = data;
      _refreshing = false;
    });
  }

  void _openAllCategoriesSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (ctx) {
        final cs = Theme.of(ctx).colorScheme;
        final tt = Theme.of(ctx).textTheme;
        return DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.62,
          minChildSize: 0.4,
          maxChildSize: 0.85,
          builder: (_, scrollCtrl) => ListView(
            controller: scrollCtrl,
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            children: [
              for (final g in ChartGroup.values) ...[
                Padding(
                  padding: const EdgeInsets.only(top: 10, bottom: 8),
                  child: Text(
                    g.label,
                    style: tt.labelLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: ChartCatalog.byGroup(g).map((def) {
                    final selected = def.key == _currentDef.key;
                    return Material(
                      color: selected ? cs.primary : cs.surfaceContainerHigh,
                      borderRadius: BorderRadius.circular(14),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(14),
                        onTap: () {
                          Navigator.of(ctx).pop();
                          _switchCategory(def);
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 6,
                          ),
                          child: Text(
                            def.title,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: selected
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                              color: selected
                                  ? cs.onPrimary
                                  : cs.onSurface,
                            ),
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  List<ChartEntry> get _filtered {
    final q = _filter.trim().toLowerCase();
    if (q.isEmpty) return _entries;
    return _entries.where((e) {
      return e.title.toLowerCase().contains(q) ||
          e.director.toLowerCase().contains(q) ||
          e.actors.toLowerCase().contains(q) ||
          e.region.toLowerCase().contains(q) ||
          e.genres.toLowerCase().contains(q);
    }).toList();
  }

  @override
  void dispose() {
    _loadToken?.cancel();
    _filterCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final items = _filtered;
    final cs = Theme.of(context).colorScheme;
    final siblings = ChartCatalog.byGroup(_currentDef.group);

    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 48,
        title: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: _openAllCategoriesSheet,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    '${_currentDef.title} (${items.length})',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 2),
                const Icon(Icons.keyboard_arrow_down_rounded, size: 20),
              ],
            ),
          ),
        ),
        actions: [
          if (_currentDef.rexxarIds.isNotEmpty)
            IconButton(
              tooltip: '刷新',
              onPressed: _refreshing ? null : _refresh,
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
      body: ResponsiveCenter(
        maxWidth: 1080,
        child: Column(
          children: [
            if (_refreshing || _loading)
              LoadingProgressBar(
                label: _refreshing ? '刷新榜单' : '加载榜单',
              ),
            // 页内直切同组分类
            SizedBox(
              height: 36,
              child: ListView.separated(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
                scrollDirection: Axis.horizontal,
                itemCount: siblings.length,
                separatorBuilder: (_, _) => const SizedBox(width: 6),
                itemBuilder: (_, idx) {
                  final def = siblings[idx];
                  final selected = def.key == _currentDef.key;
                  return Material(
                    color: Colors.transparent,
                    borderRadius: BorderRadius.circular(14),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(14),
                      onTap: () => _switchCategory(def),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 170),
                        curve: Curves.easeOutCubic,
                        decoration: BoxDecoration(
                          color: selected
                              ? cs.primary
                              : cs.surfaceContainerHigh,
                          borderRadius: BorderRadius.circular(14),
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        child: Center(
                          child: AnimatedDefaultTextStyle(
                            duration: const Duration(milliseconds: 170),
                            curve: Curves.easeOutCubic,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: selected
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                              color: selected
                                  ? cs.onPrimary
                                  : cs.onSurfaceVariant,
                            ),
                            child: Text(def.title),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
            child: SizedBox(
              height: 38,
              child: TextField(
                controller: _filterCtrl,
                onChanged: (v) => setState(() => _filter = v),
                decoration: InputDecoration(
                  hintText: '筛选片名 / 导演 / 主演',
                  prefixIcon: const Icon(Icons.search_rounded, size: 18),
                  suffixIcon: _filter.isNotEmpty
                      ? IconButton(
                          visualDensity: VisualDensity.compact,
                          onPressed: () {
                            _filterCtrl.clear();
                            setState(() => _filter = '');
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
          Expanded(
            child: _loading
                ? const SkeletonVideoCardList(count: 6)
                : items.isEmpty
                    ? Center(
                        child: Text(
                          '暂无匹配影片',
                          style: TextStyle(color: cs.onSurfaceVariant),
                        ),
                      )
                    : RefreshIndicator(
                        onRefresh: _refresh,
                        child: ListView.separated(
                          keyboardDismissBehavior:
                              ScrollViewKeyboardDismissBehavior.onDrag,
                          padding: const EdgeInsets.fromLTRB(12, 2, 12, 20),
                          itemCount: items.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 8),
                          itemBuilder: (_, idx) {
                            final item = items[idx];
                            return VideoMetaCard(
                              title: item.title,
                              coverUrl: item.coverUrl,
                              rank: item.rank,
                              score: item.score,
                              dateText: item.displayDate,
                              region: item.region,
                              genres: item.genres,
                              director: item.director,
                              actors: item.actors,
                              onTap: () {
                                Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                    builder: (_) => VideoDetailPage.fromChart(
                                      entry: item,
                                    ),
                                  ),
                                );
                              },
                            );
                          },
                        ),
                      ),
          ),
        ],
      ),
      ),
    );
  }
}
