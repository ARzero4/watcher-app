// Asks GitHub, at most once a day, whether a newer Watcher has been released, so the app can
// show a small "A new version is ready" notice that opens the release page. It never downloads
// or installs anything itself.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// This build's version. Release builds get it from the tag through
/// `--dart-define=WATCHER_VERSION=x.y.z` (the release workflow checks the tag matches
/// pubspec.yaml); the fallback must equal pubspec.yaml's version, which a test checks.
const appVersion = String.fromEnvironment('WATCHER_VERSION', defaultValue: '1.0.0');

const latestRelease = 'https://api.github.com/repos/ARzero4/watcher-releases/releases/latest';
const releasesPage = 'https://github.com/ARzero4/watcher-releases/releases';

/// Fetches [uri] and returns the status code and body. Swapped for a fake in tests.
typedef Fetch = Future<({int status, String body})> Function(Uri uri);

class UpdateNotice {
  const UpdateNotice(this.version, this.page);

  /// The newer version, without a leading "v", such as "1.2.0".
  final String version;

  /// Its release page on GitHub, to open in the browser.
  final Uri page;

  @override
  bool operator ==(Object other) =>
      other is UpdateNotice && other.version == version && other.page == page;

  @override
  int get hashCode => Object.hash(version, page);

  @override
  String toString() => 'UpdateNotice($version, $page)';
}

class UpdateCheck {
  UpdateCheck({
    this.stateFile,
    Fetch? fetch,
    this.current = appVersion,
    DateTime Function()? now,
    this.every = const Duration(days: 1),
  }) : _fetch = fetch ?? _httpFetch,
       _now = now ?? DateTime.now;

  final String current;
  final Duration every;
  final Fetch _fetch;
  final DateTime Function() _now;
  /// Where the last answer is kept; defaults to the app's support folder.
  File? stateFile;

  /// The newer version waiting, or null. The notice listens to this.
  final available = ValueNotifier<UpdateNotice?>(null);

  /// Looks for a newer release. Asks GitHub only if the last attempt is older than [every];
  /// otherwise reuses the last answer, so the notice stays up across restarts without asking
  /// again. Never throws: any failure just means no notice this time.
  Future<UpdateNotice?> run() async {
    try {
      final file = stateFile ??= File(
        '${(await getApplicationSupportDirectory()).path}/update-check.json',
      );
      final state = await _read(file);
      final checked = DateTime.tryParse(state['checked'] as String? ?? '');
      String? latest = state['latest'] as String?;
      String? page = state['page'] as String?;
      final now = _now();
      if (checked == null || now.difference(checked) >= every || now.isBefore(checked)) {
        // Counted as soon as it is tried, so a failing check doesn't repeat on every start.
        state['checked'] = now.toUtc().toIso8601String();
        await _write(file, state);
        final answer = await _fetch(Uri.parse(latestRelease)).timeout(const Duration(seconds: 15));
        if (answer.status == 200) {
          final release = jsonDecode(answer.body) as Map<String, dynamic>;
          latest = _clean(release['tag_name'] as String? ?? '');
          page = release['html_url'] as String?;
          state
            ..['latest'] = latest
            ..['page'] = page;
          await _write(file, state);
        }
      }
      return available.value = _notice(latest, page, state);
    } catch (_) {
      return available.value;
    }
  }

  /// Hides the notice for this version; it comes back when a still newer one appears.
  Future<void> dismiss() async {
    final shown = available.value;
    if (shown == null) return;
    available.value = null;
    final file = stateFile;
    if (file == null) return;
    try {
      final state = await _read(file)..['dismissed'] = shown.version;
      await _write(file, state);
    } catch (_) {}
  }

  UpdateNotice? _notice(String? latest, String? page, Map<String, dynamic> state) {
    if (latest == null || !isNewer(latest, current)) return null;
    if (state['dismissed'] == latest) return null;
    // Only ever open our own releases page, whatever the answer said.
    final link = Uri.tryParse(page ?? '');
    final ours = link != null &&
        link.scheme == 'https' &&
        link.host == 'github.com' &&
        link.path.startsWith('/ARzero4/watcher-releases/');
    return UpdateNotice(latest, ours ? link : Uri.parse(releasesPage));
  }

  static Future<Map<String, dynamic>> _read(File file) async {
    if (!await file.exists()) return {};
    try {
      return Map<String, dynamic>.from(jsonDecode(await file.readAsString()) as Map);
    } catch (_) {
      return {};
    }
  }

  static Future<void> _write(File file, Map<String, dynamic> state) async {
    await file.parent.create(recursive: true);
    await file.writeAsString(jsonEncode(state));
  }
}

/// "v1.2.3" or "1.2.3+4" -> "1.2.3".
String _clean(String tag) {
  var v = tag.trim();
  if (v.startsWith('v') || v.startsWith('V')) v = v.substring(1);
  return v.split('+').first;
}

/// Whether version [a] is newer than [b]. Compares the dotted numbers; a version with a
/// pre-release part ("1.2.0-beta.1") is older than the same version without one.
bool isNewer(String a, String b) {
  List<int> numbers(String v) =>
      _clean(v).split('-').first.split('.').map((p) => int.tryParse(p) ?? 0).toList();
  final x = numbers(a), y = numbers(b);
  for (var i = 0; i < 3; i++) {
    final p = i < x.length ? x[i] : 0, q = i < y.length ? y[i] : 0;
    if (p != q) return p > q;
  }
  final preA = _clean(a).contains('-'), preB = _clean(b).contains('-');
  return preB && !preA;
}

Future<({int status, String body})> _httpFetch(Uri uri) async {
  final http = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    final request = await http.getUrl(uri);
    request.headers
      ..set(HttpHeaders.acceptHeader, 'application/vnd.github+json')
      ..set(HttpHeaders.userAgentHeader, 'Watcher/$appVersion')
      ..set('X-GitHub-Api-Version', '2022-11-28');
    final response = await request.close();
    final body = await response.transform(utf8.decoder).join();
    return (status: response.statusCode, body: body);
  } finally {
    http.close(force: true);
  }
}
