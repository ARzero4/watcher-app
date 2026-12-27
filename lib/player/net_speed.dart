// How fast films arrive on this connection, in bytes a second, shown beside the quality lists as
// "Speed: 42 Mbps" so a copy can be chosen by the bitrate it needs against the bitrate possible.
// Three things feed it: a short test against the hosts on offer when a list opens, the player
// while a film arrives, and downloads while they run. It's kept per network (each Wi-Fi, mobile
// data; one on a computer), so a phone that moves to a slow network doesn't carry the fast one's
// speed with it, and an old reading counts for less as it ages. It carries over between starts.
import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'fast_lane.dart' show accountOf;
import 'hosts.dart';
import 'lane_worker.dart';
import 'prefs.dart';
import 'streams.dart';

// The network this device is on, as Android tells it (lib/android/host.dart): a short name for
// it with nothing in it that says where (a hash of its gateway and name servers; Wi-Fi's own
// name needs the location permission), whether Android counts it as metered, and its own
// estimate of the speed down, in bytes a second. A computer is always on one network, 'here'.
// [dataSaver]: Android's Data Saver is on for Watcher on this metered network, so Watcher uses as
// little data as it can (as on mobile data, at its smallest).
class NetworkNow {
  const NetworkNow({
    this.key = 'here',
    this.metered = false,
    this.down,
    this.known = false,
    this.dataSaver = false,
  });

  final String key;
  final bool metered;
  final double? down;
  // Said by the system, rather than assumed.
  final bool known;
  final bool dataSaver;

  bool get mobile => key.startsWith('mobile');

  @override
  bool operator ==(Object other) =>
      other is NetworkNow &&
      other.key == key &&
      other.metered == metered &&
      other.down == down &&
      other.known == known &&
      other.dataSaver == dataSaver;

  @override
  int get hashCode => Object.hash(key, metered, down, known, dataSaver);
}

// Under Data Saver, the sharpest picture worth fetching: a phone's screen shows 720p well, at
// about half the data of 1080p.
const saverHeight = 720;

// The screen height "Best for you" aims at: the screen's own, or under Data Saver no more than
// [saverHeight], so smaller copies come first.
int? aimFor(int? screen, {required bool dataSaver}) =>
    dataSaver ? min(screen ?? saverHeight, saverHeight) : screen;

final network = ValueNotifier<NetworkNow>(const NetworkNow());

// Whether Data Saver is on for Watcher now, telling its listeners only when that changes.
final ValueListenable<bool> dataSaverOn = _DataSaver();

class _DataSaver extends ChangeNotifier implements ValueListenable<bool> {
  _DataSaver() : _was = network.value.dataSaver {
    network.addListener(() {
      if (network.value.dataSaver == _was) return;
      _was = !_was;
      notifyListeners();
    });
  }

  bool _was;

  @override
  bool get value => network.value.dataSaver;
}

typedef _Reading = ({double v, DateTime at});

class NetSpeed extends ChangeNotifier {
  NetSpeed(
    this.prefs, [
    this.hosts,
    DateTime Function()? clock,
    ValueListenable<NetworkNow>? on,
    String? Function()? playing,
  ]) : now = clock ?? DateTime.now,
       on = on ?? network,
       playing = playing ?? (() => Lane.shared.playingUrl) {
    final saved = prefs.values['netSpeeds'];
    if (saved is Map) {
      for (final e in saved.entries) {
        final r = e.value;
        if (e.key is String && r is Map && r['v'] is num && r['at'] is int) {
          _known[e.key as String] = (
            v: (r['v'] as num).toDouble(),
            at: DateTime.fromMillisecondsSinceEpoch(r['at'] as int),
          );
        }
      }
    } else {
      // Kept before there was one per network: it counts for this computer's one.
      final old = prefs.number('netSpeed');
      if (old > 0) _known['here'] = (v: old, at: now());
    }
    this.on.addListener(_moved);
    // The lane keeps what it learns of hosts for each network (FastLane.setNetwork).
    Lane.shared.onNetwork(this.on.value.key);
  }

