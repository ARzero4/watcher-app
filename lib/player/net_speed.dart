// How fast films arrive on this connection, in bytes a second, shown beside the quality lists as
// "Speed: 42 Mbps" so a copy can be chosen by the bitrate it needs against the bitrate possible.
// Three things feed it: a short test against the hosts on offer when a list opens, the player
// while a film arrives, and downloads while they run. The last value carries over between starts.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'prefs.dart';
import 'streams.dart';

class NetSpeed extends ChangeNotifier {
  NetSpeed(this.prefs) {
    final saved = prefs.number('netSpeed');
    if (saved > 0) value = saved;
  }

  final PlayerPrefs prefs;
  double? value;
  bool testing = false;
  DateTime _tested = DateTime(2000);
  Future<void>? _test;

  // How long a test reads from each host, and the most it takes from it over all its connections
  // together, so a phone on mobile data spends a few megabytes at most.
  static const _window = Duration(milliseconds: 2500);
  static const _most = 6 * 1024 * 1024;
  // A test is redone when a list opens after this long, as a phone moves between networks.
  static const _fresh = Duration(minutes: 2);

  // "42 Mbps", or null when nothing has been measured.
  String? get label {
    final v = value;
    if (v == null) return testing ? 'Speed: testing…' : null;
    final mbps = v * 8 / 1e6;
    return 'Speed: ${mbps.toStringAsFixed(mbps < 10 ? 1 : 0)} Mbps';
  }

  // A reading from a film playing or a download running. Those only show what was asked of the
  // connection, never more than it can do, so only a faster one changes the value; a slower
  // connection shows up at the next test.
  void saw(double bytesPerSecond) {
    if (!bytesPerSecond.isFinite || bytesPerSecond <= 0) return;
    final before = value;
    if (before != null && bytesPerSecond <= before) return;
    value = bytesPerSecond;
    // Written only on a clear change: downloads report every second.
    if (before == null || bytesPerSecond > before * 1.15) prefs.set({'netSpeed': bytesPerSecond});
    notifyListeners();
  }

  // Reads from the first two web copies on offer at once and keeps the fastest: what one stream
  // can bring in. Torrents and live playlists can't be timed this way. A test [alongside] a film
  // playing shares the line with it, so it reads low: it only ever raises the speed.
  Future<void> test(Iterable<Stream> streams, {Duration fresh = _fresh, bool alongside = false}) {
    if (DateTime.now().difference(_tested) < fresh) return Future.value();
    return _test ??= _run(streams, alongside: alongside).whenComplete(() => _test = null);
  }

  // While a page showing the speed is open, it's measured again every few seconds, so it shows
  // the connection as it is now, up or down. A shorter, lighter test than the first: one host,
  // at most 4 MB, so an open list costs a phone about 1 MB a second at most.
  final _watchers = <Object, Iterable<Stream> Function()>{};
  Timer? _again;

  void keepTesting(Object who, Iterable<Stream> Function() hosts) {
    _watchers[who] = hosts;
    unawaited(test(hosts()));
    _again ??= Timer.periodic(const Duration(seconds: 4), (_) {
      final asked = _watchers.values.lastOrNull;
      if (asked != null && _test == null) {
        _test = _run(asked(), quick: true).whenComplete(() => _test = null);
      }
    });
  }

  void stopTesting(Object who) {
    _watchers.remove(who);
    if (_watchers.isNotEmpty) return;
    _again?.cancel();
    _again = null;
  }

  // The host that measured fastest last; the quick tests start there.
  String? _best;

  Future<void> _run(Iterable<Stream> streams, {bool quick = false, bool alongside = false}) async {
    final web = streams.where((s) => s.kind == 'file' && s.url.startsWith('http')).toList();
    if (web.isEmpty) return;
    testing = value == null;
    notifyListeners();
    var fastest = 0.0;
    if (quick) {
      // One host at a time, the fastest one first, moving on when one gives no answer, so a slow
      // or silent host doesn't leave the speed where it was.
      final hosts = [
        ...web.where((s) => s.url == _best),
        ...web.where((s) => s.url != _best),
      ].take(3);
      for (final s in hosts) {
        final seen = await _time(
          s,
          window: const Duration(milliseconds: 1500),
          most: 4 * 1024 * 1024,
        );
        if (seen != null) {
          fastest = seen;
          break;
        }
      }
    } else {
      final hosts = web.take(2).toList();
      final found = await Future.wait(hosts.map(_time));
      for (final (i, seen) in found.indexed) {
        if (seen != null && seen > fastest) {
          fastest = seen;
          _best = hosts[i].url;
        }
      }
    }
    testing = false;
    // A test that found nothing waits as long as one that did, so a host that doesn't answer
    // isn't asked again every few seconds.
    if (!quick) _tested = DateTime.now();
    final before = value;
    if (fastest > 0 && !(alongside && before != null && fastest <= before)) {
      value = fastest;
      prefs.set({'netSpeed': fastest});
    }
    notifyListeners();
  }

  // Hosts often cap each connection, and the player reads over several at once (the fast lane),
  // so the test does too: this many connections to different stretches of the file, their bytes
  // added up. One connection alone would show the cap, not the line.
  static const _connections = 6;

  // Bytes a second from one host over several connections, timed from the first byte so the wait
  // for an answer doesn't count. Null when too little arrived to tell. [most] is for all the
  // connections together: each asks for its share, and all stop once that much has come.
  static Future<double?> _time(Stream s, {Duration window = _window, int most = _most}) async {
    final http = HttpClient()
      ..connectionTimeout = const Duration(seconds: 4)
      ..maxConnectionsPerHost = _connections
      ..userAgent = 'libmpv';
    final clock = Stopwatch();
    var bytes = 0;
    final share = (most / _connections).ceil();
    final done = Completer<void>();
    void stop() {
      if (!done.isCompleted) done.complete();
    }

    Future<void> one(int k) async {
      try {
        final request = await http.getUrl(Uri.parse(s.url));
        s.headers.forEach(request.headers.set);
        request.headers.set(HttpHeaders.rangeHeader, 'bytes=${k * share}-${(k + 1) * share - 1}');
        final response = await request.close().timeout(const Duration(seconds: 4));
        if (response.statusCode != 200 && response.statusCode != 206) {
          unawaited(response.drain<void>().catchError((Object _) {}));
          return;
        }
        await for (final chunk in response) {
          if (done.isCompleted) break;
          if (!clock.isRunning) {
            clock.start();
          } else {
            bytes += chunk.length;
          }
          // Enough time, or enough bytes over all the connections; a host that ignores ranges
          // sends the whole film to each, and this stops that too.
          if (clock.elapsed >= window || bytes >= most) stop();
        }
      } on Object {
        // This connection tells nothing; the others still count.
      }
    }

    try {
      final all = Future.wait([for (var k = 0; k < _connections; k++) one(k)]).whenComplete(stop);
      await done.future.timeout(window + const Duration(seconds: 5), onTimeout: () {});
      clock.stop();
      unawaited(all.catchError((Object _) => <void>[]));
      final seconds = clock.elapsedMicroseconds / 1e6;
      // A fast line brings the whole sample in a blink, which still counts.
      if (bytes < 64 * 1024 || seconds <= 0) return null;
      return bytes / seconds;
    } on Object {
      return null;
    } finally {
      http.close(force: true);
    }
  }
}
