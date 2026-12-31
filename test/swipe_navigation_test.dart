import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:your_cinema/core/theme/app_theme.dart';
import 'package:your_cinema/data/charts/chart_catalog.dart';
import 'package:your_cinema/data/models/chart_models.dart';
import 'package:your_cinema/services/douban_chart_service.dart';
import 'package:your_cinema/ui/pages/chart_detail_page.dart';
import 'package:your_cinema/ui/pages/discover_page.dart';
import 'package:your_cinema/ui/widgets/skeleton.dart';
import 'package:your_cinema/ui/widgets/swipe_navigation.dart';

class _StubChartService extends DoubanChartService {
  @override
  Future<Map<String, List<ChartEntry>>> fetchGroupLive(
    ChartGroup group, {
    int? limit = 15,
    int concurrency = 4,
    CancelToken? cancelToken,
    void Function(String chartKey, List<ChartEntry> entries)? onChartLoaded,
    void Function(int done, int total)? onProgress,
  }) async {
    final defs = ChartCatalog.byGroup(group);
    final result = <String, List<ChartEntry>>{};
    for (var i = 0; i < defs.length; i++) {
      final def = defs[i];
      final list = _makeEntries(def.key, def.title, 6);
      result[def.key] = list;
      onChartLoaded?.call(def.key, list);
      onProgress?.call(i + 1, defs.length);
    }
    return result;
  }

  @override
  Future<List<ChartEntry>> loadChart(
    String chartKey, {
    int? limit,
    CancelToken? cancelToken,
    void Function(List<ChartEntry> entries)? onPartial,
  }) async {
    final def = ChartCatalog.byKey(chartKey);
    final list = _makeEntries(chartKey, def?.title ?? chartKey, 12);
    onPartial?.call(list);
    return list;
  }

  @override
  Future<List<ChartEntry>> refreshChart(
    ChartDefinition def, {
    int? limit,
    CancelToken? cancelToken,
    void Function(List<ChartEntry> entries)? onPartial,
  }) async {
    final list = _makeEntries(def.key, def.title, 12);
    onPartial?.call(list);
    return list;
  }

  static List<ChartEntry> _makeEntries(String key, String prefix, int count) {
    return List.generate(
      count,
      (i) => ChartEntry(
        chartKey: key,
        rank: i + 1,
        doubanId: '${key}_${i + 1}',
        title: '$prefix影片${i + 1}',
        score: '9.${9 - (i % 9)}',
        year: '2024',
        updatedAt: 1,
      ),
    );
  }
}

/// 模拟 HomeShell 三页（发现 3 Tab / 片库 5 Tab / 源站 1 页）的轻量测试宿主
class _MockShellHarness extends StatefulWidget {
  const _MockShellHarness({
    this.includeHorizontalRailInFirstTab = false,
  });

  final bool includeHorizontalRailInFirstTab;

  @override
  State<_MockShellHarness> createState() => _MockShellHarnessState();
}

class _MockShellHarnessState extends State<_MockShellHarness> {
  final PageController outerCtrl = PageController();
  late final TabSwipeCoordinator coordinator;
  int outerIndex = 0;

  @override
  void initState() {
    super.initState();
    coordinator = TabSwipeCoordinator(
      outerController: outerCtrl,
      outerPageCount: 3,
    );
  }

  void jumpOuter(int idx) {
    coordinator.clearPendingEdgeEntry(idx);
    setState(() => outerIndex = idx);
    outerCtrl.jumpToPage(idx);
  }

