import 'dart:async';

import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../data/db/app_database.dart';
import '../../services/douban_chart_service.dart';
import '../../services/search_engine.dart';
import '../widgets/video_meta_card.dart';
import 'video_detail_page.dart';

class SearchPage extends StatefulWidget {
  const SearchPage({super.key});

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode();

  StreamSubscription<SearchProgressEvent>? _sub;
  CancelToken? _cancelToken;

  List<String> _history = const [];
  List<String> _hotTerms = const [];
  SearchProgressEvent? _result;
  bool _localOnly = false;
  String? _selectedSourceFilter;

  @override
  void initState() {
    super.initState();
    _loadSuggestions();
  }

  Future<void> _loadSuggestions() async {
    final chartSvc = context.read<DoubanChartService>();
    final hist = await AppDatabase.instance.getSearchHistory();
    final hotMovies = await chartSvc.loadChart('hot_movie', limit: 8);
    final hotTv = await chartSvc.loadChart('hot_tv', limit: 6);
    if (!mounted) return;
    setState(() {
      _history = hist;
      _hotTerms = {
        ...hotMovies.map((e) => e.title),
        ...hotTv.map((e) => e.title),
      }.take(12).toList();
    });
  }

  void _runSearch(String raw) {
    final kw = raw.trim();
    if (kw.isEmpty) return;
    _controller.text = kw;
    _controller.selection = TextSelection.collapsed(offset: kw.length);
    _focusNode.unfocus();

    _cancelToken?.cancel();
    _sub?.cancel();
    final token = CancelToken();
    _cancelToken = token;

    setState(() {
      _selectedSourceFilter = null;
    });

    final engine = context.read<MultiSourceSearchEngine>();
    _sub = engine
        .search(kw, cancelToken: token, localOnly: _localOnly)
        .listen((event) {
      if (!mounted) return;
      setState(() => _result = event);
      if (!event.isSearching) {
        _loadSuggestions();
      }
    });
  }

  void _clearQuery() {
    _cancelToken?.cancel();
    _sub?.cancel();
    _controller.clear();
    setState(() {
      _result = null;
      _selectedSourceFilter = null;
    });
  }

  List<SearchHit> get _visibleHits {
    final hits = _result?.hits ?? const <SearchHit>[];
    final f = _selectedSourceFilter;
    if (f == null) return hits;
    if (f == '本地库') {
      return hits.where((h) => h.fromLocalCache).toList();
    }
    return hits.where((h) => h.sourceNames.contains(f)).toList();
  }

