// The fast lane (fast_lane.dart) on a thread of its own. Every byte of a film passes through the
// lane twice, from the host and then to the player; on the thread that also draws the screen,
// that work and the drawing hold each other up, which shows as stutter on phones. Here the lane
// runs in a background isolate, and the player talks to it by messages. If that thread can't
// start, the lane runs on this one, as before.
import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart' show Listenable;

import '../design/tokens.dart' show lowMemory, onTv;
import 'fast_lane.dart';
import 'hosts.dart';
import 'probe.dart';

export 'fast_lane.dart' show LaneOpen, StreamHint;

typedef LaneSummary = ({int hosts, int connections, int fetching, int ahead});

class Lane {
  Lane._() {
    // The player's records of hosts (hosts.dart) hear what the lane learned of them.
    Hosts.laneSpeed = (uri) => learnedOf(uri)?.speed;
    Hosts.laneLimit = (uri) => learnedOf(uri)?.limit;
  }

  static final shared = Lane._();

  Future<SendPort?>? _worker;
  final _waiting = <int, Completer<Object?>>{};
  var _next = 0;
  int _received = 0;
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

  Future<SendPort?> get _started => _worker ??= _start();

  // Whether the lane has a thread of its own (for tests and the Info panel).
  Future<bool> get onItsOwnThread async => await _started != null;

  Future<SendPort?> _start() async {
    ReceivePort? exits, answers;
    try {
      // Found here: the folder plugin answers only on this thread.
      final folder = await FastLane.diskFolder();
      // Where links were seen to land, kept on this device, for this thread's own judging.
      unawaited(FastLane.loadLandings());
      final calls = answers = ReceivePort();
      final ready = Completer<SendPort>();
      calls.listen((message) {
        if (message is SendPort) return ready.complete(message);
        final m = message as List<Object?>;
        switch (m[0]) {
          case 'stats':
            _stats(m, 1);
          case 'hosts':
            _hosts = (m[1] as Map).cast<String, List<Object?>>();
          case 'done':
            _received = m[3] as int;
            _waiting.remove(m[1] as int)?.complete(m[2]);
        }
      });
      // Its thread ending (it shouldn't) is heard at once: see [_lost].
      final heard = exits = ReceivePort();
      heard.listen((_) {
        heard.close();
        calls.close();
        _lost();
      });
      // A TV or a device short of memory holds fewer parts (FastLane.small), here too, for
      // [flatOut].
      FastLane.small = onTv || lowMemory;
      final isolate = await Isolate.spawn(
        _run,
        [calls.sendPort, folder?.path, _network, FastLane.small],
        debugName: 'fast lane',
        errorsAreFatal: false,
        onExit: heard.sendPort,
      );
      _isolate = isolate;
      return await ready.future.timeout(const Duration(seconds: 10));
    } on Object {
      // No thread of its own: the lane runs here. One that started but never said it was ready
      // is ended, with its ports, rather than left running beside this one.
      _isolate?.kill(priority: Isolate.immediate);
      _isolate = null;
      exits?.close();
      answers?.close();
      final network = _network;
      if (network != null) unawaited(FastLane.setNetwork(network));
      return null;
    }
  }

  // Whether the device moved from one network to another since the lane began.
  static bool _moved(String? before, String now) => before != null && before != now;

  Isolate? _isolate;

  // The lane's thread has ended: every call waiting on it hears so now, rather than each one
  // waiting out its limit (a minute) for an answer that won't come, and the lane runs on this
  // thread from now on, as when its own couldn't start. What it held went with it.
  void _lost() {
    _isolate = null;
    _worker = Future.value(null);
    _playing = null;
    // This thread's lane takes up what was learned of hosts on this network, as the lost one had.
    final network = _network;
    if (network != null) unawaited(FastLane.setNetwork(network));
    final waiting = [..._waiting.values];
    _waiting.clear();
    for (final w in waiting) {
      if (!w.isCompleted) w.completeError(TimeoutException("The lane's thread has stopped"));
    }
  }

  // Development only: the lane's thread is ended, as if it had failed.
  Future<void> stopThread() async {
    await _started;
    _isolate?.kill(priority: Isolate.immediate);
  }

  void _stats(List<Object?> m, int at) {
    _received = m[at] as int;
    final hosts = m[at + 1] as int?;
    _playing = hosts == null
        ? null
        : (
            hosts: hosts,
            connections: m[at + 2] as int,
            fetching: m[at + 3] as int,
            ahead: m[at + 4] as int,
          );
  }

