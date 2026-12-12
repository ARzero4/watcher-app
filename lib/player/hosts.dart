// What each host was like lately: how long it took to answer, how fast films came from it, and
// whether it failed. Kept between films and starts, fading over a day, so the next episode
// doesn't start on a host that just failed the last one, and starts with what's known.
import 'dart:async';
import 'dart:math';

import 'opened_file.dart' show onDevice;
import 'probe.dart';
import 'prefs.dart';

class HostRecord {
  HostRecord({
    this.speed,
    this.waitMs,
    this.fails = 0,
    required this.at,
    this.startMs,
    this.stalls,
    Map<String, double>? steps,
  }) : steps = steps ?? {};

  // Bytes a second, and milliseconds to answer, each a running average.
  double? speed;
  double? waitMs;
  // From films played from it (health.dart): milliseconds from Play to the first picture, and
  // the share of the watch spent stopped to load, each a running average.
  double? startMs;
  double? stalls;
  // The steps of that wait, each a running average of milliseconds from Play (health.dart's
  // PlayHealth.steps): the list of copies in, the race won, the lane open, the player opened, the
  // first frame. What makes a start slow on this host.
  final Map<String, double> steps;
  // Failures in a row; an answer that came puts it back to none.
  int fails;
  DateTime at;

  Map<String, Object?> toJson() => {
    'speed': speed,
    'wait': waitMs,
    'fails': fails,
    'at': at.millisecondsSinceEpoch,
    'start': ?startMs,
    'stalls': ?stalls,
    if (steps.isNotEmpty) 'steps': steps,
  };

  static HostRecord? fromJson(Object? j) {
    if (j is! Map) return null;
    final at = j['at'];
    if (at is! int) return null;
    return HostRecord(
      speed: (j['speed'] as num?)?.toDouble(),
      waitMs: (j['wait'] as num?)?.toDouble(),
      fails: (j['fails'] as num?)?.toInt() ?? 0,
      at: DateTime.fromMillisecondsSinceEpoch(at),
      startMs: (j['start'] as num?)?.toDouble(),
      stalls: (j['stalls'] as num?)?.toDouble(),
      steps: {
        if (j['steps'] case final Map m)
          for (final e in m.entries)
            if (e.key is String && e.value is num) e.key as String: (e.value as num).toDouble(),
      },
    );
  }
}

class Hosts {
  Hosts([this.prefs, DateTime Function()? clock]) : now = clock ?? DateTime.now {
    final saved = prefs?.values['hosts'];
    if (saved is Map) {
      for (final e in saved.entries) {
        final r = HostRecord.fromJson(e.value);
        if (r != null && fresh(r)) _known[e.key as String] = r;
      }
    }
  }

  final PlayerPrefs? prefs;
  final DateTime Function() now;
  final _known = <String, HostRecord>{};

  // What the fast lane learned of a host (fast_lane.dart), for the address a link lands on: how
  // fast it brought films lately (bytes a second), and how many connections it allows at once
  // (one that refused more, as pixeldrain's max_concurrent_downloads does). Set by the lane; null
  // where it says nothing, and then the records here and the tests stand alone.
  static double? Function(Uri)? laneSpeed;
  static int? Function(Uri)? laneLimit;

  // Forgotten after a day: a host's trouble is usually over by then, and a phone moves between
  // networks.
  static const keep = Duration(hours: 24);
  // Failures this recent, two in a row, put a host's copies after the others.
  static const troubleFor = Duration(minutes: 30);
  static const _most = 200;

  bool fresh(HostRecord r) => now().difference(r.at) < keep;

  // A debrid service's host: it bans an account read over many connections, or from two places
  // at once, so the fast lane keeps to a few connections there and reads deep instead, and an
  // expired link is asked for again rather than retried.
  static bool debrid(String url) {
    final host = hostOf(url);
    if (host == null) return false;
    return _debrid.any((d) => host == d || host.endsWith('.$d'));
  }

  static const _debrid = [
    'real-debrid.com',
    'rdeb.io',
    'rdb.so',
    'alldebrid.com',
    'debrid.it',
    'premiumize.me',
    'debrid-link.com',
    'debrid-link.fr',
    'torbox.app',
    'offcloud.com',
    'easydebrid.com',
  ];

