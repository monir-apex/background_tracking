import 'package:flutter_test/flutter_test.dart';
import 'package:nearby_tracker/nearby_tracker.dart';
import 'package:nearby_tracker/src/method_channel_nearby_tracker.dart';
import 'package:nearby_tracker/src/nearby_tracker_platform.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class _MockPlatform extends NearbyTrackerPlatform
    with MockPlatformInterfaceMixin {
  final calls = <String>[];
  TrackerConfig? config;
  Map<String, String>? headers;

  @override
  Future<void> configure(TrackerConfig config) async {
    calls.add('configure');
    this.config = config;
  }

  @override
  Future<void> updateHeaders(Map<String, String> headers) async {
    calls.add('updateHeaders');
    this.headers = headers;
  }

  @override
  Future<TrackerPermission> permissionStatus() async =>
      TrackerPermission.whileInUse;

  @override
  Future<void> start() async {
    if (config == null) {
      throw const TrackerException(TrackerException.notConfigured, 'nope');
    }
    calls.add('start');
  }

  @override
  Future<bool> isRunning() async => calls.contains('start');
}

void main() {
  test('default instance is the method-channel implementation', () {
    expect(NearbyTrackerPlatform.instance, isA<MethodChannelNearbyTracker>());
  });

  group('facade', () {
    late _MockPlatform mock;
    setUp(() => NearbyTrackerPlatform.instance = mock = _MockPlatform());

    test('delegates configure / updateHeaders / start', () async {
      const c = TrackerConfig(uploadUrl: 'https://a.test/loc');
      await NearbyTracker.configure(c);
      await NearbyTracker.updateHeaders({'a': 'b'});
      await NearbyTracker.start();
      expect(mock.calls, ['configure', 'updateHeaders', 'start']);
      expect(mock.config, same(c));
      expect(mock.headers, {'a': 'b'});
      expect(await NearbyTracker.isRunning(), isTrue);
      expect(
        await NearbyTracker.permissionStatus(),
        TrackerPermission.whileInUse,
      );
    });

    test('configure rejects non-https URL without hitting platform', () async {
      await expectLater(
        NearbyTracker.configure(
          const TrackerConfig(uploadUrl: 'http://a.test/loc'),
        ),
        throwsArgumentError,
      );
      expect(mock.calls, isEmpty);
    });

    test('start surfaces TrackerException', () async {
      await expectLater(
        NearbyTracker.start(),
        throwsA(
          isA<TrackerException>().having(
            (e) => e.code,
            'code',
            TrackerException.notConfigured,
          ),
        ),
      );
    });
  });
}
