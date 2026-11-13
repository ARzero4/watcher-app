// The fast lane (fast_lane.dart) on a thread of its own. Every byte of a film passes through the
// lane twice, from the host and then to the player; on the thread that also draws the screen,
// that work and the drawing hold each other up, which shows as stutter on phones. Here the lane
// runs in a background isolate, and the player talks to it by messages. If that thread can't
// start, the lane runs on this one, as before.
import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart' show Listenable;

import 'fast_lane.dart';

export 'fast_lane.dart' show LaneOpen, StreamHint;

typedef LaneSummary = ({int hosts, int connections, int fetching, int ahead});

class Lane {
  Lane._();

  static final shared = Lane._();

  Future<SendPort?>? _worker;
  final _waiting = <int, Completer<Object?>>{};
  var _next = 0;
  int _received = 0;
  int _used = 0;
  LaneSummary? _playing;

  // Bytes brought in from hosts so far, as the lane last said (it says twice a second while it
  // has films, and with every answer).
  int get received => _received;

  // The film playing, for the player's Info panel.
  LaneSummary? get playing => _playing;

  // The film playing is fetched as hard as the lane can (every connection busy) and still holds
  // less than half of what it keeps ahead: what arrives now is the line's own speed, which may
  // be lower than it was. What's held ahead is in bytes, so it's weighed against that many parts.
  bool get flatOut {
    final lane = _playing;
    return lane != null &&
        lane.connections > 0 &&
        lane.fetching >= lane.connections &&
        lane.ahead * 2 < FastLane.ahead * FastLane.part;
  }

  // Bytes brought in since the player last closed: what the film has cost in data.
  int get used => _used;

  Future<SendPort?> get _started => _worker ??= _start();

  // Whether the lane has a thread of its own (for tests and the Info panel).
  Future<bool> get onItsOwnThread async => await _started != null;

  Future<SendPort?> _start() async {
    try {
      // Found here: the folder plugin answers only on this thread.
      final folder = await FastLane.diskFolder();
      final answers = ReceivePort();
      final ready = Completer<SendPort>();
      answers.listen((message) {
        if (message is SendPort) return ready.complete(message);
        final m = message as List<Object?>;
        switch (m[0]) {
          case 'stats':
            _stats(m, 1);
          case 'done':
            _received = m[3] as int;
            _used = m[4] as int;
            _waiting.remove(m[1] as int)?.complete(m[2]);
        }
      });
      await Isolate.spawn(
        _run,
        [answers.sendPort, folder?.path],
        debugName: 'fast lane',
        errorsAreFatal: false,
      );
      return await ready.future.timeout(const Duration(seconds: 10));
    } on Object {
      // No thread of its own: the lane runs here.
      return null;
    }
  }

  void _stats(List<Object?> m, int at) {
    _received = m[at] as int;
    _used = m[at + 1] as int;
    final hosts = m[at + 2] as int?;
    _playing = hosts == null
        ? null
        : (
            hosts: hosts,
            connections: m[at + 3] as int,
            fetching: m[at + 4] as int,
            ahead: m[at + 5] as int,
          );
  }

  Future<Object?> _call(String method, List<Object?> args) async {
    final worker = await _started;
    if (worker == null) return _here(method, args);
    final id = ++_next;
    final answer = _waiting[id] = Completer<Object?>();
    worker.send([id, method, args]);
    return answer.future;
  }

  // Calls with no answer, sent in order with the rest.
  void _tell(String method, List<Object?> args) {
    unawaited(
      _started.then((worker) async {
        if (worker == null) {
          await _here(method, args);
        } else {
          worker.send([0, method, args]);
        }
      }),
    );
  }

  // The lane on this thread, when it has none of its own.
  Future<Object?> _here(String method, List<Object?> args) async {
    final result = await _do(FastLane.shared, method, args);
    _stats(_now(FastLane.shared), 0);
    return result;
  }

  // As FastLane.wrap: the address to play.
  Future<String> wrap(
    String url,
    Map<String, String> headers, {
    List<({String url, Map<String, String> headers})> mirrors = const [],
    ({int total, String? type})? known,
    double? resume,
  }) async => (await open(url, headers, mirrors: mirrors, known: known, resume: resume)).address;

  // As FastLane.open: the address to play, and what the host said to the lane's first request,
  // which is the copy's check (see LaneOpen).
  Future<LaneOpen> open(
    String url,
    Map<String, String> headers, {
    List<({String url, Map<String, String> headers})> mirrors = const [],
    ({int total, String? type})? known,
    double? resume,
  }) async => await _call('open', [url, headers, mirrors, known, resume]) as LaneOpen;

  // As FastLane.warm.
  Future<bool> warm(
    String url,
    Map<String, String> headers, {
    required double fraction,
    required int bytesPerSecond,
    int seconds = 20,
    Duration limit = const Duration(seconds: 25),
  }) async => await _call('warm', [url, headers, fraction, bytesPerSecond, seconds, limit]) as bool;

