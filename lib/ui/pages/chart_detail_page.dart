import 'package:dio/dio.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/ui/responsive.dart';
import '../../data/charts/chart_catalog.dart';
import '../../data/models/chart_models.dart';
import '../../services/douban_chart_service.dart';
import '../widgets/loading_progress_bar.dart';
import '../widgets/skeleton.dart';
import '../widgets/swipe_navigation.dart';
import '../widgets/video_meta_card.dart';
import 'video_detail_page.dart';

class ChartDetailPage extends StatefulWidget {
  const ChartDetailPage({
    super.key,
    required this.definition,
    this.initialEntries,
  });

  final ChartDefinition definition;
  final List<ChartEntry>? initialEntries;

  @override
  State<ChartDetailPage> createState() => _ChartDetailPageState();
}

class _ChartCategoryState {
  List<ChartEntry> entries = const [];
  bool loading = false;
  bool refreshing = false;
  bool loaded = false;
  CancelToken? token;
}

enum _ChartDragMode { none, page, pop }

class _ChartDetailPageState extends State<ChartDetailPage> {
  late ChartDefinition _currentDef;
  late List<ChartDefinition> _siblings;
  late int _currentIndex;
  late PageController _pageController;

  final Map<String, _ChartCategoryState> _states = {};
  final Map<String, GlobalKey> _pillKeys = {};
  final ScrollController _pillScrollCtrl = ScrollController();
  final TextEditingController _filterCtrl = TextEditingController();
  String _filter = '';

  _ChartDragMode _dragMode = _ChartDragMode.none;
  Drag? _pageDrag;
  InteractivePopHandle? _popHandle;
  DragStartDetails? _pendingStart;

  _ChartCategoryState _stateFor(String key) =>
      _states.putIfAbsent(key, _ChartCategoryState.new);

  GlobalKey _pillKeyFor(String key) => _pillKeys.putIfAbsent(key, GlobalKey.new);