  // A file on this device (a download, or one Android handed over as fd://N) has no host.
  static String? hostOf(String url) {
    if (onDevice(url)) return null;
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasAuthority) return null;
    return uri.host.toLowerCase();
  }

  // Records are kept by where a link lands (probe.dart's linkLanding): an add-on's address
  // (hubcloud) sends some links to pixeldrain and others to R2, each with a record of its own.
  // A link not seen to land anywhere yet goes by its own host, and so do records from before.
  static String? _keyOf(String url) {
    final landed = onDevice(url) ? null : linkLanding(url);
    return landed != null && landed.host.isNotEmpty ? landed.host.toLowerCase() : hostOf(url);
  }

  HostRecord? of(String url) {
    final key = _keyOf(url), host = hostOf(url);
    for (final k in {?key, ?host}) {
      final r = _known[k];
      if (r != null && fresh(r)) return r;
    }
    return null;
  }

  // A host that failed twice in a row lately.
  bool troubled(String url) {
    final r = of(url);
    return r != null && r.fails >= 2 && now().difference(r.at) < troubleFor;
  }

  HostRecord? _touch(String url) {
    final host = _keyOf(url);
    if (host == null) return null;
    final r = _known[host];
    final record = r != null && fresh(r) ? r : HostRecord(at: now());
    record.at = now();
    _known[host] = record;
    return record;
  }

  static double _blend(double? before, double seen) =>
      before == null ? seen : before * 0.6 + seen * 0.4;

  // What asking the host for a copy came to.
  void heard(String url, HostAnswer a) {
    if (!a.answered && !a.trouble) return;
    final r = _touch(url);
    if (r == null) return;
    if (a.trouble) {
      r.fails++;
    } else {
      r.fails = 0;
      if (a.waited != null) r.waitMs = _blend(r.waitMs, a.waited!.inMilliseconds.toDouble());
    }
    _save();
  }

  // How fast a film came from the host, from a speed test or a film playing.
  void measured(String url, double bytesPerSecond) {
    if (!bytesPerSecond.isFinite || bytesPerSecond <= 0) return;
    final r = _touch(url);
    if (r == null) return;
    r.fails = 0;
    r.speed = _blend(r.speed, bytesPerSecond);
    _save();
  }

  // How a film went on this host, as the player measured it (health.dart): how long it took to
  // show its first picture, the share of the watch it spent stopped to load, and how fast it
  // came. Fed in as the player leaves a copy, so the next film ranks hosts by how they played.
  // [steps]: how long each step of the start took, from Play (health.dart's PlayHealth.steps).
  void played(
    String url, {
    Duration? firstPicture,
    double? stallShare,
    double? speed,
    Map<String, Duration> steps = const {},
  }) {
    final r = _touch(url);
    if (r == null) return;
    if (firstPicture != null) {
      r.startMs = _blend(r.startMs, firstPicture.inMilliseconds.toDouble());
    }
    for (final e in steps.entries) {
      r.steps[e.key] = _blend(r.steps[e.key], e.value.inMilliseconds.toDouble());
    }
    if (stallShare != null && stallShare.isFinite) r.stalls = _blend(r.stalls, stallShare);
    if (speed != null && speed.isFinite && speed > 0) r.speed = _blend(r.speed, speed);
    _save();
  }

  // A film got stuck on this host.
  void stuck(String url) {
    final r = _touch(url);
    if (r == null) return;
    r.fails++;
    _save();
  }

  // Written a moment after the last change: a list's checks all come back at once.
  Timer? _saving;

  void _save() {
    if (prefs == null) return;
    _saving?.cancel();
    _saving = Timer(const Duration(seconds: 2), _write);
  }

  void _write() {
    final p = prefs;
    if (p == null) return;
    // The most recent ones, so the file stays small.
    final recent = _known.entries.where((e) => fresh(e.value)).toList()
      ..sort((a, b) => b.value.at.compareTo(a.value.at));
    p.set({
      'hosts': {for (final e in recent.take(_most)) e.key: e.value.toJson()},
    });
  }

  // Copies on hosts in trouble go after the rest, in the order they were in; the rest keep
  // theirs. [first] stays first, whatever its host (a copy picked by hand, or on this device).
  List<T> order<T>(List<T> copies, String Function(T) urlOf, {int first = 0}) {
    final keep = min(first, copies.length);
    final head = copies.sublist(0, keep);
    final rest = copies.sublist(keep);
    return [
      ...head,
      ...rest.where((c) => !troubled(urlOf(c))),
      ...rest.where((c) => troubled(urlOf(c))),
    ];
  }
}
