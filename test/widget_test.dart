import 'package:flutter_test/flutter_test.dart';
import 'package:party_sync/main.dart';

void main() {
  testWidgets('home page shows the host and join entry points', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const PartySyncApp());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('Party Sync'), findsOneWidget);
    expect(find.text('Create Room (Host)'), findsOneWidget);
    expect(find.text('Join Room'), findsOneWidget);
    expect(find.text('Device name'), findsOneWidget);
  });
}
