import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:your_cinema/core/theme/app_theme.dart';
import 'package:your_cinema/ui/widgets/about_disclaimer_sheet.dart';
import 'package:your_cinema/ui/widgets/video_meta_card.dart';

void main() {
  testWidgets('VideoMetaCard renders metadata and source badges', (
    tester,
  ) async {
    var tapped = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: VideoMetaCard(
            title: '肖申克的救赎',
            coverUrl: '',
            rank: 1,
            score: '9.7',
            dateText: '1994-09-10',
            region: '美国',
            genres: '剧情 犯罪',
            director: '弗兰克·德拉邦特',
            actors: '蒂姆·罗宾斯 / 摩根·弗里曼',
            sourceBadges: const ['360 资源 · 110ms', '红牛资源 · 150ms'],
            onTap: () => tapped = true,
          ),
        ),
      ),
    );

    expect(find.text('肖申克的救赎'), findsOneWidget);
    expect(find.text('#1'), findsOneWidget);
    expect(find.text('9.7'), findsOneWidget);
    expect(find.text('导演：弗兰克·德拉邦特'), findsOneWidget);
    expect(find.text('360 资源 · 110ms'), findsOneWidget);
    expect(find.text('红牛资源 · 150ms'), findsOneWidget);

    await tester.tap(find.text('肖申克的救赎'));
    expect(tapped, isTrue);
  });

  testWidgets('AboutDisclaimerSheet displays MIT open-source notice and disclaimer', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(body: AboutDisclaimerSheet()),
      ),
    );

    expect(find.text('MIT 开源'), findsOneWidget);
    expect(find.text('免责声明'), findsOneWidget);
    expect(find.text(AboutDisclaimerSheet.repoUrl), findsOneWidget);
  });
}