  final PlayerPrefs prefs;
  // Each host's own speed is kept there too, from every test.
  final Hosts? hosts;
  final DateTime Function() now;
  final ValueListenable<NetworkNow> on;
  // The copy a film plays from now (its own address), or null with none playing. A test beside a
  // film shares its line, so it can only raise the speed; it leaves that copy, and others on its
  // debrid account, alone; and on metered data the first test is all.
  final String? Function() playing;
  final _known = <String, _Reading>{};
  bool testing = false;
  DateTime _tested = DateTime(2000);
  Future<void>? _test;

  // How long a test reads from each host, and the most it takes from it over all its connections
  // together, so a phone on mobile data spends a few megabytes at most.
  static const _window = Duration(milliseconds: 2500);
  static const _most = 6 * 1024 * 1024;
  // A test is redone when a list opens after this long, as a phone moves between networks.
  static const _fresh = Duration(minutes: 2);
  // An old reading fades: every six hours it goes half the way down to half of what it was, and
  // after a week it's forgotten. Networks change through the day; a test soon puts it right.
  static const _halfLife = Duration(hours: 6);
  static const _forget = Duration(days: 7);
  // The first moments of a read show the connection getting going, not its speed.
  static const _warmUp = Duration(milliseconds: 300);

  // Another network: its own speed, and a test when a list next opens.
  void _moved() {
    Lane.shared.onNetwork(on.value.key);
    _tested = DateTime(2000);
    notifyListeners();
  }

  // The speed on this network, faded by its age; null when nothing has been measured here. On
  // mobile data with nothing measured yet, half of what the system estimates.
  double? get value {
    final r = _known[on.value.key];
    if (r != null) {
      // A reading from the future (the clock was put back) counts as new, not as more than it was.
      var age = now().difference(r.at);
      if (age.isNegative) age = Duration.zero;
      if (age <= _forget) {
        final halves = age.inMinutes / _halfLife.inMinutes;
        return r.v * (0.5 + 0.5 * pow(0.5, halves));
      }
    }
    final down = on.value.down;
    return on.value.mobile && down != null && down > 0 ? down / 2 : null;
  }

  void _set(double v, {bool save = true}) {
    _known[on.value.key] = (v: v, at: now());
    if (save) _save();
    notifyListeners();
  }

  void _save() {
    final recent = _known.entries.toList()..sort((a, b) => b.value.at.compareTo(a.value.at));
    prefs.set({
      'netSpeeds': {
        for (final e in recent.take(20))
          e.key: {'v': e.value.v, 'at': e.value.at.millisecondsSinceEpoch},
      },
    });
  }

  // "42 Mbps", or null when nothing has been measured.
  String? get label {
    final v = value;
    if (v == null) return testing ? 'Speed: testing…' : null;
    final mbps = v * 8 / 1e6;
    return 'Speed: ${mbps.toStringAsFixed(mbps < 10 ? 1 : 0)} Mbps';
  }

  // A reading from a film playing or a download running. Those only show what was asked of the
  // connection, never more than it can do, so only a faster one changes the value; a slower
  // connection shows up at the next test, or when the fast lane runs flat out ([flatOut]).
  void saw(double bytesPerSecond) {
    if (!bytesPerSecond.isFinite || bytesPerSecond <= 0) return;
    final before = value;
    if (before != null && bytesPerSecond <= before) return;
    // Written only on a clear change: downloads report every second.
    _set(bytesPerSecond, save: before == null || bytesPerSecond > before * 1.15);
  }

  // A saturated origin still only proves a lower bound of network capacity.
  void flatOut(double bytesPerSecond) {
    saw(bytesPerSecond);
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
    unawaited(test(hosts()));
    // Under Data Saver the first test is all: the speed isn't measured again and again. Nor
    // beside a film on metered data, where each test costs data the film may need.
    if (on.value.dataSaver || (playing() != null && _metered)) return;
    _watchers[who] = hosts;
    _again ??= Timer.periodic(const Duration(seconds: 4), (_) {
      final asked = _watchers.values.lastOrNull;
      // Data Saver turned on while the page is open stops the tests too.
      if (asked == null || _test != null || on.value.dataSaver) return;
      if (playing() != null && _metered) return;
      _test = _run(asked(), quick: true).whenComplete(() => _test = null);
    });
  }

  // Data costs on this network (as best_copies' meteredNow, without the app's own Wi-Fi check).
  bool get _metered => on.value.dataSaver || on.value.metered || on.value.mobile;

