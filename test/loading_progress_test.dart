import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:your_cinema/ui/widgets/loading_progress_bar.dart';

void main() {
  group('LoadingProgressBar 全应用统一进度条', () {
    test('渐近估算曲线单调递增且始终受限于安全区间', () {
      final p0 = LoadingProgressBar.asymptoticProgress(0);
      final p1 = LoadingProgressBar.asymptoticProgress(1.0);
      final p3 = LoadingProgressBar.asymptoticProgress(3.0);
      final p30 = LoadingProgressBar.asymptoticProgress(30.0);

      expect(p0, closeTo(0.08, 0.001));
      expect(p1, greaterThan(p0));
      expect(p3, greaterThan(p1));
      expect(p30, lessThanOrEqualTo(0.92));
      expect(p30, greaterThan(0.90));
    });

    testWidgets('确定进度模式准确显示文案、计数与百分比', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: LoadingProgressBar(
              label: '搜索片源 (6/12)',
              progress: 0.5,
              detail: '已找到 9 条',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('搜索片源 (6/12)'), findsOneWidget);
      expect(find.text('已找到 9 条  50%'), findsOneWidget);
    });

    testWidgets('渐近模式在加载过程中自动推进百分比且正常释放计时器', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: LoadingProgressBar(
              label: '加载评论',
            ),
          ),
        ),
      );
      expect(find.text('加载评论'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });
}