  @override
  void dispose() {
    coordinator.dispose();
    outerCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: TabSwipeHost(
        coordinator: coordinator,
        child: PageView(
          controller: outerCtrl,
          physics: const NeverScrollableScrollPhysics(
            parent: ClampingScrollPhysics(),
          ),
          onPageChanged: (i) => setState(() => outerIndex = i),
          children: [
            _MockInnerTabPage(
              outerPageIndex: 0,
              pageName: '发现',
              tabs: const ['榜单', '海外', '片单'],
              includeHorizontalRailInFirstTab:
                  widget.includeHorizontalRailInFirstTab,
            ),
            const _MockInnerTabPage(
              outerPageIndex: 1,
              pageName: '片库',
              tabs: ['已存', '追片', '想看', '历史', '下载'],
            ),
            const KeepAlivePage(
              child: ColoredBox(
                color: Colors.white,
                child: Center(child: Text('当前:源站')),
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          TextButton(onPressed: () => jumpOuter(0), child: const Text('导航发现')),
          TextButton(onPressed: () => jumpOuter(1), child: const Text('导航片库')),
          TextButton(onPressed: () => jumpOuter(2), child: const Text('导航源站')),
        ],
      ),
    );
  }
}

class _MockInnerTabPage extends StatefulWidget {
  const _MockInnerTabPage({
    required this.outerPageIndex,
    required this.pageName,
    required this.tabs,
    this.includeHorizontalRailInFirstTab = false,
  });

  final int outerPageIndex;
  final String pageName;
  final List<String> tabs;
  final bool includeHorizontalRailInFirstTab;

  @override
  State<_MockInnerTabPage> createState() => _MockInnerTabPageState();
}

class _MockInnerTabPageState extends State<_MockInnerTabPage>
    with AutomaticKeepAliveClientMixin {
  late PageController _innerCtrl;
  TabSwipeCoordinator? _coord;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _innerCtrl = PageController(initialPage: 0);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final coord = TabSwipeScope.maybeOf(context);
    if (coord != _coord) {
      _coord?.unregisterInnerPage(widget.outerPageIndex, _innerCtrl);
      _coord = coord;
      if (coord != null) {
        final fromRight = coord.consumePendingEdgeEntry(widget.outerPageIndex);
        if (fromRight != null) {
          final target = fromRight ? widget.tabs.length - 1 : 0;
          if (_innerCtrl.hasClients) {
            _innerCtrl.jumpToPage(target);
          } else {
            _innerCtrl.dispose();
            _innerCtrl = PageController(initialPage: target);
          }
        }
        coord.registerInnerPage(
          widget.outerPageIndex,
          InnerTabRegistration(
            controller: _innerCtrl,
            tabCount: widget.tabs.length,
            onJumpToTab: (target) {
              if (_innerCtrl.hasClients) {
                _innerCtrl.jumpToPage(target);
              }
            },
          ),
        );
      }
    }
  }

  @override
  void dispose() {
    _coord?.unregisterInnerPage(widget.outerPageIndex, _innerCtrl);
    _innerCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return PageView.builder(
      controller: _innerCtrl,
      physics: const NeverScrollableScrollPhysics(
        parent: ClampingScrollPhysics(),
      ),
      itemCount: widget.tabs.length,
      itemBuilder: (_, i) {
        final label = '当前:${widget.pageName}-${widget.tabs[i]}';
        if (i == 0 && widget.includeHorizontalRailInFirstTab) {
          return Column(
            children: [
              Expanded(
                child: ColoredBox(
                  key: const ValueKey('non_horizontal_area'),
                  color: Colors.white,
                  child: Center(child: Text(label)),
                ),
              ),
              HorizontalSwipeExclusion(
                child: SizedBox(
                  height: 44,
                  child: ListView.builder(
                    key: const ValueKey('short_rail'),
                    scrollDirection: Axis.horizontal,
                    physics: const ClampingScrollPhysics(),
                    itemCount: 2,
                    itemBuilder: (_, j) => SizedBox(
                      width: 80,
                      child: Center(child: Text('短项$j')),
                    ),
                  ),
                ),
              ),
              HorizontalSwipeExclusion(
                allowEdgePageSwitch: true,
                child: SizedBox(
                  height: 160,
                  child: ListView.builder(
                    key: const ValueKey('test_rail'),
                    scrollDirection: Axis.horizontal,
                    physics: const ClampingScrollPhysics(),
                    itemCount: 8,
                    itemBuilder: (_, j) => SizedBox(
                      width: 120,
                      child: Center(child: Text('海报$j')),
                    ),
                  ),
                ),
              ),
            ],
          );
        }
        return ColoredBox(
          color: Colors.white,
          child: Center(child: Text(label)),
        );
      },
    );
  }
}

Future<void> _swipeRightward(WidgetTester tester, Finder target) async {
  // 手指从右向左滑（向右翻页 / 切到右侧 Tab 或右侧页面）
  await tester.fling(target, const Offset(-260, 0), 1200);
  await tester.pumpAndSettle();
}

Future<void> _swipeLeftward(WidgetTester tester, Finder target) async {
  // 手指从左向右滑（向左翻页 / 切到左侧 Tab 或左侧页面 / 返回）
  await tester.fling(target, const Offset(260, 0), 1200);
  await tester.pumpAndSettle();
}

void main() {
  group('TabSwipeCoordinator 嵌套横滑顺序与非循环边界', () {
    testWidgets('依次横滑：先切页内 Tab，到边界顺势切相邻页，两端不循环', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(400, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: const _MockShellHarness(),
        ),
      );
      await tester.pumpAndSettle();

      final host = find.byType(TabSwipeHost);

      // 起点：发现-榜单，继续向左翻应保持不动（不循环）
      expect(find.text('当前:发现-榜单'), findsOneWidget);
      await _swipeLeftward(tester, host);
      expect(find.text('当前:发现-榜单'), findsOneWidget);

      // 完整正向序列：发现(榜单->海外->片单) -> 片库(已存->追片->想看->历史->下载) -> 源站
      const forwardSequence = [
        '当前:发现-海外',
        '当前:发现-片单',
        '当前:片库-已存',
        '当前:片库-追片',
        '当前:片库-想看',
        '当前:片库-历史',
        '当前:片库-下载',
        '当前:源站',
      ];
      for (final expected in forwardSequence) {
        await _swipeRightward(tester, host);
        expect(find.text(expected), findsOneWidget);
      }

      // 最右端：源站继续向右翻应保持不动（不循环）
      await _swipeRightward(tester, host);
      expect(find.text('当前:源站'), findsOneWidget);

      // 完整反向序列：源站 -> 片库(下载->历史->想看->追片->已存) -> 发现(片单->海外->榜单)
      const backwardSequence = [
        '当前:片库-下载',
        '当前:片库-历史',
        '当前:片库-想看',
        '当前:片库-追片',
        '当前:片库-已存',
        '当前:发现-片单',
        '当前:发现-海外',
        '当前:发现-榜单',
      ];
      for (final expected in backwardSequence) {
        await _swipeLeftward(tester, host);
        expect(find.text(expected), findsOneWidget);
      }

      // 回到最左端再次向左翻仍不循环
      await _swipeLeftward(tester, host);
      expect(find.text('当前:发现-榜单'), findsOneWidget);
    });

    testWidgets('冷启动直跳源站后向左滑入片库，首次挂载即精准落在最右侧「下载」', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(400, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: const _MockShellHarness(),
        ),
      );
      await tester.pumpAndSettle();

      // 直接点底部导航切到「源站」，此时「片库」从未挂载过
      await tester.tap(find.text('导航源站'));
      await tester.pumpAndSettle();
      expect(find.text('当前:源站'), findsOneWidget);

      final host = find.byType(TabSwipeHost);
      await _swipeLeftward(tester, host);
      expect(find.text('当前:片库-下载'), findsOneWidget);

      await _swipeLeftward(tester, host);
      expect(find.text('当前:片库-历史'), findsOneWidget);
    });

    testWidgets('外层切页中途反向取消时，停在原页不会越界误切反方向主页面', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(400, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: const _MockShellHarness(),
        ),
      );
      await tester.pumpAndSettle();

      // 进入「源站」后左滑进入「片库-下载」
      await tester.tap(find.text('导航源站'));
      await tester.pumpAndSettle();
      final host = find.byType(TabSwipeHost);
      await _swipeLeftward(tester, host);
      expect(find.text('当前:片库-下载'), findsOneWidget);

      // 开始从「片库-下载」向右翻（向「源站」窥探 120px），不松手反推 260px 取消
      final center = tester.getCenter(host);
      final gesture = await tester.startGesture(center);
      await gesture.moveBy(const Offset(-24, 0));
      await tester.pump();
      await gesture.moveBy(const Offset(-100, 0));
      await tester.pump();
      await gesture.moveBy(const Offset(130, 0));
      await tester.pump();
      await gesture.moveBy(const Offset(130, 0));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();

      // 应稳稳停在「片库-下载」，绝不能误滑入「发现」
      expect(find.text('当前:片库-下载'), findsOneWidget);
    });

    testWidgets('切页返回列表失焦后滑横向列表及触控板双指仍不冲突；滑到最右/最左再滑可顺势切页', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(400, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: const _MockShellHarness(includeHorizontalRailInFirstTab: true),
        ),
      );
      await tester.pumpAndSettle();

      // 先切到「片库」再切回「发现-榜单」，模拟页面切换导致横向列表失焦
      await tester.tap(find.text('导航片库'));
      await tester.pumpAndSettle();
      expect(find.text('当前:片库-已存'), findsOneWidget);

      await tester.tap(find.text('导航发现'));
      await tester.pumpAndSettle();
      expect(find.text('当前:发现-榜单'), findsOneWidget);

      final rail = find.byKey(const ValueKey('test_rail'));
      final shortRail = find.byKey(const ValueKey('short_rail'));
      final nonHorizontal = find.byKey(const ValueKey('non_horizontal_area'));

      // 1. 切页回来后在可滚海报轨上左拖：仅滚动海报，绝不误切到「海外」
      await tester.drag(rail, const Offset(-180, 0));
      await tester.pumpAndSettle();
      expect(find.text('当前:发现-榜单'), findsOneWidget);

      final railScrollable = tester.state<ScrollableState>(
        find.descendant(of: rail, matching: find.byType(Scrollable)),
      );
      expect(railScrollable.position.pixels, greaterThan(100));

      // 2. 桌面触控板双指滑动（PointerPanZoom）在海报轨中间也不会误切页
      await tester.trackpadFling(rail, const Offset(-120, 0), 600);
      await tester.pumpAndSettle();
      expect(find.text('当前:发现-榜单'), findsOneWidget);

      // 3. 单次手势从列表中间一路滑到最右端撞边，只停在最右侧不意外切页
      railScrollable.position.jumpTo(railScrollable.position.maxScrollExtent - 80);
      await tester.pump();
      await tester.drag(rail, const Offset(-220, 0));
      await tester.pumpAndSettle();
      expect(find.text('当前:发现-榜单'), findsOneWidget);
      expect(
        railScrollable.position.pixels,
        closeTo(railScrollable.position.maxScrollExtent, 1.0),
      );

      // 4. 在内容未溢出的短横向列表（maxScrollExtent == 0）上左右滑仍绝不误切 Tab
      await _swipeRightward(tester, shortRail);
      expect(find.text('当前:发现-榜单'), findsOneWidget);
      await _swipeLeftward(tester, shortRail);
      expect(find.text('当前:发现-榜单'), findsOneWidget);

      // 5. 列表已停在最右侧后，再次发起向左滑（向右翻），顺势切到「海外」
      await _swipeRightward(tester, rail);
      expect(find.text('当前:发现-海外'), findsOneWidget);

      // 6. 在非横向区域向左翻正常回到「榜单」
      await _swipeLeftward(tester, find.byType(TabSwipeHost));
      expect(find.text('当前:发现-榜单'), findsOneWidget);

      // 7. 切到「发现-海外」后把榜单页海报轨复位到最左端，再切回「发现-榜单」验证非横向区域切换
      await _swipeRightward(tester, nonHorizontal);
      expect(find.text('当前:发现-海外'), findsOneWidget);
    });
  });

  group('页面1（发现-片单）与页面2（榜单详情）真实交互验证', () {
    testWidgets('页面1：发现->片单选中「情侣必看」后向右滑直接进入片库', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(400, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final outerCtrl = PageController();
      final coordinator = TabSwipeCoordinator(
        outerController: outerCtrl,
        outerPageCount: 2,
      );
      addTearDown(() {
        coordinator.dispose();
        outerCtrl.dispose();
      });

      await tester.pumpWidget(
        Provider<DoubanChartService>.value(
          value: _StubChartService(),
          child: MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: TabSwipeHost(
                coordinator: coordinator,
                child: PageView(
                  controller: outerCtrl,
                  physics: const NeverScrollableScrollPhysics(
                    parent: ClampingScrollPhysics(),
                  ),
                  children: [
                    DiscoverPage(onJumpSearch: () {}),
                    const Center(child: Text('模拟片库主页')),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 切到「片单」并选中「情侣必看」（对应截图页面1）
      await tester.tap(find.text('片单'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('情侣必看').first);
      await tester.pumpAndSettle();
      expect(find.text('情侣必看 12'), findsOneWidget);

      // 在顶部的横向风格片单条上左右滑，只滚动标签条，不误触切 Tab 或跳片库
      await _swipeRightward(tester, find.text('情侣必看').first);
      expect(find.text('情侣必看 12'), findsOneWidget);
      expect(find.text('模拟片库主页'), findsNothing);

      // 点击「列表模式」进入页面2，确认已加载数据直接承接渲染无闪烁，且可左滑返回页面1
      await tester.tap(find.text('列表模式'));
      await tester.pumpAndSettle();
      expect(find.text('情侣必看 (12)'), findsOneWidget);
      await _swipeLeftward(tester, find.byType(ChartDetailPage));
      expect(find.text('情侣必看 12'), findsOneWidget);

      // 在页面1的海报网格区域向右翻（手指左滑），应直接进入片库而非切风格标签
      await _swipeRightward(tester, find.byType(CustomScrollView));
      expect(find.text('模拟片库主页'), findsOneWidget);
    });

    testWidgets('页面2：榜单详情向右滑切换同组分类，向左滑依次返回并在最左分类弹出页面', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(400, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final styles = ChartCatalog.byGroup(ChartGroup.styles);
      final firstDef = styles.first; // 情侣必看
      final secondDef = styles[1]; // 亲子必看
      final thirdDef = styles[2]; // 个人成长

      await tester.pumpWidget(
        Provider<DoubanChartService>.value(
          value: _StubChartService(),
          child: MaterialApp(
            theme: AppTheme.light(),
            home: Builder(
              builder: (ctx) => Scaffold(
                body: Center(
                  child: FilledButton(
                    onPressed: () {
                      Navigator.of(ctx).push(
                        SmoothPageRoute<void>(
                          builder: (_) => ChartDetailPage(definition: firstDef),
                        ),
                      );
                    },
                    child: const Text('打开榜单详情'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('打开榜单详情'));
      await tester.pumpAndSettle();
      expect(find.text('${firstDef.title} (12)'), findsOneWidget);

      // 在顶部横向分类条上左右滑动，只滚分类条，不触发切分类或返回
      final pillBar = find.byType(HorizontalSwipeExclusion).first;
      await _swipeRightward(tester, pillBar);
      expect(find.text('${firstDef.title} (12)'), findsOneWidget);
      await _swipeLeftward(tester, pillBar);
      expect(find.text('${firstDef.title} (12)'), findsOneWidget);

      // 向右滑切换分类：情侣必看 -> 亲子必看 -> 个人成长
      final pager = find.byType(PageView);
      await _swipeRightward(tester, pager);
      expect(find.text('${secondDef.title} (12)'), findsOneWidget);

      await _swipeRightward(tester, pager);
      expect(find.text('${thirdDef.title} (12)'), findsOneWidget);

      // 向左滑依次切回：个人成长 -> 亲子必看 -> 情侣必看
      await _swipeLeftward(tester, pager);
      expect(find.text('${secondDef.title} (12)'), findsOneWidget);

      await _swipeLeftward(tester, pager);
      expect(find.text('${firstDef.title} (12)'), findsOneWidget);

      // 已在最左分类「情侣必看」，继续向左滑直接跟手返回上一页
      await _swipeLeftward(tester, pager);
      expect(find.text('打开榜单详情'), findsOneWidget);
    });

    testWidgets('页面2：在最右侧分类继续向右滑不会循环跳转', (tester) async {
      await tester.binding.setSurfaceSize(const Size(400, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final styles = ChartCatalog.byGroup(ChartGroup.styles);
      final lastDef = styles.last;

      await tester.pumpWidget(
        Provider<DoubanChartService>.value(
          value: _StubChartService(),
          child: MaterialApp(
            theme: AppTheme.light(),
            home: ChartDetailPage(definition: lastDef),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('${lastDef.title} (12)'), findsOneWidget);

      await _swipeRightward(tester, find.byType(PageView));
      expect(find.text('${lastDef.title} (12)'), findsOneWidget);
    });
  });

  group('SmoothPageRoute 交互返回与骨架屏零重建动画', () {
    testWidgets('SwipeBackWrapper 支持跟手右滑返回及未过阈值回弹', (tester) async {
      await tester.binding.setSurfaceSize(const Size(400, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Builder(
            builder: (ctx) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () {
                    Navigator.of(ctx).push(
                      SmoothPageRoute<void>(
                        builder: (_) => SwipeBackWrapper(
                          child: Scaffold(
                            body: Column(
                              children: [
                                HorizontalSwipeExclusion(
                                  child: SizedBox(
                                    height: 44,
                                    child: ListView(
                                      key: const ValueKey('detail_chips'),
                                      scrollDirection: Axis.horizontal,
                                      children: const [
                                        SizedBox(
                                          width: 100,
                                          child: Center(child: Text('线路1')),
                                        ),
                                        SizedBox(
                                          width: 100,
                                          child: Center(child: Text('线路2')),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                                const Expanded(
                                  child: Center(child: Text('二级详情内容')),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                  child: const Text('进入二级页'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('进入二级页'));
      await tester.pumpAndSettle();
      expect(find.text('二级详情内容'), findsOneWidget);

      // 在横向线路条上向右滑动：绝不误触右滑返回
      await _swipeLeftward(tester, find.byKey(const ValueKey('detail_chips')));
      expect(find.text('二级详情内容'), findsOneWidget);

      // 小幅慢拖后松手：回弹保留在二级页
      final g = await tester.startGesture(const Offset(200, 400));
      await g.moveBy(const Offset(60, 0));
      await tester.pump();
      await g.up();
      await tester.pumpAndSettle();
      expect(find.text('二级详情内容'), findsOneWidget);

      // 明显向右滑出：顺利弹出回到上一页
      await _swipeLeftward(tester, find.text('二级详情内容'));
      expect(find.text('进入二级页'), findsOneWidget);
    });

    testWidgets('SkeletonScope 使用独立 GPU FadeTransition + RepaintBoundary', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(
            body: SkeletonScope(
              child: SkeletonBox(width: 120, height: 24),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 250));

      expect(
        find.descendant(
          of: find.byType(SkeletonScope),
          matching: find.byType(FadeTransition),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(SkeletonScope),
          matching: find.byType(RepaintBoundary),
        ),
        findsWidgets,
      );
    });
  });
}
