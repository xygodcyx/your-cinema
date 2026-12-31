import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:your_cinema/data/models/video_models.dart';
import 'package:your_cinema/ui/widgets/episode_picker_section.dart';

List<EpisodeItem> _buildEpisodes(int count) {
  return List.generate(
    count,
    (i) => EpisodeItem(
      title: '第${i + 1}集',
      url: 'https://cdn.example/${i + 1}.m3u8',
      index: i,
    ),
  );
}

Widget _buildHostPage({
  required ScrollController outerController,
  required List<EpisodeItem> episodes,
  int? activeIndex,
  bool initialDescending = false,
  ValueChanged<bool>? onDescendingChanged,
}) {
  return MaterialApp(
    home: Scaffold(
      body: SizedBox(
        width: 400,
        height: 700,
        child: ListView(
          controller: outerController,
          padding: const EdgeInsets.all(16),
          children: [
            const SizedBox(
              height: 180,
              child: ColoredBox(
                color: Colors.black12,
                child: Center(child: Text('顶部信息区')),
              ),
            ),
            const SizedBox(height: 16),
            EpisodePickerSection(
              episodes: episodes,
              activeIndex: activeIndex,
              initialDescending: initialDescending,
              onDescendingChanged: onDescendingChanged,
              onSelectEpisode: (_) {},
            ),
            const SizedBox(height: 20),
            const SizedBox(
              height: 800,
              child: ColoredBox(
                color: Colors.black12,
                child: Align(
                  alignment: Alignment.topCenter,
                  child: Padding(
                    padding: EdgeInsets.all(16),
                    child: Text('底部简介与评论区'),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

void main() {
  group('EpisodePickerSection nested scroll chaining', () {
    testWidgets('网格模式单次上滑滑到底后停住，再次上滑才滚动父页面', (
      tester,
    ) async {
      final outerController = ScrollController();
      addTearDown(outerController.dispose);

      await tester.pumpWidget(
        _buildHostPage(
          outerController: outerController,
          episodes: _buildEpisodes(60),
        ),
      );
      await tester.pumpAndSettle();

      final gridFinder = find.byKey(const ValueKey('episode_picker_grid'));
      expect(gridFinder, findsOneWidget);
      final gridScrollable = tester.state<ScrollableState>(
        find.descendant(of: gridFinder, matching: find.byType(Scrollable)),
      );
      expect(gridScrollable.position.maxScrollExtent, greaterThan(100));
      expect(outerController.offset, 0.0);

      // 单次拖拽只滚动集数列表，到达底部后停住，不把剩余滑动带给父页面
      final center = tester.getCenter(gridFinder);
      final gesture = await tester.startGesture(center);
      for (var i = 0; i < 14; i++) {
        await gesture.moveBy(const Offset(0, -40));
        await tester.pump();
      }
      await gesture.up();
      await tester.pumpAndSettle();

      expect(
        gridScrollable.position.pixels,
        closeTo(gridScrollable.position.maxScrollExtent, 1.0),
      );
      expect(outerController.offset, closeTo(0.0, 0.1));

      // 已在集数底部时，用户再次上滑才带动父页面继续向下
      await tester.drag(gridFinder, const Offset(0, -140));
      await tester.pumpAndSettle();
      expect(outerController.offset, greaterThan(50));
    });

    testWidgets('集数列表滑回顶部后，继续下滑顺势向上滚动父页面', (tester) async {
      final outerController = ScrollController();
      addTearDown(outerController.dispose);

      await tester.pumpWidget(
        _buildHostPage(
          outerController: outerController,
          episodes: _buildEpisodes(60),
        ),
      );
      await tester.pumpAndSettle();

      // 先将父页面滚动到中段，确保集数区域依然可见
      outerController.jumpTo(160);
      await tester.pumpAndSettle();

      final gridFinder = find.byKey(const ValueKey('episode_picker_grid'));
      final gridScrollable = tester.state<ScrollableState>(
        find.descendant(of: gridFinder, matching: find.byType(Scrollable)),
      );
      expect(gridScrollable.position.pixels, 0.0);

      await tester.drag(gridFinder, const Offset(0, 120));
      await tester.pumpAndSettle();

      expect(gridScrollable.position.pixels, 0.0);
      expect(outerController.offset, lessThan(80));
    });

    testWidgets('在集数列表底部附近快速轻扫（fling）时，惯性止于列表底部不传给父页面', (
      tester,
    ) async {
      final outerController = ScrollController();
      addTearDown(outerController.dispose);

      await tester.pumpWidget(
        _buildHostPage(
          outerController: outerController,
          episodes: _buildEpisodes(60),
        ),
      );
      await tester.pumpAndSettle();

      final gridFinder = find.byKey(const ValueKey('episode_picker_grid'));
      final gridScrollable = tester.state<ScrollableState>(
        find.descendant(of: gridFinder, matching: find.byType(Scrollable)),
      );
      // 距离集数列表底部 120px，上滑 80px 后抬手（抬手时仍在列表内部，尚未到底），
      // 惯性滑到底后直接停住，不把动量传递给父页面
      gridScrollable.position.jumpTo(
        gridScrollable.position.maxScrollExtent - 120,
      );
      await tester.pump();
      expect(outerController.offset, 0.0);

      await tester.fling(gridFinder, const Offset(0, -80), 2200);
      await tester.pumpAndSettle();

      expect(
        gridScrollable.position.pixels,
        closeTo(gridScrollable.position.maxScrollExtent, 1.0),
      );
      expect(outerController.offset, closeTo(0.0, 0.1));
    });

    testWidgets('列表模式（view_list）单次滑到底停住，再次滑动才滚动父页面', (tester) async {
      final outerController = ScrollController();
      addTearDown(outerController.dispose);

      await tester.pumpWidget(
        _buildHostPage(
          outerController: outerController,
          episodes: _buildEpisodes(20),
        ),
      );
      await tester.pumpAndSettle();

      // 切换至列表视图（20 > 7 触发限高滚动容器）
      await tester.tap(find.byTooltip('列表视图'));
      await tester.pumpAndSettle();

      final listFinder = find.byKey(const ValueKey('episode_picker_list'));
      expect(listFinder, findsOneWidget);
      final listScrollable = tester.state<ScrollableState>(
        find.descendant(of: listFinder, matching: find.byType(Scrollable)),
      );
      expect(listScrollable.position.maxScrollExtent, greaterThan(100));

      final center = tester.getCenter(listFinder);
      final gesture = await tester.startGesture(center);
      for (var i = 0; i < 35; i++) {
        await gesture.moveBy(const Offset(0, -40));
        await tester.pump();
      }
      await gesture.up();
      await tester.pumpAndSettle();

      expect(
        listScrollable.position.pixels,
        closeTo(listScrollable.position.maxScrollExtent, 1.0),
      );
      expect(outerController.offset, closeTo(0.0, 0.1));

      await tester.drag(listFinder, const Offset(0, -140));
      await tester.pumpAndSettle();
      expect(outerController.offset, greaterThan(50));
    });

    testWidgets('跨界进入父页面后不抬手反向拖拽，先顺滑回退父页面再滚回集数列表', (
      tester,
    ) async {
      final outerController = ScrollController();
      addTearDown(outerController.dispose);

      await tester.pumpWidget(
        _buildHostPage(
          outerController: outerController,
          episodes: _buildEpisodes(60),
        ),
      );
      await tester.pumpAndSettle();

      final gridFinder = find.byKey(const ValueKey('episode_picker_grid'));
      final gridScrollable = tester.state<ScrollableState>(
        find.descendant(of: gridFinder, matching: find.byType(Scrollable)),
      );
      gridScrollable.position.jumpTo(gridScrollable.position.maxScrollExtent);
      await tester.pump();

      final center = tester.getCenter(gridFinder);
      final gesture = await tester.startGesture(center);
      // 1. 突破 touch slop 后向下滑出集数底部，带动父页面下滑约 100px
      await gesture.moveBy(const Offset(0, -24));
      await tester.pump();
      await gesture.moveBy(const Offset(0, -50));
      await tester.pump();
      await gesture.moveBy(const Offset(0, -50));
      await tester.pump();
      expect(outerController.offset, greaterThan(80));

      // 2. 不抬手反向拖拽 180px：父页面回到原位，集数列表同步回滚
      await gesture.moveBy(const Offset(0, 90));
      await tester.pump();
      await gesture.moveBy(const Offset(0, 90));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();

      expect(outerController.offset, closeTo(0.0, 2.0));
      expect(
        gridScrollable.position.pixels,
        lessThan(gridScrollable.position.maxScrollExtent - 50),
      );
    });

    testWidgets('鼠标滚轮（PointerScrollEvent）滚到集数底部后停住，下一次滚轮才滚动父页面', (
      tester,
    ) async {
      final outerController = ScrollController();
      addTearDown(outerController.dispose);

      await tester.pumpWidget(
        _buildHostPage(
          outerController: outerController,
          episodes: _buildEpisodes(60),
        ),
      );
      await tester.pumpAndSettle();

      final gridFinder = find.byKey(const ValueKey('episode_picker_grid'));
      final gridScrollable = tester.state<ScrollableState>(
        find.descendant(of: gridFinder, matching: find.byType(Scrollable)),
      );
      gridScrollable.position.jumpTo(
        gridScrollable.position.maxScrollExtent - 25,
      );
      await tester.pump();

      final center = tester.getCenter(gridFinder);
      final pointer = TestPointer(1, PointerDeviceKind.mouse);
      tester.binding.handlePointerEvent(pointer.hover(center));
      tester.binding.handlePointerEvent(pointer.scroll(const Offset(0, 120)));
      await tester.pumpAndSettle();

      expect(
        gridScrollable.position.pixels,
        closeTo(gridScrollable.position.maxScrollExtent, 1.0),
      );
      expect(outerController.offset, closeTo(0.0, 0.1));

      tester.binding.handlePointerEvent(pointer.scroll(const Offset(0, 120)));
      await tester.pumpAndSettle();
      expect(outerController.offset, closeTo(120.0, 2.0));
    });

    testWidgets('集数刚好超过阈值但尚未溢出 320px 容器时，拖拽不卡死直接滚动父页面', (
      tester,
    ) async {
      final outerController = ScrollController();
      addTearDown(outerController.dispose);

      await tester.pumpWidget(
        _buildHostPage(
          outerController: outerController,
          episodes: _buildEpisodes(26),
        ),
      );
      await tester.pumpAndSettle();

      final gridFinder = find.byKey(const ValueKey('episode_picker_grid'));
      await tester.drag(gridFinder, const Offset(0, -160));
      await tester.pumpAndSettle();

      expect(outerController.offset, greaterThan(80));
    });

    testWidgets('iOS 弹性滚动（BouncingScrollPhysics）父页面下跨界 fling 惯性不穿透父页面', (
      tester,
    ) async {
      final outerController = ScrollController();
      addTearDown(outerController.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.iOS),
          home: Scaffold(
            body: SizedBox(
              width: 400,
              height: 700,
              child: ListView(
                controller: outerController,
                physics: const BouncingScrollPhysics(
                  parent: AlwaysScrollableScrollPhysics(),
                ),
                padding: const EdgeInsets.all(16),
                children: [
                  const SizedBox(height: 160),
                  EpisodePickerSection(
                    episodes: _buildEpisodes(60),
                    onSelectEpisode: (_) {},
                  ),
                  const SizedBox(height: 800),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final gridFinder = find.byKey(const ValueKey('episode_picker_grid'));
      final gridScrollable = tester.state<ScrollableState>(
        find.descendant(of: gridFinder, matching: find.byType(Scrollable)),
      );
      gridScrollable.position.jumpTo(
        gridScrollable.position.maxScrollExtent - 100,
      );
      await tester.pump();

      await tester.fling(gridFinder, const Offset(0, -70), 2000);
      await tester.pumpAndSettle();

      expect(
        gridScrollable.position.pixels,
        closeTo(gridScrollable.position.maxScrollExtent, 1.0),
      );
      expect(outerController.offset, closeTo(0.0, 0.1));
    });

    testWidgets('切换正序/倒序后自动定位到当前聚焦集数，并回传排序标记', (tester) async {
      final outerController = ScrollController();
      addTearDown(outerController.dispose);
      final changes = <bool>[];

      await tester.pumpWidget(
        _buildHostPage(
          outerController: outerController,
          episodes: _buildEpisodes(60),
          activeIndex: 0,
          initialDescending: false,
          onDescendingChanged: changes.add,
        ),
      );
      await tester.pumpAndSettle();

      final gridFinder = find.byKey(const ValueKey('episode_picker_grid'));
      final gridScrollable = tester.state<ScrollableState>(
        find.descendant(of: gridFinder, matching: find.byType(Scrollable)),
      );

      await tester.tap(find.text('正序'));
      await tester.pumpAndSettle();

      expect(changes, [true]);
      expect(find.text('倒序'), findsOneWidget);
      expect(
        gridScrollable.position.pixels,
        closeTo(gridScrollable.position.maxScrollExtent, 1.0),
      );
      expect(find.text('第1集'), findsOneWidget);

      await tester.tap(find.text('倒序'));
      await tester.pumpAndSettle();

      expect(changes, [true, false]);
      expect(find.text('正序'), findsOneWidget);
      expect(gridScrollable.position.pixels, closeTo(0.0, 1.0));
    });
  });
}
