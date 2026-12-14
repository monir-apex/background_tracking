import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nearby_tracker/nearby_tracker.dart';
import 'package:nearby_tracker/src/method_channel_nearby_tracker.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final platform = MethodChannelNearbyTracker();
  final calls = <MethodCall>[];
  Object? Function(MethodCall call) reply = (_) => null;

  setUp(() {
    calls.clear();
    reply = (_) => null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(MethodChannelNearbyTracker.methodChannel, (
          call,
        ) async {
          calls.add(call);
          return reply(call);
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          MethodChannelNearbyTracker.methodChannel,
          null,
        );
  });

  test('configure sends toMap', () async {
    const c = TrackerConfig(uploadUrl: 'https://a.test', headers: {'k': 'v'});
    await platform.configure(c);
    expect(calls.single.method, 'configure');
    expect(calls.single.arguments, c.toMap());
  });

  test('updateHeaders wraps headers', () async {
    await platform.updateHeaders({'Authorization': 'Bearer y'});
    expect(calls.single.method, 'updateHeaders');
    expect(calls.single.arguments, {
      'headers': {'Authorization': 'Bearer y'},
    });
  });

  test('argument-less methods use contract names', () async {
    await platform.openAppSettings();
    await platform.openBatteryOptimizationSettings();
    await platform.start();
    await platform.stop();
    expect(calls.map((c) => c.method), [
      'openAppSettings',
      'openBatteryOptimizationSettings',
      'start',
      'stop',
    ]);
  });

  test('permission strings are parsed; null stub → denied', () async {
    reply = (_) => 'whileInUse';
    expect(await platform.permissionStatus(), TrackerPermission.whileInUse);
    reply = (_) => 'always';
    expect(await platform.requestPermission(), TrackerPermission.always);
    reply = (_) => null;
    expect(await platform.permissionStatus(), TrackerPermission.denied);
  });

  test('isRunning: null stub → false', () async {
    expect(await platform.isRunning(), isFalse);
    reply = (_) => true;
    expect(await platform.isRunning(), isTrue);
  });

  test('getCurrentLocation maps result or null', () async {
    expect(await platform.getCurrentLocation(), isNull);
    reply = (_) => {
      'lat': 1.0,
      'lng': 2.0,
      'accuracy': 5.0,
      'timestamp': 1797156000000,
    };
    final loc = await platform.getCurrentLocation();
    expect(loc!.lat, 1.0);
    expect(
      loc.timestamp,
      DateTime.fromMillisecondsSinceEpoch(1797156000000, isUtc: true),
    );
  });

  test('PlatformException becomes TrackerException', () async {
    reply = (_) => throw PlatformException(
      code: TrackerException.notConfigured,
      message: 'call configure',
    );
    expect(
      platform.start(),
      throwsA(
        isA<TrackerException>()
            .having((e) => e.code, 'code', 'NOT_CONFIGURED')
            .having((e) => e.message, 'message', 'call configure'),
      ),
    );
  });

  test('onLocation decodes event maps', () async {
    const codec = StandardMethodCodec();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const name = 'com.eo.nearby_tracker/locations';
    messenger.setMockMessageHandler(name, (msg) async {
      final call = codec.decodeMethodCall(msg);
      if (call.method == 'listen') {
        await messenger.handlePlatformMessage(
          name,
          codec.encodeSuccessEnvelope({
            'lat': 3.0,
            'lng': 4.0,
            'accuracy': 50.0,
            'timestamp': 0,
          }),
          (_) {},
        );
      }
      return codec.encodeSuccessEnvelope(null);
    });
    addTearDown(() => messenger.setMockMessageHandler(name, null));

    final loc = await platform.onLocation.first;
    expect(loc.lat, 3.0);
    expect(loc.timestamp, DateTime.utc(1970));
  });

  test('onUploadError maps PlatformException errors', () async {
    const codec = StandardMethodCodec();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const name = 'com.eo.nearby_tracker/errors';
    messenger.setMockMessageHandler(name, (msg) async {
      final call = codec.decodeMethodCall(msg);
      if (call.method == 'listen') {
        await messenger.handlePlatformMessage(
          name,
          codec.encodeErrorEnvelope(code: 'TIMEOUT', message: 'x'),
          (_) {},
        );
      }
      return codec.encodeSuccessEnvelope(null);
    });
    addTearDown(() => messenger.setMockMessageHandler(name, null));

    expect(
      platform.onUploadError.first,
      throwsA(isA<TrackerException>().having((e) => e.code, 'code', 'TIMEOUT')),
    );
  });
}
