import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:nearby_tracker/nearby_tracker.dart';

import 'firebase_data_page.dart';

void main() => runApp(const MyApp());

/// Demo app that calls every `NearbyTracker` API from a single screen.
class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'nearby_tracker example',
    theme: ThemeData(colorSchemeSeed: Colors.teal, useMaterial3: true),
    home: const TrackerDemoPage(),
  );
}

class TrackerDemoPage extends StatefulWidget {
  const TrackerDemoPage({super.key});

  @override
  State<TrackerDemoPage> createState() => _TrackerDemoPageState();
}

class _TrackerDemoPageState extends State<TrackerDemoPage>
    with WidgetsBindingObserver {
  static const _maxItems = 20;

  /// Test endpoint: Firebase Realtime Database REST API. A POST to
  /// `<db>/locations.json` stores the plugin's JSON body under an
  /// auto-generated key (the `.json` suffix is required). Leave the token
  /// field empty: RTDB rejects unknown Bearer tokens with 401.
  final _urlController = TextEditingController(
    text:
        'https://nearby-tracker-d6767-default-rtdb.firebaseio.com/locations.json',
  );
  final _tokenController = TextEditingController();

  /// Short defaults so throttling is observable within minutes on a device;
  /// production hosts should keep the plugin defaults (15 min / 300 m).
  final _intervalController = TextEditingController(text: '1');
  final _distanceController = TextEditingController(text: '50');

  TrackerPermission? _permission;
  bool _running = false;
  final _locations = <TrackerLocation>[];
  final _errors = <String>[];
  StreamSubscription<TrackerLocation>? _locSub;
  StreamSubscription<String>? _errSub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _locSub = NearbyTracker.onLocation.listen(
      (loc) => setState(() => _push(_locations, loc)),
      onError: (Object e) => _log('onLocation error: $e'),
    );
    _errSub = NearbyTracker.onUploadError.listen(
      (err) => _log('upload: $err'),
      onError: (Object e) => _log('onUploadError error: $e'),
    );
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _locSub?.cancel();
    _errSub?.cancel();
    _urlController.dispose();
    _tokenController.dispose();
    _intervalController.dispose();
    _distanceController.dispose();
    super.dispose();
  }

  /// The user may have changed permission in Settings while the app was
  /// in the background, so re-read the state when it returns.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  void _push<T>(List<T> list, T item) {
    list.insert(0, item);
    if (list.length > _maxItems) list.removeLast();
  }

  void _log(String msg) {
    if (!mounted) return;
    setState(() => _push(_errors, '${_time(DateTime.now())}  $msg'));
  }

  String _time(DateTime t) => t.toLocal().toIso8601String().substring(11, 19);

  Future<void> _refresh() async {
    final p = await NearbyTracker.permissionStatus();
    final r = await NearbyTracker.isRunning();
    if (mounted) {
      setState(() {
        _permission = p;
        _running = r;
      });
    }
  }

  /// Runs [action], reports any failure in the error log, then refreshes the
  /// status.
  Future<void> _run(String label, Future<void> Function() action) async {
    try {
      await action();
    } on TrackerException catch (e) {
      _log('$label: ${e.code} – ${e.message}');
    } catch (e) {
      _log('$label: $e');
    }
    await _refresh();
  }

  Map<String, String> get _headers {
    final token = _tokenController.text.trim();
    return token.isEmpty ? const {} : {'Authorization': 'Bearer $token'};
  }

  Future<void> _configure() => _run('configure', () async {
    await NearbyTracker.configure(
      TrackerConfig(
        uploadUrl: _urlController.text.trim(),
        headers: _headers,
        minIntervalMinutes: int.tryParse(_intervalController.text.trim()) ?? 15,
        distanceFilterMeters:
            int.tryParse(_distanceController.text.trim()) ?? 300,
      ),
    );
    _snack('Configured');
  });

  Future<void> _getCurrent() => _run('getCurrentLocation', () async {
    final loc = await NearbyTracker.getCurrentLocation();
    if (loc == null) {
      _snack('No fix available');
    } else {
      setState(() => _push(_locations, loc));
      _snack(
        'Fix: ${loc.lat.toStringAsFixed(5)}, '
        '${loc.lng.toStringAsFixed(5)} ±${loc.accuracy.round()} m',
      );
    }
  });

  /// Opens the stored-data viewer for the current Upload URL. Only an RTDB
  /// REST URL (ending in `.json`) can be read back this way.
  void _openFirebaseData() {
    final url = _urlController.text.trim();
    if (!url.endsWith('.json')) {
      _snack(
        'Firebase data view needs a Realtime Database URL ending in .json',
      );
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => FirebaseDataPage(dataUrl: url)),
    );
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('nearby_tracker'),
        actions: [
          IconButton(
            icon: const Icon(Icons.cloud_outlined),
            tooltip: 'Firebase data',
            onPressed: _openFirebaseData,
          ),
          IconButton(icon: const Icon(Icons.refresh), onPressed: _refresh),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: _urlController,
            decoration: const InputDecoration(
              labelText: 'Upload URL (https)',
              border: OutlineInputBorder(),
            ),
            keyboardType: TextInputType.url,
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _tokenController,
            decoration: const InputDecoration(
              labelText: 'Bearer token (optional)',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _intervalController,
                  decoration: const InputDecoration(
                    labelText: 'Min interval (min)',
                    border: OutlineInputBorder(),
                  ),
                  keyboardType: TextInputType.number,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  controller: _distanceController,
                  decoration: const InputDecoration(
                    labelText: 'Distance filter (m)',
                    border: OutlineInputBorder(),
                  ),
                  keyboardType: TextInputType.number,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Permission: ${_permission?.name ?? '…'}',
                    key: const Key('permission'),
                  ),
                  Text('Running: $_running', key: const Key('running')),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton(
                onPressed: _configure,
                child: const Text('Configure'),
              ),
              OutlinedButton(
                onPressed: () => _run(
                  'updateHeaders',
                  () => NearbyTracker.updateHeaders(_headers),
                ),
                child: const Text('Update headers'),
              ),
              OutlinedButton(
                onPressed: () => _run('requestPermission', () async {
                  final p = await NearbyTracker.requestPermission();
                  _snack('Permission: ${p.name}');
                }),
                child: const Text('Request permission'),
              ),
              OutlinedButton(
                onPressed: () =>
                    _run('openAppSettings', NearbyTracker.openAppSettings),
                child: const Text('Open settings'),
              ),
              if (Platform.isAndroid)
                OutlinedButton(
                  onPressed: () => _run(
                    'openBatteryOptimizationSettings',
                    NearbyTracker.openBatteryOptimizationSettings,
                  ),
                  child: const Text('Battery settings'),
                ),
              FilledButton(
                onPressed: () => _run('start', NearbyTracker.start),
                child: const Text('Start'),
              ),
              FilledButton.tonal(
                onPressed: () => _run('stop', NearbyTracker.stop),
                child: const Text('Stop'),
              ),
              OutlinedButton(
                onPressed: _getCurrent,
                child: const Text('Get current location'),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Text(
            'Locations (last $_maxItems)',
            style: theme.textTheme.titleMedium,
          ),
          if (_locations.isEmpty) const Text('—'),
          for (final l in _locations)
            Text(
              '${_time(l.timestamp)}  ${l.lat.toStringAsFixed(5)}, '
              '${l.lng.toStringAsFixed(5)}  ±${l.accuracy.round()} m',
            ),
          const SizedBox(height: 16),
          Text('Errors (last $_maxItems)', style: theme.textTheme.titleMedium),
          if (_errors.isEmpty) const Text('—'),
          for (final e in _errors)
            Text(e, style: TextStyle(color: theme.colorScheme.error)),
        ],
      ),
    );
  }
}
