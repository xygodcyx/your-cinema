import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../data/models/chart_models.dart';
import '../../services/douban_chart_service.dart';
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
  List<ChartEntry> _entries = const [];
  bool _loading = true;
  bool _refreshing = false;
  String _filter = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final svc = context.read<DoubanChartService>();
    final data = await svc.loadChart(widget.definition.key);
    if (!mounted) return;
    setState(() {
      _entries = data;
      _loading = false;
    });
  }

  Future<void> _refresh() async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    final svc = context.read<DoubanChartService>();
    final data = await svc.refreshChart(widget.definition);
    if (!mounted) return;
    setState(() {
      _entries = data;
      _refreshing = false;
    });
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
  Widget build(BuildContext context) {
    final items = _filtered;
    final cs = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.definition.title),
        actions: [
          if (widget.definition.rexxarIds.isNotEmpty)
            IconButton(
              tooltip: '刷新',
              onPressed: _refreshing ? null : _refresh,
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
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    onChanged: (v) => setState(() => _filter = v),
                    decoration: const InputDecoration(
                      hintText: '筛选片名 / 导演 / 主演',
                      prefixIcon: Icon(Icons.search_rounded, size: 20),
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Text(
                  '${items.length} 部',
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Row(
              children: [
                Text(
                  widget.definition.sourceLabel,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                ),
              ],
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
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
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                          itemCount: items.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 10),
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
                              quote: item.quote,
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
    );
  }
}
