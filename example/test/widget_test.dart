import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nearby_tracker_example/main.dart';

void main() {
  testWidgets('demo screen renders status and buttons', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('com.eo.nearby_tracker/methods'),
      (call) async => switch (call.method) {
        'permissionStatus' => 'whileInUse',
        'isRunning' => false,
        _ => null,
      },
    );

    await tester.pumpWidget(const MyApp());
    await tester.pumpAndSettle();

    expect(find.text('Permission: whileInUse'), findsOneWidget);
    expect(find.text('Running: false'), findsOneWidget);
    expect(find.text('Configure'), findsOneWidget);
    expect(find.text('Start'), findsOneWidget);
  });
}
