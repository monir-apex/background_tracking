import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nearby_tracker/nearby_tracker.dart';
import 'package:nearby_tracker/src/tracker_exception.dart';
import 'package:nearby_tracker/src/tracker_permission.dart';

void main() {
  group('TrackerConfig', () {
    test('toMap uses defaults', () {
      const c = TrackerConfig(uploadUrl: 'https://api.test/location');
      expect(c.toMap(), {
        'uploadUrl': 'https://api.test/location',
        'headers': <String, String>{},
        'distanceFilterMeters': 300,
        'minIntervalMinutes': 15,
        'notificationTitle': 'Nearby is active',
        'notificationText': 'Sharing your approximate location',
      });
    });

    test('toMap carries custom values', () {
      const c = TrackerConfig(
        uploadUrl: 'https://api.test/location',
        headers: {'Authorization': 'Bearer x'},
        distanceFilterMeters: 500,
        minIntervalMinutes: 30,
        notificationTitle: 'T',
        notificationText: 'B',
      );
      final m = c.toMap();
      expect(m['headers'], {'Authorization': 'Bearer x'});
      expect(m['distanceFilterMeters'], 500);
      expect(m['minIntervalMinutes'], 30);
      expect(m['notificationTitle'], 'T');
      expect(m['notificationText'], 'B');
    });

    test('hasValidUploadUrl requires absolute https', () {
      bool ok(String u) => TrackerConfig(uploadUrl: u).hasValidUploadUrl;
      expect(ok('https://api.test/location'), isTrue);
      expect(ok('http://api.test/location'), isFalse);
      expect(ok('/location'), isFalse);
      expect(ok(''), isFalse);
    });

    test('toString does not leak header values', () {
      const c = TrackerConfig(
        uploadUrl: 'https://a.test',
        headers: {'Authorization': 'secret'},
      );
      expect(c.toString(), isNot(contains('secret')));
    });
  });

  group('TrackerLocation', () {
    final ts = DateTime.utc(2026, 12, 13, 10);

    test('fromMap with epoch millis (native format)', () {
      final loc = TrackerLocation.fromMap({
        'lat': 23.7808,
        'lng': 90.4106,
        'accuracy': 120,
        'timestamp': ts.millisecondsSinceEpoch,
      });
      expect(loc.lat, 23.7808);
      expect(loc.lng, 90.4106);
      expect(loc.accuracy, 120.0);
      expect(loc.timestamp, ts);
      expect(loc.timestamp.isUtc, isTrue);
    });

    test('fromMap with ISO string', () {
      final loc = TrackerLocation.fromMap({
        'lat': 1,
        'lng': 2,
        'accuracy': 3.5,
        'timestamp': '2026-12-13T10:00:00Z',
      });
      expect(loc.timestamp, ts);
    });

    test('fromMap rejects missing timestamp', () {
      expect(
        () => TrackerLocation.fromMap({'lat': 1, 'lng': 2, 'accuracy': 3}),
        throwsFormatException,
      );
    });

    test('toJson matches upload contract and round-trips', () {
      final loc = TrackerLocation(
        lat: 23.7808,
        lng: 90.4106,
        accuracy: 120.0,
        timestamp: ts,
      );
      final json = loc.toJson();
      expect(json, {
        'lat': 23.7808,
        'lng': 90.4106,
        'accuracy': 120.0,
        'timestamp': '2026-12-13T10:00:00.000Z',
      });
      expect(TrackerLocation.fromMap(json), loc);
    });

    test('constructor normalises timestamp to UTC', () {
      final local = DateTime(2026, 12, 13, 16);
      final loc = TrackerLocation(
        lat: 0,
        lng: 0,
        accuracy: 0,
        timestamp: local,
      );
      expect(loc.timestamp.isUtc, isTrue);
      expect(loc.timestamp, local.toUtc());
    });
  });

  group('TrackerPermission', () {
    test('parses every wire name', () {
      for (final p in TrackerPermission.values) {
        expect(trackerPermissionFromName(p.name), p);
      }
    });

    test('null / unknown fail safe to denied', () {
      expect(trackerPermissionFromName(null), TrackerPermission.denied);
      expect(trackerPermissionFromName('bogus'), TrackerPermission.denied);
    });

    test('capability helpers', () {
      expect(TrackerPermission.always.allowsBackground, isTrue);
      expect(TrackerPermission.whileInUse.allowsBackground, isFalse);
      expect(TrackerPermission.whileInUse.allowsForeground, isTrue);
      expect(TrackerPermission.denied.allowsForeground, isFalse);
    });
  });

  group('TrackerException mapping', () {
    test('keeps code and message', () {
      final e = trackerExceptionFromPlatform(
        PlatformException(code: 'NO_PERMISSION', message: 'need always'),
      );
      expect(e, const TrackerException('NO_PERMISSION', 'need always'));
    });

    test('falls back to code when message is null', () {
      final e = trackerExceptionFromPlatform(
        PlatformException(code: 'TIMEOUT'),
      );
      expect(e.code, TrackerException.timeout);
      expect(e.message, 'TIMEOUT');
    });
  });
}