  // As FastLane.wrapHls: an HLS or DASH stream, offered as one picture and one sound track
  // chosen by [hint].
  Future<String> wrapHls(String url, Map<String, String> headers, {StreamHint? hint}) async =>
      await _call('wrapHls', [url, headers, hint]) as String;

  // The rules for this connection (see [laneRules]), sent again whenever [watch] changes, until
  // the player follows something else.
  void follow(Listenable watch, ({bool full, bool ahead}) Function() rules) {
    _unfollow?.call();
    var said = rules();
    _tell('rules', [said.full, said.ahead]);
    void changed() {
      final now = rules();
      if (now == said) return;
      said = now;
      _tell('rules', [now.full, now.ahead]);
    }

    watch.addListener(changed);
    _unfollow = () => watch.removeListener(changed);
  }

  void Function()? _unfollow;

  void unwarm(String url) => _tell('unwarm', [url]);
  void keepOnly(String address) => _tell('keepOnly', [address]);
  void discard(String address) => _tell('discard', [address]);
  void release() {
    _used = 0;
    _unfollow?.call();
    _unfollow = null;
    _tell('release', const []);
  }
}

// Full speed on Wi-Fi and on a computer (which reports itself as on Wi-Fi); on a phone's mobile
// data only when chosen in Settings, as reading ahead there costs data that may never be watched.
// Loading ahead into the store while paused follows the same rule, when it's on.
({bool full, bool ahead}) laneRules({
  required bool wifi,
  required bool mobileFull,
  required bool loadPaused,
}) {
  final full = wifi || mobileFull;
  return (full: full, ahead: full && loadPaused);
}

// "310 MB used", "1.2 GB used": what a film has cost in data so far; null before anything.
String? dataUsed(int bytes) {
  if (bytes < 1024 * 1024) return null;
  final mb = bytes / (1024 * 1024);
  if (mb < 1000) return '${mb.round()} MB used';
  final gb = mb / 1024;
  return '${gb.toStringAsFixed(gb < 10 ? 1 : 0)} GB used';
}

// What the lane says of itself: bytes in all, bytes for this film, and the film playing.
List<Object?> _now(FastLane lane) {
  final p = lane.playing;
  return [lane.received, lane.used, p?.hosts, p?.connections, p?.fetching, p?.ahead];
}

Future<Object?> _do(FastLane lane, String method, List<Object?> a) async {
  switch (method) {
    case 'open':
      try {
        return await lane.open(
          a[0] as String,
          (a[1] as Map).cast<String, String>(),
          mirrors: (a[2] as List).cast<({String url, Map<String, String> headers})>(),
          known: a[3] as ({int total, String? type})?,
          resume: a[4] as double?,
        );
      } on Object {
        // Read directly instead.
        return (address: a[0] as String, heard: null) as LaneOpen;
      }
    case 'wrapHls':
      try {
        return await lane.wrapHls(
          a[0] as String,
          (a[1] as Map).cast<String, String>(),
          hint: a[2] as StreamHint?,
        );
      } on Object {
        return a[0] as String;
      }
    case 'rules':
      lane.setRules(full: a[0] as bool, ahead: a[1] as bool);
    case 'warm':
      try {
        return await lane.warm(
          a[0] as String,
          (a[1] as Map).cast<String, String>(),
          fraction: a[2] as double,
          bytesPerSecond: a[3] as int,
          seconds: a[4] as int,
          limit: a[5] as Duration,
        );
      } on Object {
        return false;
      }
    case 'unwarm':
      lane.unwarm(a[0] as String);
    case 'keepOnly':
      lane.keepOnly(a[0] as String);
    case 'discard':
      lane.discard(a[0] as String);
    case 'release':
      lane.release();
  }
  return null;
}

// The lane's own thread: answers each call, and says how the film is arriving twice a second
// when that changed. Only while it has films: with none, nothing it says can change, so the
// ticks stop once what it last said is the same twice (after the last film is let go, that's
// said first), and start again with the next call.
void _run(List<Object?> start) {
  final reply = start[0] as SendPort;
  final folder = start[1] as String?;
  FastLane.diskFolder = () async => folder == null ? null : Directory(folder);
  final lane = FastLane.shared;
  final calls = ReceivePort();
  reply.send(calls.sendPort);
  var said = '';
  Timer? ticks;
  void tell() => ticks ??= Timer.periodic(const Duration(milliseconds: 500), (_) {
    final now = _now(lane);
    final key = now.join(',');
    if (key != said) {
      said = key;
      reply.send(['stats', ...now]);
    } else if (lane.films == 0) {
      ticks?.cancel();
      ticks = null;
    }
  });
  calls.listen((message) async {
    final m = message as List<Object?>;
    final id = m[0] as int;
    tell();
    final result = await _do(lane, m[1] as String, m[2] as List<Object?>);
    tell();
    if (id != 0) reply.send(['done', id, result, lane.received, lane.used]);
  });
}
