import 'package:flutter_test/flutter_test.dart';
import 'package:your_cinema/app.dart';

void main() {
  testWidgets('YourCinemaApp boots', (tester) async {
    await tester.pumpWidget(const YourCinemaApp());
    expect(find.text('Your Cinema'), findsOneWidget);
  });
}
