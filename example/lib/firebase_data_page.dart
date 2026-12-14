import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

/// Shows what the backend actually stored: reads the newest entries straight
/// from the Firebase Realtime Database REST API (the same `…/locations.json`
/// URL the plugin uploads to).
///
/// Uses `dart:io` HttpClient so the example needs no http package. The
/// database rules only allow `orderBy="$key"` with `limitToLast <= 100`, so
/// the query must look exactly like [_query]. Push keys sort by time, which
/// makes "last N by key" the newest N uploads.
class FirebaseDataPage extends StatefulWidget {
  const FirebaseDataPage({super.key, required this.dataUrl});

  /// The RTDB node URL ending in `.json`, e.g.
  /// `https://<db>.firebaseio.com/locations.json`.
  final String dataUrl;

  @override
  State<FirebaseDataPage> createState() => _FirebaseDataPageState();
}

class _FirebaseDataPageState extends State<FirebaseDataPage> {
  static const _limit = 100;
  static const _autoRefresh = Duration(seconds: 15);

  List<Map<String, dynamic>> _entries = const [];
  String? _error;
  bool _loading = false;
  DateTime? _loadedAt;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _load();
    _timer = Timer.periodic(_autoRefresh, (_) => _load());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Uri get _query => Uri.parse(
    widget.dataUrl,
  ).replace(queryParameters: {'orderBy': '"\$key"', 'limitToLast': '$_limit'});

  Future<void> _load() async {
    if (_loading) return;
    setState(() => _loading = true);
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client.getUrl(_query);
      final res = await req.close().timeout(const Duration(seconds: 20));
      final body = await res.transform(utf8.decoder).join();
      if (res.statusCode != 200) {
        throw HttpException(
          res.statusCode == 401
              ? 'HTTP 401: the database rules do not allow this read'
              : 'HTTP ${res.statusCode}: $body',
        );
      }
      final decoded = jsonDecode(body);
      final entries = <Map<String, dynamic>>[];
      if (decoded is Map) {
        decoded.forEach((key, value) {
          if (value is Map) {
            entries.add({'_key': key, ...value.cast<String, dynamic>()});
          }
        });
      }
      // Newest first. Push keys are time-ordered.
      entries.sort(
        (a, b) => (b['_key'] as String).compareTo(a['_key'] as String),
      );
      if (!mounted) return;
      setState(() {
        _entries = entries;
        _error = null;
        _loadedAt = DateTime.now();
      });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      client.close(force: true);
      if (mounted) setState(() => _loading = false);
    }
  }

  static String _fmtTime(Object? iso) {
    final t = DateTime.tryParse('$iso');
    if (t == null) return '$iso';
    final l = t.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${l.year}-${two(l.month)}-${two(l.day)} '
        '${two(l.hour)}:${two(l.minute)}:${two(l.second)}';
  }

  static String _num(Object? v, int digits) =>
      v is num ? v.toStringAsFixed(digits) : '$v';

  Color _stateColor(ColorScheme c, Object? state) => switch (state) {
    'foreground' => Colors.green,
    'background' => Colors.orange,
    'killed' => c.error,
    _ => c.outline,
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Firebase data'),
        actions: [
          IconButton(
            icon: _loading
                ? const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.refresh),
            onPressed: _loading ? null : _load,
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.all(12),
          children: [
            Text(
              '${_entries.length} newest entries (max $_limit) · '
              'auto-refresh every ${_autoRefresh.inSeconds}s'
              '${_loadedAt == null ? '' : ' · loaded ${_fmtTime(_loadedAt!.toIso8601String())}'}',
              style: theme.textTheme.bodySmall,
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(_error!, style: TextStyle(color: scheme.error)),
              ),
            if (_entries.isEmpty && _error == null && !_loading)
              const Padding(
                padding: EdgeInsets.only(top: 24),
                child: Center(child: Text('No data saved yet')),
              ),
            for (final e in _entries)
              Card(
                child: ListTile(
                  title: Text(
                    '${_num(e['lat'], 5)}, ${_num(e['lng'], 5)}  '
                    '±${_num(e['accuracy'], 0)} m',
                  ),
                  subtitle: Text(
                    '${_fmtTime(e['timestamp'])}\n'
                    '${e['device'] ?? '?'} · ${e['os_version'] ?? e['platform'] ?? '?'}',
                  ),
                  isThreeLine: true,
                  trailing: Chip(
                    label: Text('${e['app_state'] ?? 'n/a'}'),
                    labelStyle: const TextStyle(color: Colors.white),
                    backgroundColor: _stateColor(scheme, e['app_state']),
                    side: BorderSide.none,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
