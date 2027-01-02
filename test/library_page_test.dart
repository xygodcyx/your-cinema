import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:your_cinema/core/theme/app_theme.dart';
import 'package:your_cinema/services/download_manager.dart';
import 'package:your_cinema/ui/pages/library_page.dart';
import 'package:your_cinema/ui/widgets/app_snack_bar.dart';

void main() {
  group('LibraryFilter 片库全分类统一筛选', () {
    test('支持中文子串、忽略标点、拼音全拼与首字母匹配', () {
      expect(
        LibraryFilter.matches('哈利波特', ['哈利·波特与魔法石', '暴风资源']),
        isTrue,
      );
      expect(
        LibraryFilter.matches('hlbt', ['哈利·波特与魔法石']),
        isTrue,
      );
      expect(
        LibraryFilter.matches('shaqiu', ['沙丘3', '金鹰资源']),
        isTrue,
      );
      expect(
        LibraryFilter.matches('暴风', ['复仇者联盟5', '暴风资源']),
        isTrue,
      );
      expect(
        LibraryFilter.matches('流浪地球', ['肖申克的救赎', '360 资源']),
        isFalse,
      );
      expect(
        LibraryFilter.matches('', ['任意片名']),
        isTrue,
      );
    });

    test('片库 5 个分类包含独立的追片分类且每个分类都有清晰搜索提示', () {
      expect(
        LibrarySection.values.map((e) => e.label).toList(),
        ['已存', '追片', '想看', '历史', '下载'],
      );
      for (final s in LibrarySection.values) {
        expect(s.searchHint.startsWith('搜索'), isTrue);
      }
    });
  });

  group('DownloadManager.formatEnqueuedMessage 下载提示文案清洗', () {
    test('过滤 TC / HD中字 / 正片等源站代号，仅展示资源名和真实集名', () {
      expect(
        DownloadManager.formatEnqueuedMessage(
          videoTitle: '复仇者联盟5',
          episodeTitle: 'TC',
        ),
        '已加入下载 复仇者联盟5',
      );
      expect(
        DownloadManager.formatEnqueuedMessage(
          videoTitle: '肖申克的救赎',
          episodeTitle: 'HD中字',
        ),
        '已加入下载 肖申克的救赎',
      );
      expect(
        DownloadManager.formatEnqueuedMessage(
          videoTitle: '美顺与长生',
          episodeTitle: '第1集',
        ),
        '已加入下载 美顺与长生 第1集',
      );
      expect(
        DownloadManager.formatEnqueuedMessage(
          videoTitle: '哈利·波特与魔法石',
          episodeTitle: '第1集',
          addedCount: 4,
        ),
        '已加入下载 哈利·波特与魔法石 (4 集)',
      );
    });

    test('断点续传预扫已缓存切片，准确保留进度且仅调度缺失分片', () async {
      final tempDir = await Directory.systemTemp.createTemp('yc_hls_resume_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final urls = [for (var i = 0; i < 10; i++) 'https://cdn.example/$i.ts'];
      final fileMap = {
        for (var i = 0; i < 10; i++)
          urls[i]: 'seg_${i.toString().padLeft(5, '0')}.ts',
      };
      // 模拟已下载前 5 片，第 5 片为空文件（应重新下载）
      for (var i = 0; i < 5; i++) {
        await File(p.join(tempDir.path, fileMap[urls[i]]!))
            .writeAsBytes([1, 2, 3, 4]);
      }
      await File(p.join(tempDir.path, fileMap[urls[5]]!)).writeAsBytes([]);

      final scan = await DownloadManager.scanExistingHlsSegments(
        targetDir: tempDir,
        segmentUrls: urls,
        segmentFileMap: fileMap,
      );

      expect(scan.completedCount, 5);
      expect(scan.existingBytes, 20);
      expect(scan.pendingIndices, [5, 6, 7, 8, 9]);
      expect(scan.completedCount / urls.length, closeTo(0.5, 0.001));
    });
  });

  group('AppSnackBar 新提示立即覆盖旧提示', () {
    var fakeNowMs = 10000;

    setUp(() {
      fakeNowMs = 10000;
      AppSnackBar.reset();
      AppSnackBar.clockMs = () => fakeNowMs;
    });

    tearDown(() {
      AppSnackBar.reset();
      AppSnackBar.clockMs = () => DateTime.now().millisecondsSinceEpoch;
    });

    testWidgets('连续弹出两条提示时，新提示立即替换旧提示不排队等待', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => Column(
                children: [
                  TextButton(
                    onPressed: () => AppSnackBar.show(ctx, '旧提示'),
                    child: const Text('触发旧'),
                  ),
                  TextButton(
                    onPressed: () => AppSnackBar.show(
                      ctx,
                      '新提示',
                      actionLabel: '去查看',
                      onAction: () {},
                    ),
                    child: const Text('触发新'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('触发旧'));
      await tester.pumpAndSettle();
      expect(find.text('旧提示'), findsOneWidget);

      await tester.tap(find.text('触发新'));
      await tester.pumpAndSettle();
      expect(find.text('旧提示'), findsNothing);
      expect(find.text('新提示'), findsOneWidget);
      expect(find.text('去查看'), findsOneWidget);
    });

    testWidgets('点击空白处立即移除提示，点击去查看按钮仍正常触发', (tester) async {
      var actionClicked = false;
      await tester.pumpWidget(
        MaterialApp(
          builder: (_, child) => Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: AppSnackBar.handleGlobalPointerDown,
            child: child ?? const SizedBox.shrink(),
          ),
          home: Scaffold(
            body: Builder(
              builder: (ctx) => Center(
                child: TextButton(
                  onPressed: () => AppSnackBar.show(
                    ctx,
                    '已加入下载 肖申克的救赎',
                    actionLabel: '去查看',
                    onAction: () => actionClicked = true,
                  ),
                  child: const Text('弹出'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('弹出'));
      await tester.pumpAndSettle();
      expect(find.text('已加入下载 肖申克的救赎'), findsOneWidget);

      // 推进过防误触窗口后点击顶部空白处：先播放退场动画再消失
      fakeNowMs += 200;
      await tester.tapAt(const Offset(40, 40));
      await tester.pump(const Duration(milliseconds: 40));
      expect(find.text('已加入下载 肖申克的救赎'), findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.text('已加入下载 肖申克的救赎'), findsNothing);

      // 重新弹出后点击提示条内的「去查看」按钮，应正常触发回调
      await tester.tap(find.text('弹出'));
      await tester.pumpAndSettle();
      fakeNowMs += 200;
      await tester.tap(find.text('去查看'));
      await tester.pumpAndSettle();
      expect(actionClicked, isTrue);
    });

    testWidgets('前一个 ScaffoldMessenger 销毁后再次触发全局点击不会抛异常', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => TextButton(
                onPressed: () => AppSnackBar.show(ctx, '旧页面提示'),
                child: const Text('弹出'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('弹出'));
      await tester.pumpAndSettle();

      // 卸载旧树，模拟跨页或跨测试销毁旧 ScaffoldMessenger
      await tester.pumpWidget(
        MaterialApp(
          builder: (_, child) => Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: AppSnackBar.handleGlobalPointerDown,
            child: child ?? const SizedBox.shrink(),
          ),
          home: const Scaffold(body: SizedBox.expand()),
        ),
      );
      fakeNowMs += 500;
      await tester.tapAt(const Offset(50, 50));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('暗色模式下提示底色与文字对比正常', (tester) async {
      final darkTheme = AppTheme.dark();
      await tester.pumpWidget(
        MaterialApp(
          theme: darkTheme,
          home: Scaffold(
            body: Builder(
              builder: (ctx) => TextButton(
                onPressed: () => AppSnackBar.show(ctx, '暗色提示'),
                child: const Text('弹出'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('弹出'));
      await tester.pumpAndSettle();
      final style = DefaultTextStyle.of(
        tester.element(find.text('暗色提示')),
      ).style;
      expect(style.color, darkTheme.colorScheme.onSurface);
      expect(
        darkTheme.snackBarTheme.backgroundColor,
        darkTheme.colorScheme.surfaceContainerHighest,
      );
    });
  });
}