  // A call and its answer. One that hasn't answered within [limit] throws a TimeoutException,
  // and its answer, if it comes later, goes to [late].
  Future<Object?> _call(
    String method,
    List<Object?> args, {
    Duration limit = const Duration(seconds: 60),
    void Function(Object?)? late,
  }) async {
    final worker = await _started;
    final Future<Object?> answer;
    if (worker == null) {
      answer = _here(method, args);
    } else {
      final id = ++_next;
      final waiting = _waiting[id] = Completer<Object?>();
      worker.send([id, method, args]);
      answer = waiting.future;
    }
    try {
      return await answer.timeout(limit);
    } on TimeoutException {
      unawaited(answer.then((a) => late?.call(a), onError: (Object _) {}));
      rethrow;
    }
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

  // What the lane learned of hosts, by address, as its thread last said (every few seconds while
  // it has films): see [learnedOf].
  Map<String, List<Object?>> _hosts = const {};

  // As FastLane.learnedOf: what the lane learned of the host [link] lands on (where it was seen
  // to land, or its own address): how fast films came from it in all lately (bytes a second), the
  // most connections it took at once, and whether more connections added up. Null when nothing
  // was learned of it. Answered at once, from what the lane's thread last said.
  ({double? speed, int? limit, bool? capsEach})? learnedOf(Uri link) {
    if (_isolate == null) return FastLane.learnedOf(link);
    String origin(Uri u) => '${u.scheme}://${u.host}:${u.port}';
    final landed = linkLanding(link.toString()) ?? link;
    final v = _hosts[origin(landed)] ?? _hosts[origin(link)];
    if (v == null || v.length < 3) return null;
    return (speed: (v[0] as num?)?.toDouble(), limit: v[1] as int?, capsEach: v[2] as bool?);
  }

  // As FastLane.open: the address to play, and what the host said to the lane's first request,
  // which is the copy's check (see LaneOpen). One that takes longer than [deadline] (a host that
  // trickles its answer) plays directly instead, and what the lane opened meanwhile is let go.
  // [need]: bytes a second the copy plays at (its size over its length), when known: a host known
  // to bring less opens it in order (the header, the index, where it resumes, one after another).
  Future<LaneOpen> open(
    String url,
    Map<String, String> headers, {
    List<({String url, Map<String, String> headers})> mirrors = const [],
    ({int total, String? type})? known,
    double? resume,
    int? need,
  }) async {
    final LaneOpen opened;
    try {
      opened = await _call(
        'open',
        [url, headers, mirrors, known, resume, need],
        limit: deadline,
        late: (a) {
          final address = (a as LaneOpen?)?.address;
          if (address != null && address != url) discard(address);
        },
      ) as LaneOpen;
    } on TimeoutException {
      return (address: url, heard: null, landed: null);
    }
    // Where its link lands says whether a debrid service counts its connections (accountOf).
    final uri = Uri.tryParse(url);
    if (uri != null && opened.heard?.answered == true) noteLanding(uri, opened.landed ?? uri);
    if (opened.address != url) _urls[opened.address] = url;
    return opened;
  }

  // As FastLane.check: a copy's first-byte check before Play, on the lane's connections and
  // under its budget for a debrid account, which counts the films' connections too. Where its
  // link landed is noted here as well, for this thread's own judging (accountOf).
  Future<HostAnswer> check(
    String url,
    Map<String, String> headers, {
    Duration limit = const Duration(seconds: 6),
  }) async {
    final ({HostAnswer heard, Uri? landed}) answer;
    try {
      answer = await _call('check', [
        url,
        headers,
        limit,
      ], limit: limit + const Duration(seconds: 2)) as ({HostAnswer heard, Uri? landed});
    } on TimeoutException {
      return const HostAnswer(timedOut: true);
    }
    final uri = Uri.tryParse(url), landed = answer.landed;
    if (uri != null && landed != null) noteLanding(uri, landed);
    return answer.heard;
  }

  // As FastLane.borrow: room on a debrid account for connections a speed test opens itself,
  // counted with the lane's until [giveBack]. None when the lane doesn't answer at once.
  Future<int> borrow(String account, int want) async {
    try {
      return await _call(
        'borrow',
        [account, want],
        limit: const Duration(seconds: 2),
        // Room the lane gave after the wait was over is given back, or it'd stay taken.
        late: (n) => giveBack(account, n is int ? n : 0),
      ) as int;
    } on Object {
      return 0;
    }
  }

  void giveBack(String account, int n) {
    if (n > 0) _tell('giveBack', [account, n]);
  }

  // The longest opening a copy may take through the lane before it plays directly instead.
  static Duration deadline = const Duration(seconds: 12);

  // As FastLane.warm. [light]: the copy Play would start on (a title page), only its header, index
  // and where it resumes, kept when the rest doesn't come in time.
  Future<bool> warm(
    String url,
    Map<String, String> headers, {
    required double fraction,
    required int bytesPerSecond,
    int seconds = 20,
    Duration limit = const Duration(seconds: 25),
    ({int total, String? type})? known,
    bool light = false,
  }) async {
    try {
      return await _call(
        'warm',
        [url, headers, fraction, bytesPerSecond, seconds, limit, known, light],
        // Its own limit, and the host's first answer before it.
        limit: limit + const Duration(seconds: 15),
      ) as bool;
    } on TimeoutException {
      return false;
    }
  }

  // As FastLane.wrapHls: an HLS or DASH stream, offered as one picture and one sound track
  // chosen by [hint]. The lane gives up on lists that take too long itself
  // (FastLane.hlsDeadline); past a little more, it plays directly anyway.
  Future<String> wrapHls(String url, Map<String, String> headers, {StreamHint? hint}) async {
    try {
      final address = await _call(
        'wrapHls',
        // Its main list as the race at Play read it, when that was a moment ago.
        [url, headers, hint, takeList(url)],
        limit: deadline + const Duration(seconds: 3),
        late: (a) {
          if (a is String && a != url) discard(a);
        },
      ) as String;
      if (address != url) _urls[address] = url;
      return address;
    } on TimeoutException {
      return url;
    }
  }

  // As FastLane.warmHls: an HLS or DASH stream got ready ahead of Play.
  Future<bool> warmHls(String url, Map<String, String> headers, {StreamHint? hint}) async {
    try {
      return await _call('warmHls', [
        url,
        headers,
        hint,
        takeList(url),
      ], limit: deadline + const Duration(seconds: 3)) as bool;
    } on TimeoutException {
      return false;
    }
  }

  // The copy each lane address plays (its own address), for [playingUrl].
  final _urls = <String, String>{};

  // The copy the player is playing (its own address, not the lane's), from the last [keepOnly],
  // until that player lets go: tests beside it leave it alone, and so do tests on its debrid
  // account. Null while no film plays.
  String? get playingUrl {
    final kept = _kept;
    return kept == null ? null : _urls[kept.address] ?? kept.address;
  }

  // The rules for this connection (see [laneRules]), sent again whenever [watch] changes, until
  // the player follows something else.
  void follow(Listenable watch, ({bool full, bool ahead}) Function() rules) {
    _follows++;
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
  // How many times a player has followed (each load), and the address last kept with how many
  // follows there had been then: while no player has loaded since, that film is the one the
  // player closing played.
  int _follows = 0;
  ({String address, int follows})? _kept;

  // The network the device is on (NetworkNow.key): the lane takes up what it learned of hosts on
  // it before, kept on this device (FastLane.setNetwork). Said once the lane is running, and
  // whenever it changes.
  // A move from one network to another closes the lane's connections (FastLane.networkMoved).
  void onNetwork(String key) {
    if (key == _network) return;
    final moved = _moved(_network, key);
    _network = key;
    if (_worker != null) _tell('network', [key, moved]);
  }

  String? _network;

  void unwarm(String url) => _tell('unwarm', [url]);
  void keepOnly(String address) {
    _kept = (address: address, follows: _follows);
    _urls.removeWhere((a, _) => a != address);
    _tell('keepOnly', [address]);
  }

  void discard(String address) => _tell('discard', [address]);

  // As FastLane.stopOpening: the race at Play went to another copy, and the opens of these
  // still waiting for their host's first answer stop now.
  void stopOpening(Iterable<String> urls) {
    final list = urls.toList();
    if (list.isNotEmpty) _tell('stopOpening', [list]);
  }

  // As FastLane.pictured: the film at [address] shows its first picture.
  void pictured(String address) => _tell('pictured', [address]);

  // A player closing lets go of its own film: [address], the one it last handed the engine,
  // and the one last kept when no other player has loaded since. A copy warmed for the next
  // episode or on a title page stays (each lets go of itself when it isn't taken). With no
  // player loading since, the rules stop following it too.
  void release([String? address]) {
    final kept = _kept;
    final mine = kept != null && kept.follows == _follows;
    final films = {?address, if (mine) kept.address};
    if (mine || (kept != null && kept.address == address)) _kept = null;
    if (mine) {
      _unfollow?.call();
      _unfollow = null;
    }
    _tell('release', [films.toList()]);
  }
}

// Full speed on Wi-Fi and on a computer (which reports itself as on Wi-Fi); on a phone's mobile
// data only when chosen in Settings, as reading ahead there costs data that may never be watched.
// Loading ahead into the store while paused follows the same rule.
({bool full, bool ahead}) laneRules({required bool wifi, required bool mobileFull}) {
  final full = wifi || mobileFull;
  return (full: full, ahead: full);
}

// What the lane says of itself: bytes in all, and the film playing.
List<Object?> _now(FastLane lane) {
  final p = lane.playing;
  return [lane.received, p?.hosts, p?.connections, p?.fetching, p?.ahead];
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
          need: a.length > 5 ? a[5] as int? : null,
        );
      } on Object {
        // Read directly instead.
        return (address: a[0] as String, heard: null, landed: null) as LaneOpen;
      }
    case 'wrapHls':
      try {
        return await lane.wrapHls(
          a[0] as String,
          (a[1] as Map).cast<String, String>(),
          hint: a[2] as StreamHint?,
          list: a[3] as ({String text, Uri base})?,
        );
      } on Object {
        return a[0] as String;
      }
    case 'warmHls':
      try {
        return await lane.warmHls(
          a[0] as String,
          (a[1] as Map).cast<String, String>(),
          hint: a[2] as StreamHint?,
          list: a[3] as ({String text, Uri base})?,
        );
      } on Object {
        return false;
      }
    case 'check':
      try {
        return await lane.check(
          a[0] as String,
          (a[1] as Map).cast<String, String>(),
          limit: a[2] as Duration,
        );
      } on Object {
        return (heard: const HostAnswer(), landed: null);
      }
    case 'rules':
      lane.setRules(full: a[0] as bool, ahead: a[1] as bool);
    case 'network':
      if (a.length > 1 && a[1] == true) FastLane.networkMoved();
      await FastLane.setNetwork(a[0] as String);
    case 'warm':
      try {
        return await lane.warm(
          a[0] as String,
          (a[1] as Map).cast<String, String>(),
          fraction: a[2] as double,
          bytesPerSecond: a[3] as int,
          seconds: a[4] as int,
          limit: a[5] as Duration,
          known: a.length > 6 ? a[6] as ({int total, String? type})? : null,
          light: a.length > 7 && a[7] == true,
        );
      } on Object {
        return false;
      }
    case 'borrow':
      return lane.borrow(a[0] as String, a[1] as int);
    case 'giveBack':
      lane.giveBack(a[0] as String, a[1] as int);
    case 'unwarm':
      lane.unwarm(a[0] as String);
    case 'keepOnly':
      lane.keepOnly(a[0] as String);
    case 'discard':
      lane.discard(a[0] as String);
    case 'stopOpening':
      lane.stopOpening((a[0] as List).cast<String>());
    case 'pictured':
      lane.pictured(a[0] as String);
    case 'release':
      lane.release((a.firstOrNull as List?)?.cast<String>());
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
  final network = start[2] as String?;
  if (network != null) unawaited(FastLane.setNetwork(network));
  FastLane.small = start.length > 3 && start[3] == true;
  final lane = FastLane.shared;
  final calls = ReceivePort();
  reply.send(calls.sendPort);
  var said = '';
  // What was learned of hosts, said every few seconds when it changed (Lane.learnedOf).
  var hostsSaid = '';
  var tick = 0;
  Timer? ticks;
  void tell() => ticks ??= Timer.periodic(const Duration(milliseconds: 500), (_) {
    if (tick++ % 6 == 0) {
      final hosts = FastLane.learnedHosts();
      final key = hosts.toString();
      if (key != hostsSaid) {
        hostsSaid = key;
        reply.send(['hosts', hosts]);
      }
    }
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
    if (id != 0) reply.send(['done', id, result, lane.received]);
  });
}