  void stopTesting(Object who) {
    _watchers.remove(who);
    if (_watchers.isNotEmpty) return;
    _again?.cancel();
    _again = null;
  }

  // The host that measured fastest last; the quick tests start there.
  String? _best;

  Future<void> _run(Iterable<Stream> streams, {bool quick = false, bool alongside = false}) async {
    final networkKey = on.value.key;
    final film = playing();
    alongside = alongside || film != null;
    final busy = film == null ? null : _accountOf(film);
    final web = streams
        .where((s) => s.kind == 'file' && !s.live && s.url.startsWith('http'))
        // Not the copy playing, whose connections are the film's, nor another on its debrid
        // account, which counts every connection together.
        .where((s) => s.url != film && (busy == null || _accountOf(s.url) != busy))
        .toList();
    if (web.isEmpty) return;
    testing = value == null;
    notifyListeners();
    var fastest = 0.0;
    final origins = <String>{};
    final candidates = [
      ...web.where((s) => s.url == _best),
      ...web.where((s) => s.url != _best),
    ].where((s) {
      final uri = Uri.tryParse(s.url);
      return uri != null && origins.add(uri.origin);
    }).toList();
    if (quick) {
      // One host at a time, the fastest one first, moving on when one gives no answer, so a slow
      // or silent host doesn't leave the speed where it was.
      final hosts = candidates.take(_metered ? 1 : 3);
      for (final s in hosts) {
        final seen = await _time(
          s,
          window: const Duration(milliseconds: 1500),
          most: 4 * 1024 * 1024,
        );
        if (seen != null) {
          // A reading that shared the line with a film isn't the host's own.
          if (on.value.key != networkKey) break;
          if (!alongside && !seen.atLeast) this.hosts?.measured(s.url, seen.speed);
          fastest = seen.speed;
          break;
        }
      }
    } else {
      for (final host in candidates.take(_metered ? 1 : 2)) {
        final seen = await _time(host);
        if (on.value.key != networkKey) break;
        if (seen == null) continue;
        if (!alongside && !seen.atLeast) this.hosts?.measured(host.url, seen.speed);
        if (seen.speed > fastest) {
          fastest = seen.speed;
          _best = host.url;
        }
      }
    }
    testing = false;
    // A test that found nothing waits as long as one that did, so a host that doesn't answer
    // isn't asked again every few seconds.
    if (on.value.key != networkKey) {
      notifyListeners();
      return;
    }
    if (!quick) _tested = DateTime.now();
    final before = value;
    // Alongside a film, or ended at its byte limit at once (the line may be faster still), a
    // reading is a floor: it only raises the speed.
    // Source probes measure attainable throughput, not the ISP capacity.
    if (fastest > 0 && (before == null || fastest > before)) {
      _set(fastest);
    } else {
      notifyListeners();
    }
  }

  // Hosts often cap each connection, and the player reads over several at once (the fast lane),
  // so the test does too: this many connections to different stretches of the file, their bytes
  // added up. One connection alone would show the cap, not the line.
  static const _connections = 6;

  static String? _accountOf(String url) {
    final uri = Uri.tryParse(url);
    return uri == null ? null : accountOf(uri);
  }

  // A debrid account counts every connection to it, and bans one that opens too many: a test's
  // connections to one are counted with the lane's (Lane.borrow), as many as it has room for, and
  // a copy on an account the lane has full (a film, a copy got ready, checks) isn't tested.
  // Tests choose their own.
  static Future<int> Function(String account, int want) borrow = Lane.shared.borrow;
  static void Function(String account, int n) giveBack = Lane.shared.giveBack;

