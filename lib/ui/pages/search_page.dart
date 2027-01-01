import 'dart:async';

import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/ui/responsive.dart';
import '../../data/db/app_database.dart';
import '../../services/douban_chart_service.dart';
import '../../services/guess_you_like_service.dart';
import '../../services/hot_search_service.dart';
import '../../services/search_engine.dart';
import '../widgets/app_snack_bar.dart';
import '../widgets/loading_progress_bar.dart';
import '../widgets/skeleton.dart';
import '../widgets/swipe_navigation.dart';
import '../widgets/video_meta_card.dart';
import 'home_shell.dart';
import 'library_page.dart';
import 'video_detail_page.dart';

class SearchPage extends StatefulWidget {
  const SearchPage({super.key, this.initialQuery});

  final String? initialQuery;

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode();

  StreamSubscription<SearchProgressEvent>? _sub;
  CancelToken? _cancelToken;
  CancelToken? _speedToken;
  CancelToken? _suggestToken;
  Timer? _suggestDebounce;
  Timer? _focusDelayTimer;

  List<String> _history = const [];
  bool _loadingHistory = true;
  List<GuessRecommendation> _guessItems = const [];
  bool _loadingGuess = true;
  bool _refreshingGuess = false;
  HotSearchSnapshot? _hotSnapshot;
  bool _loadingHot = true;
  List<String> _suggestions = const [];
  GuessYouLikeService? _guessService;

  SearchProgressEvent? _result;
  bool _searchPending = false;
  bool _localOnly = false;
  bool _speedTesting = false;
  int _speedDone = 0;
  int _speedTotal = 0;
  String? _selectedSourceFilter;

