// Runs on a real device/simulator against the native plugin.

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:nearby_tracker/nearby_tracker.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('native channel answers contract methods', (tester) async {
    expect(await NearbyTracker.isRunning(), isA<bool>());
    expect(await NearbyTracker.permissionStatus(), isA<TrackerPermission>());
  });
}