  // Bytes a second from one host over several connections, timed from the first byte so the wait
  // for an answer doesn't count, and leaving out the first moments while the connections get
  // going. Null when too little arrived to tell. [atLeast]: the test reached [most] before it got
  // past those moments, so the line may be faster than that. [most] is for all the connections together:
  // each asks for its share, and all stop once that much has come. Read from a third of the way
  // in when the size is known: the start of a file is often kept close to hand by the host, and
  // the middle is what a film plays from.
  static Future<({double speed, bool atLeast})?> _time(
    Stream s, {
    Duration window = _window,
    int most = _most,
  }) async {
    // A debrid account bans one that opens many connections at once: as few as the lane uses,
    // and only those it has room for beside what the lane has open on it.
    final account = _accountOf(s.url);
    final connections = account == null ? _connections : await borrow(account, 3);
    if (connections <= 0) return null;
    final http = HttpClient()
      ..connectionTimeout = const Duration(seconds: 4)
      ..autoUncompress = false
      ..maxConnectionsPerHost = connections
      ..userAgent = 'libmpv';
    final clock = Stopwatch();
    var bytes = 0, warmBytes = 0;
    Duration? warmAt;
    final share = (most / connections).ceil();
    final size = s.bytes;
    final from = size != null && size > most * 4 ? size ~/ 3 : 0;
    final done = Completer<void>();
    final firstRange = Completer<bool>();
    var nonRange = false;
    int? total;
    void stop() {
      if (!done.isCompleted) done.complete();
    }

    Future<void> one(int k) async {
      try {
        final start = from + k * share;
        if (total != null && start >= total!) return;
        final end = total == null ? start + share - 1 : min(start + share - 1, total! - 1);
        final request = await http.getUrl(Uri.parse(s.url));
        s.headers.forEach(request.headers.set);
        request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
        request.headers.set(HttpHeaders.rangeHeader, 'bytes=$start-$end');
        final response = await request.close().timeout(const Duration(seconds: 4));
        var remaining = most;
        if (response.statusCode == 206) {
          final range = RegExp(r'^bytes (\d+)-(\d+)/(\d+)$')
              .firstMatch(response.headers.value(HttpHeaders.contentRangeHeader) ?? '');
          final a = int.tryParse(range?[1] ?? '');
          final b = int.tryParse(range?[2] ?? '');
          final size = int.tryParse(range?[3] ?? '');
          if (a != start || b == null || size == null || b < start ||
              b != min(end, size - 1) || (total != null && size != total) ||
              (response.contentLength >= 0 && response.contentLength != b - start + 1)) {
            await response.listen((_) {}).cancel();
            return;
          }
          total = size;
          remaining = b - start + 1;
          if (k == 0) firstRange.complete(true);
        } else if (response.statusCode == 200 && k == 0) {
          // The origin ignored Range. Measure one bounded connection, not six
          // copies of the same opening bytes, and never call it the host ceiling.
          nonRange = true;
          firstRange.complete(false);
        } else {
          await response.listen((_) {}).cancel();
          return;
        }
        await for (final chunk in response) {
          if (done.isCompleted) break;
          if (!clock.isRunning) clock.start();
          final useful = min(chunk.length, min(remaining, most - bytes));
          bytes += useful;
          remaining -= useful;
          if (warmAt == null && clock.elapsed >= _warmUp) {
            warmAt = clock.elapsed;
            warmBytes = bytes;
          }
          if (clock.elapsed >= window || bytes >= most) stop();
          if (remaining <= 0) break;
        }
      } on Object {
        // This connection tells nothing; the others still count.
      } finally {
        if (k == 0 && !firstRange.isCompleted) firstRange.complete(false);
      }
    }

    try {
      final first = one(0);
      final parallel = await firstRange.future.timeout(
        const Duration(seconds: 5), onTimeout: () => false,
      );
      final all = Future.wait([
        first,
        if (parallel)
          for (var k = 1; k < connections; k++) one(k),
      ]).whenComplete(stop);
      await done.future.timeout(window + const Duration(seconds: 5), onTimeout: () {});
      clock.stop();
      unawaited(all.catchError((Object _) => <void>[]));
      final took = clock.elapsed;
      // A fast line brings the whole sample in a blink, which still counts.
      if (bytes < 64 * 1024 || took <= Duration.zero) return null;
      final w = warmAt;
      final warm =
          w != null &&
          took - w >= const Duration(milliseconds: 100) &&
          bytes - warmBytes >= 64 * 1024;
      final speed = warm
          ? (bytes - warmBytes) / ((took - w).inMicroseconds / 1e6)
          : bytes / (took.inMicroseconds / 1e6);
      // Ended at its byte limit before it got past the warm-up: only a floor.
      return (speed: speed, atLeast: nonRange || bytes >= most);
    } on Object {
      return null;
    } finally {
      http.close(force: true);
      if (account != null) giveBack(account, connections);
    }
  }
}