  @override
  void initState() {
    super.initState();
    _searchPending = widget.initialQuery?.trim().isNotEmpty ?? false;
    _loadInitialData();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final initQ = widget.initialQuery?.trim() ?? '';
      if (initQ.isNotEmpty) {
        _runSearch(initQ);
      } else {
        // 等页面推入动画稳定后再弹出软键盘，避免动画中段触发窗口重排卡顿
        _focusDelayTimer = Timer(const Duration(milliseconds: 220), () {
          if (mounted && _result == null) {
            _focusNode.requestFocus();
          }
        });
      }
    });
  }

  void _loadInitialData() {
    final engine = context.read<MultiSourceSearchEngine>();
    final chartSvc = context.read<DoubanChartService>();
    _guessService ??= GuessYouLikeService(
      searchIndex: engine.localIndex,
      chartService: chartSvc,
    );

    // 三个区块完全独立并发加载，互不阻塞，各自以骨架屏过渡
    unawaited(_loadHistoryAndGuess());
    unawaited(_loadHotSearches());
  }

  Future<void> _loadHistoryAndGuess({bool silent = false}) async {
    final engine = context.read<MultiSourceSearchEngine>();
    final chartSvc = context.read<DoubanChartService>();
    _guessService ??= GuessYouLikeService(
      searchIndex: engine.localIndex,
      chartService: chartSvc,
    );

    if (!silent && mounted) {
      setState(() {
        _loadingHistory = _history.isEmpty;
        _loadingGuess = _guessItems.isEmpty;
      });
    }

    final hist = await AppDatabase.instance.getSearchHistory(limit: 10);
    if (!mounted) return;
    setState(() {
      _history = hist;
      _loadingHistory = false;
    });

    final guesses = await _guessService!.getRecommendations(
      recentSearches: hist,
    );
    if (!mounted) return;
    setState(() {
      _guessItems = guesses;
      _loadingGuess = false;
    });
  }

  Future<void> _loadHotSearches() async {
    final engine = context.read<MultiSourceSearchEngine>();
    if (_hotSnapshot == null && mounted) {
      setState(() => _loadingHot = true);
    }
    final hot = await engine.hotSearchService.fetchHotSearches();
    engine.localIndex.boostHotKeywords(hot.items.map((e) => e.title).toList());
    if (!mounted) return;
    setState(() {
      _hotSnapshot = hot;
      _loadingHot = false;
    });
  }

  Future<void> _refreshGuessYouLike() async {
    if (_refreshingGuess) return;
    final engine = context.read<MultiSourceSearchEngine>();
    final chartSvc = context.read<DoubanChartService>();
    _guessService ??= GuessYouLikeService(
      searchIndex: engine.localIndex,
      chartService: chartSvc,
    );
    setState(() => _refreshingGuess = true);

    final next = await _guessService!.getRecommendations(
      recentSearches: _history,
      nextBatch: true,
    );
    if (!mounted) return;
    setState(() {
      _guessItems = next;
      _refreshingGuess = false;
    });
  }

  void _onInputChanged(String val) {
    setState(() {});
    _suggestDebounce?.cancel();
    _suggestToken?.cancel();

    final trimmed = val.trim();
    if (trimmed.isEmpty) {
      setState(() {
        _suggestions = const [];
        _result = null;
        _searchPending = false;
        _selectedSourceFilter = null;
      });
      return;
    }

    if (_result != null || _searchPending) {
      // 用户修改关键词时回到输入联想态
      setState(() {
        _result = null;
        _searchPending = false;
      });
    }

    _suggestDebounce = Timer(const Duration(milliseconds: 140), () async {
      final token = CancelToken();
      _suggestToken = token;
      final engine = context.read<MultiSourceSearchEngine>();
      final list = await engine.suggest(trimmed, cancelToken: token);
      if (!mounted || token.isCancelled || _result != null) return;
      setState(() => _suggestions = list);
    });
  }

  void _runSearch(String raw) {
    final kw = raw.trim();
    if (kw.isEmpty) return;
    _controller.text = kw;
    _controller.selection = TextSelection.collapsed(offset: kw.length);
    _focusNode.unfocus();
    _suggestDebounce?.cancel();
    _suggestToken?.cancel();

    _cancelToken?.cancel();
    _speedToken?.cancel();
    _sub?.cancel();
    final token = CancelToken();
    _cancelToken = token;

    setState(() {
      _suggestions = const [];
      _selectedSourceFilter = null;
      _speedTesting = false;
      _speedDone = 0;
      _speedTotal = 0;
      _searchPending = true;
      _result = null;
    });

    final engine = context.read<MultiSourceSearchEngine>();
    _sub = engine
        .search(kw, cancelToken: token, localOnly: _localOnly)
        .listen((event) {
      if (!mounted) return;
      setState(() {
        _result = event;
        _searchPending = false;
      });
      if (!event.isSearching) {
        unawaited(_loadHistoryAndGuess(silent: true));
      }
    });
  }

  Future<void> _runSpeedTest() async {
    final current = _result;
    if (current == null || current.hits.isEmpty || _speedTesting) return;

    _speedToken?.cancel();
    final token = CancelToken();
    _speedToken = token;
    setState(() {
      _speedTesting = true;
      _speedDone = 0;
      _speedTotal = current.hits.length < 20 ? current.hits.length : 20;
    });

    final engine = context.read<MultiSourceSearchEngine>();
    final sorted = await engine.speedTestHits(
      current.hits,
      cancelToken: token,
      onStep: (done, total) {
        if (!mounted || token.isCancelled) return;
        setState(() {
          _speedDone = done;
          _speedTotal = total;
        });
      },
      onProgress: (partial) {
        if (!mounted || token.isCancelled) return;
        setState(() {
          _result = SearchProgressEvent(
            keyword: current.keyword,
            hits: partial,
            sourceStatuses: current.sourceStatuses,
            isSearching: false,
            resolvedQueries: current.resolvedQueries,
          );
        });
      },
    );

    if (!mounted || token.isCancelled) return;
    setState(() {
      _speedTesting = false;
      _speedDone = 0;
      _speedTotal = 0;
      _result = SearchProgressEvent(
        keyword: current.keyword,
        hits: sorted,
        sourceStatuses: current.sourceStatuses,
        isSearching: false,
        resolvedQueries: current.resolvedQueries,
      );
    });
  }

  Future<void> _addHitToLibrary(SearchHit hit) async {
    if (hit.isInLibrary) return;
    final engine = context.read<MultiSourceSearchEngine>();
    final saved = await engine.saveVideoToLibrary(hit.video);
    if (!mounted) return;

    final cur = _result;
    if (cur != null) {
      final updatedHits = cur.hits.map((h) {
        if (h.video.normalizedKey == hit.video.normalizedKey) {
          return h.copyWith(video: saved, isInLibrary: true);
        }
        return h;
      }).toList();
      setState(() {
        _result = SearchProgressEvent(
          keyword: cur.keyword,
          hits: updatedHits,
          sourceStatuses: cur.sourceStatuses,
          isSearching: cur.isSearching,
          resolvedQueries: cur.resolvedQueries,
        );
      });
    }
    AppSnackBar.show(
      context,
      '已加入片库 ${saved.title}',
      actionLabel: '去查看',
      onAction: () => HomeShell.jumpToLibrary(LibrarySection.saved),
    );
  }

  void _clearQuery() {
    _cancelToken?.cancel();
    _speedToken?.cancel();
    _suggestToken?.cancel();
    _sub?.cancel();
    _controller.clear();
    setState(() {
      _result = null;
      _searchPending = false;
      _suggestions = const [];
      _selectedSourceFilter = null;
      _speedTesting = false;
      _speedDone = 0;
      _speedTotal = 0;
    });
    _focusNode.requestFocus();
  }

  List<SearchHit> get _visibleHits {
    final hits = _result?.hits ?? const <SearchHit>[];
    final f = _selectedSourceFilter;
    if (f == null) return hits;
    if (f == '本地') {
      return hits.where((h) => h.isInLibrary).toList();
    }
    return hits.where((h) => h.sourceNames.contains(f)).toList();
  }

  Future<void> _deleteSingleHistory(String kw) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除搜索记录'),
        content: Text('将删除最近搜索中的「$kw」。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await AppDatabase.instance.deleteSearchHistoryItem(kw);
    if (!mounted) return;
    final nextHist = _history.where((e) => e != kw).toList();
    setState(() => _history = nextHist);
    if (_guessService != null) {
      final guesses = await _guessService!.getRecommendations(
        recentSearches: nextHist,
      );
      if (mounted) setState(() => _guessItems = guesses);
    }
    if (!mounted) return;
    AppSnackBar.show(context, '已删除「$kw」');
  }

  Future<void> _confirmClearHistory() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清空最近搜索'),
        content: const Text('将清除本机记录的全部搜索历史，且无法恢复。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await AppDatabase.instance.clearSearchHistory();
    if (!mounted) return;
    setState(() => _history = const []);
    if (_guessService != null) {
      final guesses = await _guessService!.getRecommendations(
        recentSearches: const [],
      );
      if (mounted) setState(() => _guessItems = guesses);
    }
  }

  @override
  void dispose() {
    _cancelToken?.cancel();
    _speedToken?.cancel();
    _suggestToken?.cancel();
    _suggestDebounce?.cancel();
    _focusDelayTimer?.cancel();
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

    return SwipeBackWrapper(
      child: Scaffold(
        resizeToAvoidBottomInset: true,
      appBar: AppBar(
        toolbarHeight: 54,
        titleSpacing: 0,
        title: Padding(
          padding: const EdgeInsets.only(right: 4),
          child: SizedBox(
            height: 40,
            child: TextField(
              controller: _controller,
              focusNode: _focusNode,
              textInputAction: TextInputAction.search,
              onSubmitted: _runSearch,
              onChanged: _onInputChanged,
              style: tt.bodyMedium,
              decoration: InputDecoration(
                hintText: '片名 / 拼音 / 导演 / 主演',
                prefixIcon: const Icon(Icons.search_rounded, size: 19),
                suffixIcon: _controller.text.isNotEmpty
                    ? IconButton(
                        visualDensity: VisualDensity.compact,
                        onPressed: _clearQuery,
                        icon: const Icon(Icons.close_rounded, size: 18),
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
        actions: [
          TextButton(
            onPressed: () => _runSearch(_controller.text),
            child: const Text('搜索'),
          ),
        ],
      ),
      body: ResponsiveCenter(
        maxWidth: 1040,
        child: Column(
          children: [
          if (_searchPending || (res != null && res.isSearching))
            Builder(
              builder: (_) {
                final remote = (res?.sourceStatuses ?? const <SourceSearchStatus>[])
                    .where((s) => s.sourceName != '本地')
                    .toList();
                final done = remote
                    .where((s) => s.state != SourceQueryState.searching)
                    .length;
                final total = remote.length;
                return LoadingProgressBar(
                  label: total > 0 ? '搜索片源 ($done/$total)' : '正在搜索',
                  progress: total > 0 ? done / total : null,
                  detail: hits.isNotEmpty ? '已找到 ${hits.length} 条' : null,
                );
              },
            )
          else if (_speedTesting)
            LoadingProgressBar(
              label: '测速排序',
              progress: _speedTotal > 0 ? _speedDone / _speedTotal : null,
              detail: _speedTotal > 0 ? '$_speedDone/$_speedTotal' : null,
            ),
          if (res != null && res.sourceStatuses.isNotEmpty)
            HorizontalSwipeExclusion(
              child: SizedBox(
                height: 40,
                child: ListView.separated(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 3,
                  ),
                  scrollDirection: Axis.horizontal,
                  physics: const ClampingScrollPhysics(),
                  itemCount: res.sourceStatuses.length + 1,
                  separatorBuilder: (_, _) => const SizedBox(width: 6),
                  itemBuilder: (_, idx) {
                    if (idx == 0) {
                      return _MiniChip(
                        label: '全部 ${res.hits.length}',
                        selected: _selectedSourceFilter == null,
                        onTap: () =>
                            setState(() => _selectedSourceFilter = null),
                      );
                    }
                    final st = res.sourceStatuses[idx - 1];
                    final label = switch (st.state) {
                      SourceQueryState.searching => '${st.sourceName} …',
                      SourceQueryState.done => '${st.sourceName} ${st.hitCount}',
                      SourceQueryState.error => '${st.sourceName} ×',
                    };
                    return _MiniChip(
                      label: label,
                      selected: _selectedSourceFilter == st.sourceName,
                      onTap: () => setState(() {
                        _selectedSourceFilter =
                            _selectedSourceFilter == st.sourceName
                                ? null
                                : st.sourceName;
                      }),
                    );
                  },
                ),
              ),
            ),
          if (res != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 2, 8, 2),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      res.resolvedQueries.isNotEmpty
                          ? '已联想 ${res.resolvedQueries.join(' / ')}  共 ${hits.length} 条'
                          : (res.isSearching
                              ? '搜索中 ${hits.length} 条'
                              : '共 ${hits.length} 条'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: tt.labelSmall?.copyWith(color: cs.onSurfaceVariant),
                    ),
                  ),
                  FilterChip(
                    visualDensity: VisualDensity.compact,
                    label: const Text('仅片库'),
                    selected: _localOnly,
                    onSelected: (v) {
                      setState(() => _localOnly = v);
                      if (_controller.text.trim().isNotEmpty) {
                        _runSearch(_controller.text);
                      }
                    },
                  ),
                  if (hits.isNotEmpty && !res.isSearching)
                    TextButton.icon(
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                      ),
                      onPressed: _speedTesting ? null : _runSpeedTest,
                      icon: const Icon(Icons.speed_rounded, size: 15),
                      label: Text(_speedTesting ? '测速中' : '测速排序'),
                    ),
                ],
              ),
            ),
            Expanded(
              child: _searchPending
                  ? const SkeletonVideoCardList(
                      count: 5,
                      padding: EdgeInsets.fromLTRB(12, 4, 12, 24),
                    )
                  : res != null
                      ? _buildResultsList(hits, res, cs)
                      : (_suggestions.isNotEmpty &&
                              _controller.text.trim().isNotEmpty)
                          ? _buildSuggestionsList(cs)
                          : _buildLandingView(context),
            ),
          ],
        ),
      ),
    ),
    );
  }

  Widget _buildSuggestionsList(ColorScheme cs) {
    return ListView.separated(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.symmetric(vertical: 4),
      itemCount: _suggestions.length,
      separatorBuilder: (_, _) => const Divider(height: 1, indent: 44),
      itemBuilder: (_, idx) {
        final s = _suggestions[idx];
        return ListTile(
          dense: true,
          visualDensity: VisualDensity.compact,
          leading: Icon(
            Icons.search_rounded,
            size: 18,
            color: cs.onSurfaceVariant,
          ),
          title: Text(s, maxLines: 1, overflow: TextOverflow.ellipsis),
          trailing: Icon(
            Icons.north_west_rounded,
            size: 15,
            color: cs.onSurfaceVariant,
          ),
          onTap: () => _runSearch(s),
        );
      },
    );
  }

  Widget _buildResultsList(
    List<SearchHit> hits,
    SearchProgressEvent res,
    ColorScheme cs,
  ) {
    if (hits.isEmpty) {
      if (res.isSearching) {
        return const SkeletonVideoCardList(
          count: 5,
          padding: EdgeInsets.fromLTRB(12, 4, 12, 24),
        );
      }
      return Center(
        child: Text(
          '未找到相关影片',
          style: TextStyle(color: cs.onSurfaceVariant),
        ),
      );
    }

    return ListView.separated(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
      itemCount: hits.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (_, idx) {
        final hit = hits[idx];
        final v = hit.video;
        final badges = <String>[
          for (final line in v.sources.take(4))
            line.hasSpeedResult
                ? '${line.sourceName} ${line.speedBadgeText}'
                : (hit.sourceLatencies[line.sourceName] != null
                    ? '${line.sourceName} ${hit.sourceLatencies[line.sourceName]}ms'
                    : line.sourceName),
        ];
        if (badges.isEmpty) badges.addAll(hit.sourceNames);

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
          trailing: hit.isInLibrary
              ? IconButton(
                  tooltip: '已在片库',
                  visualDensity: VisualDensity.compact,
                  onPressed: null,
                  icon: Icon(
                    Icons.library_add_check_rounded,
                    size: 19,
                    color: cs.primary,
                  ),
                )
              : IconButton(
                  tooltip: '加入片库',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => _addHitToLibrary(hit),
                  icon: const Icon(Icons.library_add_outlined, size: 19),
                ),
          onTap: () {
            final needFreshSources =
                _localOnly || res.isSearching || v.sources.isEmpty;
            Navigator.of(context)
                .push(
              SmoothPageRoute<void>(
                builder: (_) => VideoDetailPage.fromVideo(
                  video: v,
                  fetchFreshSources: needFreshSources,
                ),
              ),
            )
                .then((_) async {
              final keys = await AppDatabase.instance.getLibraryNormalizedKeys();
              if (!mounted || _result == null) return;
              setState(() {
                _result = SearchProgressEvent(
                  keyword: _result!.keyword,
                  hits: _result!.hits
                      .map(
                        (h) => h.copyWith(
                          isInLibrary: keys.contains(h.video.normalizedKey),
                        ),
                      )
                      .toList(),
                  sourceStatuses: _result!.sourceStatuses,
                  isSearching: _result!.isSearching,
                  resolvedQueries: _result!.resolvedQueries,
                );
              });
            });
          },
        );
      },
    );
  }

  /// 「最近搜索」用浅底无框胶囊；「实时热搜」用双列数字排行卡片，层次分明不混乱
  Widget _buildLandingView(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final hotItems = _hotSnapshot?.items ?? const <HotSearchItem>[];

    return ListView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 24),
      children: [
        if (_loadingHistory || _history.isNotEmpty) ...[
          Row(
            children: [
              Text(
                '最近搜索',
                style: tt.labelLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: cs.onSurfaceVariant,
                ),
              ),
              const Spacer(),
              if (!_loadingHistory && _history.isNotEmpty)
                InkWell(
                  borderRadius: BorderRadius.circular(6),
                  onTap: _confirmClearHistory,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 3,
                    ),
                    child: Text(
                      '清空',
                      style: tt.labelSmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          if (_loadingHistory)
            const SkeletonChipWrap()
          else
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: _history
                  .map(
                    (kw) => Material(
                      color: cs.surfaceContainerHigh,
                      borderRadius: BorderRadius.circular(14),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(14),
                        onTap: () => _runSearch(kw),
                        onLongPress: () => _deleteSingleHistory(kw),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 5,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.history_rounded,
                                size: 13,
                                color: cs.onSurfaceVariant,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                kw,
                                style: tt.bodySmall?.copyWith(
                                  color: cs.onSurface,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  )
                  .toList(),
            ),
          const SizedBox(height: 16),
        ],
        if (_loadingGuess || _refreshingGuess || _guessItems.isNotEmpty) ...[
          Row(
            children: [
              Text(
                '猜你想看',
                style: tt.labelLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: cs.onSurface,
                ),
              ),
              const Spacer(),
              InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: (_loadingGuess || _refreshingGuess)
                    ? null
                    : _refreshGuessYouLike,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 3,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.refresh_rounded,
                        size: 14,
                        color: (_loadingGuess || _refreshingGuess)
                            ? cs.onSurfaceVariant
                            : cs.primary,
                      ),
                      const SizedBox(width: 3),
                      Text(
                        '刷新',
                        style: tt.labelSmall?.copyWith(
                          color: (_loadingGuess || _refreshingGuess)
                              ? cs.onSurfaceVariant
                              : cs.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          if (_loadingGuess || _refreshingGuess)
            const SkeletonTwoColumnList(itemCount: 6)
          else
            GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 2,
                mainAxisExtent: 34,
                crossAxisSpacing: 10,
              ),
              itemCount: _guessItems.length,
              itemBuilder: (_, idx) {
                final g = _guessItems[idx];
                return InkWell(
                  borderRadius: BorderRadius.circular(6),
                  onTap: () => _runSearch(g.title),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 2),
                    child: Row(
                      children: [
                        Container(
                          width: 5,
                          height: 5,
                          decoration: BoxDecoration(
                            color: cs.primary.withValues(alpha: 0.7),
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 7),
                        Expanded(
                          child: Text(
                            g.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: tt.bodySmall?.copyWith(
                              color: cs.onSurface,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                        if (g.score.isNotEmpty) ...[
                          const SizedBox(width: 4),
                          Text(
                            g.score,
                            style: tt.labelSmall?.copyWith(
                              color: cs.onSurfaceVariant,
                              fontSize: 10.5,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                );
              },
            ),
          const SizedBox(height: 16),
        ],
        Row(
          children: [
            Text(
              '实时热搜',
              style: tt.labelLarge?.copyWith(
                fontWeight: FontWeight.w700,
                color: cs.onSurface,
              ),
            ),
            if (_hotSnapshot != null) ...[
              const SizedBox(width: 6),
              Text(
                _hotSnapshot!.updatedLabel,
                style: tt.labelSmall?.copyWith(color: cs.onSurfaceVariant),
              ),
            ],
          ],
        ),
        const SizedBox(height: 8),
        if (_loadingHot && hotItems.isEmpty)
          const SkeletonHotSearchCard(itemCount: 12)
        else if (hotItems.isNotEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 2,
                  mainAxisExtent: 36,
                  crossAxisSpacing: 8,
                ),
                itemCount: hotItems.length,
                itemBuilder: (_, idx) {
                  final item = hotItems[idx];
                  final isTop3 = item.rank <= 3;
                  return InkWell(
                    borderRadius: BorderRadius.circular(6),
                    onTap: () => _runSearch(item.title),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 18,
                            child: Text(
                              '${item.rank}',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: isTop3
                                    ? FontWeight.w800
                                    : FontWeight.w500,
                                color: isTop3
                                    ? cs.primary
                                    : cs.onSurfaceVariant,
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Text(
                              item.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: tt.bodySmall?.copyWith(
                                fontWeight: isTop3
                                    ? FontWeight.w600
                                    : FontWeight.w400,
                                color: cs.onSurface,
                              ),
                            ),
                          ),
                          if (item.badge.isNotEmpty) ...[
                            const SizedBox(width: 4),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                                vertical: 1,
                              ),
                              decoration: BoxDecoration(
                                color: item.badge == '热'
                                    ? cs.primary.withValues(alpha: 0.14)
                                    : cs.secondaryContainer,
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Text(
                                item.badge,
                                style: TextStyle(
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w700,
                                  color: item.badge == '热'
                                      ? cs.primary
                                      : cs.onSecondaryContainer,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
      ],
    );
  }
}

class _MiniChip extends StatelessWidget {
  const _MiniChip({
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
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          child: Center(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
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