  @override
  void dispose() {
    _cancelToken?.cancel();
    _sub?.cancel();
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final res = _result;
    final hits = _visibleHits;

    return Scaffold(
      appBar: AppBar(
        title: const Text('搜索'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilterChip(
              label: const Text('仅本地'),
              selected: _localOnly,
              onSelected: (v) {
                setState(() => _localOnly = v);
                if (_controller.text.trim().isNotEmpty) {
                  _runSearch(_controller.text);
                }
              },
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _controller,
                    focusNode: _focusNode,
                    textInputAction: TextInputAction.search,
                    onSubmitted: _runSearch,
                    decoration: InputDecoration(
                      hintText: '片名 / 导演 / 主演',
                      prefixIcon: const Icon(Icons.search_rounded, size: 20),
                      suffixIcon: _controller.text.isNotEmpty || res != null
                          ? IconButton(
                              onPressed: _clearQuery,
                              icon: const Icon(Icons.close_rounded, size: 18),
                            )
                          : null,
                      isDense: true,
                    ),
                    onChanged: (_) => setState(() {}),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: () => _runSearch(_controller.text),
                  child: const Text('搜索'),
                ),
              ],
            ),
          ),
          if (res != null && res.isSearching)
            const LinearProgressIndicator(minHeight: 2),
          if (res != null && res.sourceStatuses.isNotEmpty)
            SizedBox(
              height: 44,
              child: ListView.separated(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                scrollDirection: Axis.horizontal,
                itemCount: res.sourceStatuses.length + 1,
                separatorBuilder: (_, _) => const SizedBox(width: 6),
                itemBuilder: (_, idx) {
                  if (idx == 0) {
                    return ChoiceChip(
                      label: Text('全部 (${res.hits.length})'),
                      selected: _selectedSourceFilter == null,
                      onSelected: (_) =>
                          setState(() => _selectedSourceFilter = null),
                    );
                  }
                  final st = res.sourceStatuses[idx - 1];
                  final label = switch (st.state) {
                    SourceQueryState.searching => '${st.sourceName} …',
                    SourceQueryState.done => st.latencyMs != null
                        ? '${st.sourceName} ${st.hitCount} · ${st.latencyMs}ms'
                        : '${st.sourceName} ${st.hitCount}',
                    SourceQueryState.error => '${st.sourceName} 失败',
                  };
                  return ChoiceChip(
                    label: Text(label),
                    selected: _selectedSourceFilter == st.sourceName,
                    onSelected: (_) => setState(() {
                      _selectedSourceFilter =
                          _selectedSourceFilter == st.sourceName
                              ? null
                              : st.sourceName;
                    }),
                  );
                },
              ),
            ),
          if (res != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
              child: Row(
                children: [
                  Text(
                    res.isSearching
                        ? '已命中 ${hits.length} 条 · 多源并发检索中'
                        : '共 ${hits.length} 条',
                    style: tt.labelSmall?.copyWith(color: cs.onSurfaceVariant),
                  ),
                  const Spacer(),
                  if (res.savedCount > 0)
                    Text(
                      '已入库 ${res.savedCount} 条',
                      style: tt.labelSmall?.copyWith(color: cs.primary),
                    ),
                ],
              ),
            ),
          Expanded(
            child: res == null
                ? _buildLandingSuggestions(context)
                : hits.isEmpty
                    ? Center(
                        child: Text(
                          res.isSearching ? '正在搜索' : '未找到相关影片',
                          style: TextStyle(color: cs.onSurfaceVariant),
                        ),
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                        itemCount: hits.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 10),
                        itemBuilder: (_, idx) {
                          final hit = hits[idx];
                          final v = hit.video;
                          final badges = <String>[
                            for (final name in hit.sourceNames)
                              hit.sourceLatencies[name] != null
                                  ? '$name · ${hit.sourceLatencies[name]}ms'
                                  : name,
                            if (hit.fromLocalCache &&
                                !hit.sourceNames.contains('本地库'))
                              '本地缓存',
                          ];
                          return VideoMetaCard(
                            title: v.title,
                            coverUrl: v.coverUrl,
                            score: v.score,
                            dateText: v.displayDate,
                            region: v.area,
                            genres: v.typeName,
                            director: v.director,
                            actors: v.actors,
                            remarks: v.remarks,
                            sourceBadges: badges,
                            onTap: () {
                              Navigator.of(context).push(
                                MaterialPageRoute<void>(
                                  builder: (_) =>
                                      VideoDetailPage.fromVideo(video: v),
                                ),
                              );
                            },
                          );
                        },
                      ),
          ),
        ],
      ),
    );
  }

  Widget _buildLandingSuggestions(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 24),
      children: [
        if (_history.isNotEmpty) ...[
          Row(
            children: [
              Text(
                '最近搜索',
                style: tt.titleSmall?.copyWith(fontWeight: FontWeight.w700),
              ),
              const Spacer(),
              TextButton(
                onPressed: () async {
                  await AppDatabase.instance.clearSearchHistory();
                  if (mounted) setState(() => _history = const []);
                },
                child: const Text('清空'),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: _history
                .map(
                  (kw) => ActionChip(
                    label: Text(kw),
                    onPressed: () => _runSearch(kw),
                  ),
                )
                .toList(),
          ),
          const SizedBox(height: 20),
        ],
        if (_hotTerms.isNotEmpty) ...[
          Text(
            '近期热搜',
            style: tt.titleSmall?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: _hotTerms
                .map(
                  (kw) => ActionChip(
                    label: Text(kw),
                    onPressed: () => _runSearch(kw),
                  ),
                )
                .toList(),
          ),
        ],
      ],
    );
  }
}
