import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:your_cinema/core/ui/responsive.dart';
import 'package:your_cinema/ui/widgets/tactile_widgets.dart';

void main() {
  group('Responsive desktop layout & tactile micro-interactions', () {
    test('AppBreakpoints scales poster grid columns cleanly from phone to desktop', () {
      expect(AppBreakpoints.posterGridColumns(390), 3);
      expect(AppBreakpoints.posterGridColumns(600), 4);
      expect(AppBreakpoints.posterGridColumns(1100), 7);
      expect(AppBreakpoints.posterGridColumns(1600), 8);
    });

    testWidgets('TactilePress and SmoothCollapse animate and respond cleanly', (
      tester,
    ) async {
      var tapped = false;
      var expanded = false;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (_, setState) => Column(
                children: [
                  TactilePress(
                    onTap: () => setState(() {
                      tapped = true;
                      expanded = !expanded;
                    }),
                    child: const Text('点按卡片'),
                  ),
                  SmoothCollapse(
                    expanded: expanded,
                    child: const Text('展开内容'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      expect(find.text('展开内容'), findsNothing);
      await tester.tap(find.text('点按卡片'));
      await tester.pumpAndSettle();
      expect(tapped, isTrue);
      expect(find.text('展开内容'), findsOneWidget);

      await tester.tap(find.text('点按卡片'));
      await tester.pumpAndSettle();
      expect(find.text('展开内容'), findsNothing);
    });
  });
}