  @override
  void initState() {
    super.initState();
    _currentDef = widget.definition;
    _siblings = ChartCatalog.byGroup(_currentDef.group);
    final idx = _siblings.indexWhere((d) => d.key == _currentDef.key);
    _currentIndex = idx >= 0 ? idx : 0;
    _pageController = PageController(initialPage: _currentIndex);

    final preloaded = widget.initialEntries;
    if (preloaded != null && preloaded.isNotEmpty) {
      final st = _stateFor(_currentDef.key);
      st.entries = preloaded;
      st.loaded = true;
      st.loading = false;
    } else {
      _ensureLoaded(_currentDef);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollActivePillIntoView(animate: false);
    });
  }

  Future<void> _ensureLoaded(ChartDefinition def) async {
    final st = _stateFor(def.key);
    if (st.loaded || st.loading) return;
    await _loadCategory(def);
  }

  Future<void> _loadCategory(
    ChartDefinition def, {
    bool isRefresh = false,
  }) async {
    final st = _stateFor(def.key);
    st.token?.cancel();
    final token = CancelToken();
    st.token = token;

    if (mounted) {
      setState(() {
        if (isRefresh) {
          st.refreshing = true;
        } else {
          st.loading = st.entries.isEmpty;
        }
      });
    }

    final svc = context.read<DoubanChartService>();
    final data = isRefresh
        ? await svc.refreshChart(
            def,
            cancelToken: token,
            onPartial: (partial) {
              if (!mounted || token.isCancelled) return;
              setState(() {
                st.entries = partial;
                st.loading = false;
              });
            },
          )
        : await svc.loadChart(
            def.key,
            cancelToken: token,
            onPartial: (partial) {
              if (!mounted || token.isCancelled) return;
              setState(() {
                st.entries = partial;
                st.loading = false;
              });
            },
          );

    if (!mounted || token.isCancelled) return;
    setState(() {
      if (data.isNotEmpty || !isRefresh) {
        st.entries = data;
      }
      st.loading = false;
      st.refreshing = false;
      st.loaded = true;
    });
  }

  void _scrollActivePillIntoView({bool animate = true}) {
    if (!mounted) return;
    final ctx = _pillKeys[_currentDef.key]?.currentContext;
    if (ctx == null) return;
    Scrollable.ensureVisible(
      ctx,
      alignment: 0.3,
      duration: animate ? const Duration(milliseconds: 210) : Duration.zero,
      curve: Curves.fastEaseInToSlowEaseOut,
    );
  }

  void _switchCategory(ChartDefinition next, {bool fromSheet = false}) {
    if (next.key == _currentDef.key) return;
    final sameGroup = next.group == _currentDef.group;

    if (sameGroup) {
      final targetIdx = _siblings.indexWhere((d) => d.key == next.key);
      if (targetIdx < 0) return;
      final prevIdx = _currentIndex;
      setState(() {
        _currentDef = next;
        _currentIndex = targetIdx;
        _filter = '';
        _filterCtrl.clear();
      });
      if (_pageController.hasClients) {
        if (!fromSheet && (targetIdx - prevIdx).abs() == 1) {
          _pageController.animateToPage(
            targetIdx,
            duration: const Duration(milliseconds: 220),
            curve: Curves.fastEaseInToSlowEaseOut,
          );
        } else {
          _pageController.jumpToPage(targetIdx);
        }
      }
    } else {
      final newSiblings = ChartCatalog.byGroup(next.group);
      final targetIdx = newSiblings
          .indexWhere((d) => d.key == next.key)
          .clamp(0, newSiblings.length - 1);
      final oldCtrl = _pageController;
      _pageController = PageController(initialPage: targetIdx);
      oldCtrl.dispose();
      setState(() {
        _currentDef = next;
        _siblings = newSiblings;
        _currentIndex = targetIdx;
        _filter = '';
        _filterCtrl.clear();
      });
    }

    _ensureLoaded(next);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollActivePillIntoView(animate: sameGroup);
    });
  }

  void _onPageChanged(int idx) {
    if (idx < 0 || idx >= _siblings.length) return;
    final next = _siblings[idx];
    if (next.key != _currentDef.key) {
      setState(() {
        _currentDef = next;
        _currentIndex = idx;
      });
      _ensureLoaded(next);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _scrollActivePillIntoView(animate: true);
      });
    }
  }

  Future<void> _refreshCurrent() async {
    final st = _stateFor(_currentDef.key);
    if (st.refreshing) return;
    await _loadCategory(_currentDef, isRefresh: true);
  }

  // ---- 分类横滑 + 最左侧顺势跟手返回 ----

  void _snapPageIfNearlySettled() {
    if (!_pageController.hasClients) return;
    final pos = _pageController.position;
    if (!pos.hasPixels || !pos.hasViewportDimension || pos.viewportDimension <= 0) {
      return;
    }
    final viewport = pos.viewportDimension;
    final nearest =
        (pos.pixels / viewport).round().clamp(0, _siblings.length - 1);
    final targetPixels = nearest * viewport;
    final diff = (pos.pixels - targetPixels).abs();
    if (diff > 0.5 && diff <= viewport * 0.18) {
      _pageController.jumpTo(targetPixels);
    }
  }

  bool _isPageMidTransition() {
    if (!_pageController.hasClients) return false;
    final pos = _pageController.position;
    if (!pos.hasPixels || !pos.hasViewportDimension || pos.viewportDimension <= 0) {
      return false;
    }
    final viewport = pos.viewportDimension;
    final nearest = (pos.pixels / viewport).round() * viewport;
    return (pos.pixels - nearest).abs() > 1.0;
  }

  DragStartDetails _startFromUpdate(DragUpdateDetails update) {
    return _pendingStart ??
        DragStartDetails(
          globalPosition: update.globalPosition,
          localPosition: update.localPosition,
          sourceTimeStamp: update.sourceTimeStamp,
        );
  }

  void _onPageDragCanceled() {
    _pageDrag = null;
    if (_dragMode == _ChartDragMode.page) {
      _dragMode = _ChartDragMode.none;
    }
  }

  void _handleDragStart(DragStartDetails details) {
    if (_pageDrag != null) {
      _pageDrag!.end(DragEndDetails(primaryVelocity: 0));
      _pageDrag = null;
    }
    _popHandle?.cancel();
    _popHandle = null;
    _dragMode = _ChartDragMode.none;
    _pendingStart = details;

    if (!_pageController.hasClients) return;
    _snapPageIfNearlySettled();
    if (_isPageMidTransition()) {
      _dragMode = _ChartDragMode.page;
      _pageDrag = _pageController.position.drag(details, _onPageDragCanceled);
    }
  }

  void _handleDragUpdate(DragUpdateDetails details) {
    final delta = details.primaryDelta ?? 0.0;
    if (delta == 0.0) return;
    final viewportWidth = MediaQuery.sizeOf(context).width;

    if (_dragMode == _ChartDragMode.none) {
      final hasPage = _pageController.hasClients &&
          _pageController.position.hasPixels &&
          _pageController.position.hasViewportDimension;
      final pos = hasPage ? _pageController.position : null;

      if (delta < 0) {
        // 向右翻（手指左滑）：切换右侧分类；到最右侧停止不循环
        if (pos != null && pos.pixels < pos.maxScrollExtent - 0.5) {
          _dragMode = _ChartDragMode.page;
          _pageDrag = pos.drag(_startFromUpdate(details), _onPageDragCanceled);
        } else {
          return;
        }
      } else {
        // 向左翻（手指右滑）：优先切回左侧分类；已在最左侧则直接跟手返回上一页
        if (pos != null && pos.pixels > pos.minScrollExtent + 0.5) {
          _dragMode = _ChartDragMode.page;
          _pageDrag = pos.drag(_startFromUpdate(details), _onPageDragCanceled);
        } else {
          final handle = SmoothPageRoute.startInteractivePop(context);
          if (handle == null) return;
          _popHandle = handle;
          _dragMode = _ChartDragMode.pop;
        }
      }
    }

    if (_dragMode == _ChartDragMode.pop) {
      _popHandle?.update(delta, viewportWidth);
      return;
    }

    if (_dragMode == _ChartDragMode.page) {
      if (delta > 0 &&
          _pageController.hasClients &&
          _pageController.position.pixels <=
              _pageController.position.minScrollExtent + 0.5) {
        // 单次拖滑已推到最左分类时顺势衔接跟手返回
        _pageDrag?.end(DragEndDetails(primaryVelocity: 0));
        _pageDrag = null;
        final handle = SmoothPageRoute.startInteractivePop(context);
        if (handle != null) {
          _popHandle = handle;
          _dragMode = _ChartDragMode.pop;
          _popHandle!.update(delta, viewportWidth);
          return;
        }
      }
      _pageDrag?.update(details);
    }
  }

  void _handleDragEnd(DragEndDetails details) {
    final mode = _dragMode;
    final pageDrag = _pageDrag;
    final popHandle = _popHandle;
    _dragMode = _ChartDragMode.none;
    _pageDrag = null;
    _popHandle = null;
    _pendingStart = null;

    if (mode == _ChartDragMode.pop) {
      popHandle?.end(
        details.primaryVelocity ?? 0.0,
        MediaQuery.sizeOf(context).width,
      );
    } else if (mode == _ChartDragMode.page) {
      pageDrag?.end(details);
    }
  }

  void _handleDragCancel() {
    final pageDrag = _pageDrag;
    final popHandle = _popHandle;
    _dragMode = _ChartDragMode.none;
    _pageDrag = null;
    _popHandle = null;
    _pendingStart = null;
    pageDrag?.cancel();
    popHandle?.cancel();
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
                          _switchCategory(def, fromSheet: true);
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
                              color: selected ? cs.onPrimary : cs.onSurface,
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

  List<ChartEntry> _filteredEntries(List<ChartEntry> entries) {
    final q = _filter.trim().toLowerCase();
    if (q.isEmpty) return entries;
    return entries.where((e) {
      return e.title.toLowerCase().contains(q) ||
          e.director.toLowerCase().contains(q) ||
          e.actors.toLowerCase().contains(q) ||
          e.region.toLowerCase().contains(q) ||
          e.genres.toLowerCase().contains(q);
    }).toList();
  }

  @override
  void dispose() {
    _popHandle?.disposeSafely();
    _popHandle = null;
    _pageDrag?.cancel();
    _pageDrag = null;
    for (final st in _states.values) {
      st.token?.cancel();
    }
    _pageController.dispose();
    _pillScrollCtrl.dispose();
    _filterCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final currentState = _stateFor(_currentDef.key);
    final currentFilteredCount = _filteredEntries(currentState.entries).length;
    final dragDevices = ScrollConfiguration.of(context).dragDevices;

    return RawGestureDetector(
      behavior: HitTestBehavior.translucent,
      gestures: <Type, GestureRecognizerFactory>{
        GuardedHorizontalDragGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<
                GuardedHorizontalDragGestureRecognizer>(
          () => GuardedHorizontalDragGestureRecognizer(
            supportedDevices: dragDevices,
          ),
          (GuardedHorizontalDragGestureRecognizer instance) {
            instance
              ..supportedDevices = dragDevices
              ..onStart = _handleDragStart
              ..onUpdate = _handleDragUpdate
              ..onEnd = _handleDragEnd
              ..onCancel = _handleDragCancel;
          },
        ),
      },
      child: Scaffold(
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
                      '${_currentDef.title} ($currentFilteredCount)',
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
            if (_currentDef.supportsLiveFetch)
              IconButton(
                tooltip: '刷新',
                onPressed: currentState.refreshing ? null : _refreshCurrent,
                icon: currentState.refreshing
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
              // 页内同组分类条，随左右滑动自动滚动居中选中项（横向列表区禁止触发切页）
              RepaintBoundary(
                child: HorizontalSwipeExclusion(
                  child: SizedBox(
                    height: 36,
                    child: ListView.separated(
                    controller: _pillScrollCtrl,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 3,
                    ),
                    scrollDirection: Axis.horizontal,
                    physics: const ClampingScrollPhysics(),
                    itemCount: _siblings.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 6),
                    itemBuilder: (_, idx) {
                      final def = _siblings[idx];
                      final selected = def.key == _currentDef.key;
                      return KeyedSubtree(
                        key: _pillKeyFor(def.key),
                        child: Material(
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
                        ),
                      );
                    },
                  ),
                ),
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
                child: PageView.builder(
                  key: ValueKey(_currentDef.group),
                  controller: _pageController,
                  physics: const NeverScrollableScrollPhysics(
                    parent: ClampingScrollPhysics(),
                  ),
                  itemCount: _siblings.length,
                  onPageChanged: _onPageChanged,
                  itemBuilder: (_, idx) {
                    final def = _siblings[idx];
                    return KeepAlivePage(
                      key: ValueKey(def.key),
                      child: _buildCategoryPage(def, cs),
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

  Widget _buildCategoryPage(ChartDefinition def, ColorScheme cs) {
    final st = _stateFor(def.key);
    final items = _filteredEntries(st.entries);

    return Column(
      children: [
        if (st.refreshing || st.loading)
          LoadingProgressBar(
            label: st.refreshing ? '刷新榜单' : '加载榜单',
          ),
        Expanded(
          child: (st.loading || (!st.loaded && st.entries.isEmpty))
              ? const SkeletonVideoCardList(count: 6)
              : items.isEmpty
                  ? Center(
                      child: Text(
                        '暂无匹配影片',
                        style: TextStyle(color: cs.onSurfaceVariant),
                      ),
                    )
                  : RefreshIndicator(
                      onRefresh: () => _loadCategory(def, isRefresh: true),
                      child: ListView.separated(
                        keyboardDismissBehavior:
                            ScrollViewKeyboardDismissBehavior.onDrag,
                        scrollCacheExtent: const ScrollCacheExtent.pixels(600),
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
                                SmoothPageRoute<void>(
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
    );
  }
}
