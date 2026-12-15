// How long Play takes to the first picture, on hosts on this device, as watch_page.dart's Play
// path runs once the list is in: the race at Play (raceStart), the checks (checkAll), the copy's
// opening through the lane (load), then the player's first reads (its header, its index at the
// end and where it resumes). Each case has a bar to meet, against what it took before (in its
// name: the 1.0.18 time, then the 1.0.21 one this was built against). Hosts that refuse more
// than a couple of connections at once (429, 503 with Retry-After), a debrid account behind a
// resolver, a host slow to send its first byte, HLS. And the title page: the copies tested, and
// the one Play would start on got ready. LANE_START_REPEATS runs each more than once (the median
// is held to the bar). Timing tests: run alone when the computer is busy.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/best_copies.dart';
import 'package:watcher/player/fast_lane.dart';
import 'package:watcher/player/lane_worker.dart';
import 'package:watcher/player/probe.dart';
import 'package:watcher/player/stream_info.dart' show Viewing;
import 'package:watcher/player/streams.dart' as s;
import 'package:watcher/player/tester.dart';

import 'fake_hosts.dart';

const mb = 1024 * 1024;
const total = 1500 * mb;
// A debrid account's most at once (fast_lane.dart's _Host.debridMost).
const debridMost = 3;

// Every host name is this device: the port says which fake host.
class _Here extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final c = super.createHttpClient(context);
    c.connectionFactory = (uri, _, _) => Socket.startConnect('127.0.0.1', uri.port);
    return c;
  }
}

// An add-on's resolver: every link is sent on to the debrid host after [delay].
class Resolver {
  Resolver(this.server, this.delay, this.debridPort);
  final HttpServer server;
  final Duration delay;
  final int debridPort;
  int requests = 0;

  static Future<Resolver> start(Duration delay, int debridPort) async {
    final server = await HttpServer.bind('127.0.0.1', 0);
    final r = Resolver(server, delay, debridPort);
    server.listen((req) async {
      r.requests++;
      await Future<void>.delayed(delay);
      req.response
        ..statusCode = 302
        ..headers.set('location', 'http://dl.real-debrid.com:$debridPort/d${req.uri.path}');
      await req.response.close();
    });
    return r;
  }

  String url(int i) => 'http://resolver.example:${server.port}/rd/c$i/film.mkv';
  Future<void> close() => server.close(force: true);
}

class Hosts {
  late FakeHost fast, slow, debrid, busy, proxy;
  late Resolver resolver;
  late StreamHost hls;

  static Future<Hosts> start() async {
    final h = Hosts();
    h.fast = await FakeHost.start(
      length: total,
      perConnection: 6 * mb,
      firstByte: const Duration(milliseconds: 120),
      type: 'video/x-matroska',
    );
    h.slow = await FakeHost.start(
      length: total,
      perConnection: 6 * mb,
      firstByte: const Duration(milliseconds: 2500),
      type: 'video/x-matroska',
    );
    h.debrid = await FakeHost.start(
      length: total,
      perConnection: 4 * mb,
      firstByte: const Duration(milliseconds: 200),
      type: 'video/x-matroska',
      limit: 6,
    );
    h.busy =
        await FakeHost.start(
            length: total,
            perConnection: 6 * mb,
            firstByte: const Duration(milliseconds: 120),
            type: 'video/x-matroska',
            limit: 2,
          )
          ..limitStatus = 429;
    h.proxy = await FakeHost.start(
      length: total,
      perConnection: 6 * mb,
      firstByte: const Duration(milliseconds: 1200),
      type: 'video/x-matroska',
    );
    h.resolver = await Resolver.start(const Duration(milliseconds: 600), h.debrid.server.port);
    h.hls = await StreamHost.start(
      perConnection: 6 * mb,
      firstByte: const Duration(milliseconds: 150),
      segments: 60,
    );
    return h;
  }

  s.Stream file(String url, String name) =>
      s.Stream({'url': url, 'kind': 'file', 'name': name, 'addon': 'A'});

  late final fastCopies = [for (var i = 0; i < 8; i++) file(fast.url('f$i.mkv'), 'fast $i 1080p')];
  late final slowCopies = [for (var i = 0; i < 4; i++) file(slow.url('s$i.mkv'), 'slow $i 1080p')];
  late final rdCopies = [for (var i = 0; i < 6; i++) file(resolver.url(i), 'rd $i 1080p')];
  late final busyCopies = [for (var i = 0; i < 2; i++) file(busy.url('b$i.mkv'), 'busy $i 1080p')];
  late final hlsCopies = [
    for (var i = 0; i < 2; i++)
      s.Stream({'url': '${hls.url}?c=$i', 'kind': 'hls', 'name': 'hls $i', 'addon': 'B'}),
  ];
  late final proxyCopies = [
    for (var i = 0; i < 20; i++) file(proxy.url('p$i.mkv'), 'proxy $i 1080p'),
  ];

  List<s.Stream> get all => [
    ...fastCopies,
    ...slowCopies,
    ...rdCopies,
    ...busyCopies,
    ...hlsCopies,
  ];

  // [first] three copies (the race's), then every other copy.
  List<s.Stream> order(List<s.Stream> first) => [...first, ...all.where((x) => !first.contains(x))];

  Map<String, Object> counts() => {
    'busy': '${busy.requests} asked, ${busy.refused} refused',
    'debrid': '${debrid.requests} asked, ${debrid.refused} refused, ${debrid.most} at once',
    'proxy': proxy.requests,
  };

  Future<void> close() async {
    await fast.close();
    await slow.close();
    await debrid.close();
    await busy.close();
    await resolver.close();
    await hls.close();
    await proxy.close();
  }
}

// One press of Play, as watch_page.dart's ask() and load() run it once the list is in.
class Play {
  Play(this.order, {this.tested = false, this.resume});
  final List<s.Stream> order;
  final bool tested;
  final double? resume;
  final clock = Stopwatch();
  final heardFrom = <String, HostAnswer>{};
  final answered = <String, bool?>{};
  final tester = Tester(run: testCopy);
  final checks = <String, Future<bool?>>{};
  final _queue = <(s.Stream, Completer<bool?>)>[];
  int _checking = 0;
  final _checkingOn = <String, int>{};
  String? playing;
  bool shown = false;

  // raceStart: every copy read at once (the best-ranked through the lane), within each host's
  // and debrid account's limits.
  Future<List<s.Stream>> raceStart(List<s.Stream> ranked) async {
    final first = ranked.first;
    // A two-hour film: what each copy needs is known from its size.
    final w = Weighing(viewing: const Viewing(minutes: 120), verdictOf: tester.of);
    if (w.passes(first)) return ranked;
    final all = [
      for (final x in ranked.take(64))
        if (Tester.testable(x) && (x == first || !Tester.uncached(x))) x,
    ];
    if (all.length < 2) return ranked;
    final over = Completer<void>();
    final throughLane = first.kind == 'file' && !first.live;
    String? firstLane;
    Future<Verdict> look(s.Stream x) async {
      if (x != first || !throughLane) {
        final got = await roomFor(x.url, 1, wait: const Duration(seconds: 4));
        if (got == null || over.isCompleted) {
          if (got != null) roomBack(x.url, got);
          return Verdict(at: DateTime.now());
        }
        try {
          return await quickRead(x, bytes: 512 * 1024, need: w.need(x), stop: over.future);
        } finally {
          roomBack(x.url, got);
        }
      }
      final lane = await Lane.shared.open(x.url, x.headers, resume: resume);
      final heard = lane.heard;
      if (lane.address == x.url) {
        return heard == null
            ? Verdict(at: DateTime.now())
            : Verdict.fromAnswer(heard, at: DateTime.now());
      }
      if (over.isCompleted) {
        Lane.shared.discard(lane.address);
        return Verdict(at: DateTime.now(), alive: true, answer: heard);
      }
      firstLane = lane.address;
      final v = await quickRead(
        x,
        bytes: 512 * 1024,
        need: w.need(x),
        stop: over.future,
        via: lane.address,
      );
      final done = Verdict(
        at: DateTime.now(),
        alive: heard == null ? v.alive : !(heard.gone || heard.html),
        parts: heard?.parts ?? true,
        bytes: heard?.total,
        speed: v.speed,
        atLeast: true,
        firstByte: heard?.waited ?? v.firstByte,
        read: v.read,
        answer: heard,
        landed: lane.landed?.toString(),
      );
      if (!startsWell(done, w.need(x)) && !over.isCompleted) {
        firstLane = null;
        Lane.shared.discard(lane.address);
      }
      return done;
    }

    final s.Stream? winner;
    try {
      winner = await race(
        all,
        look,
        need: w.need,
        keyOf: (x) => raceKey(x.url, landed: tester.of(x.url)?.landed),
        most: raceMost,
        slots: (x) => x == first && throughLane ? Tester.perAccount : 1,
        leadOver: (better, x) => raceLead(w, better, x),
        found: (x, v) {
          tester.raced(x, v);
          final a = v.answer;
          if (a != null) heardFrom[x.url] = a;
          final alive = v.alive;
          if (alive == null) return;
          checks[x.url] ??= Future<bool?>.value(alive);
          answered[x.url] = alive;
        },
      );
    } finally {
      if (!over.isCompleted) over.complete();
    }
    if (winner != first) {
      final opened = firstLane;
      if (opened != null) Lane.shared.discard(opened);
      if (throughLane) Lane.shared.stopOpening([first.url]);
    }
    if (winner == null) return ranked;
    return [winner, ...ranked.where((x) => x != winner)];
  }

  // checkAll, _nextChecks.
  void checkAll(List<s.Stream> ranked) {
    for (final stream in ranked) {
      if (checks.containsKey(stream.url)) continue;
      final done = Completer<bool?>();
      checks[stream.url] = done.future;
      _queue.add((stream, done));
      done.future.then((alive) => answered[stream.url] = alive);
    }
    _nextChecks();
  }

  // As the player: only the copy opening is checked (copies to step up to come later, once
  // the film plays, and none of them here).
  void _nextChecks() {
    while (_checking < 3) {
      final jobs = [
        for (final (k, j) in _queue.indexed)
          if (j.$1.url == playing) k,
      ];
      if (jobs.isEmpty) return;
      final i = nextCheck([for (final k in jobs) _queue[k].$1.url], _checkingOn);
      if (i == null) return;
      _runCheck(_queue.removeAt(jobs[i]));
    }
  }

  Future<bool?> checkOne(s.Stream x) => s.checkStream(
    x,
    ask: (uri, headers, limit) => Lane.shared.check(uri.toString(), headers, limit: limit),
    heard: (a) => heardFrom[x.url] = a,
  );

  void _runCheck((s.Stream, Completer<bool?>) job) {
    _checking++;
    final key = checkKey(job.$1.url);
    if (key != null) _checkingOn[key] = (_checkingOn[key] ?? 0) + 1;
    unawaited(
      checkOne(job.$1)
          .then(job.$2.complete, onError: (Object _) => job.$2.complete(null))
          .whenComplete(() {
            _checking--;
            if (key != null) _checkingOn[key] = _checkingOn[key]! - 1;
            _nextChecks();
          }),
    );
  }

  Future<bool?> checkNow(s.Stream x) {
    final waiting = _queue.indexWhere((j) => j.$1.url == x.url);
    if (waiting >= 0) _runCheck(_queue.removeAt(waiting));
    return checks[x.url] ??= checkOne(x);
  }

  Future<Map<String, Object?>> run() async {
    clock.start();
    var ranked = order;
    if (tested) {
      // Tested on the title page: alive, its size known (the test's answer).
      heardFrom[ranked.first.url] = const HostAnswer(
        status: 206,
        total: total,
        fromStart: true,
        type: 'video/x-matroska',
      );
    } else {
      ranked = await raceStart(ranked);
    }
    final raced = clock.elapsed;
    playing = ranked.first.url;
    checkAll(ranked);
    // load()
    String? address;
    s.Stream? current;
    for (final x in ranked) {
      if (answered[x.url] == false) continue;
      playing = x.url;
      if (x.kind == 'file') {
        final lane = await Lane.shared.open(
          x.url,
          x.headers,
          known: s.laneKnows(heardFrom[x.url]),
          resume: resume,
        );
        final heard = lane.heard;
        if (heard != null) heardFrom[x.url] = heard;
        final dead = heard != null && (heard.gone || heard.html || heard.timedOut);
        if (lane.address == x.url && dead) continue;
        address = lane.address;
      } else {
        final alive = await checkNow(x)
            .timeout(const Duration(milliseconds: 1500), onTimeout: () => null);
        if (alive == false) continue;
        address = await Lane.shared.wrapHls(
          x.url,
          x.headers,
          hint: const StreamHint(bitsPerSecond: 50000000, height: 1080, languages: ['en']),
        );
      }
      current = x;
      Lane.shared.keepOnly(address);
      break;
    }
    if (address == null || current == null) return {'failed': true};
    // The player: its first reads.
    if (current.kind == 'hls') {
      await _hlsReads(address);
    } else {
      final (_, head) = await readSome(address, 0, 256 * 1024);
      expect(head, filmBytes(0, 256 * 1024));
      await readSome(address, 256 * 1024, 768 * 1024);
      if (resume != null) {
        await readSome(address, total - 512 * 1024, 256 * 1024);
        final at = (total * resume!).round();
        final (_, there) = await readSome(address, at, 2 * mb);
        expect(there, filmBytes(at, at + 2 * mb));
      } else {
        await readSome(address, mb, 2 * mb);
      }
    }
    final frame = clock.elapsed;
    // The first picture (watch_page.dart's timeMoved).
    shown = true;
    Lane.shared.pictured(address);
    _nextChecks();
    return {
      'raced': raced.inMilliseconds,
      'frame': frame.inMilliseconds,
      'playing': current.name,
      'lane': address != current.url,
    };
  }

  Future<void> _hlsReads(String address) async {
    String text(List<int> b) => utf8.decode(b, allowMalformed: true);
    String? firstUri(String t) => const LineSplitter()
        .convert(t)
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty && !l.startsWith('#'))
        .firstOrNull;
    final base = Uri.parse(address);
    final main = text(await readAll(address));
    var list = main, listBase = base;
    if (main.contains('#EXT-X-STREAM-INF')) {
      listBase = base.resolve(firstUri(main)!);
      list = text(await readAll(listBase.toString()));
    }
    final audio = RegExp(r'#EXT-X-MEDIA:TYPE=AUDIO[^\n]*URI="([^"]+)"').firstMatch(main)?[1];
    final segments = const LineSplitter()
        .convert(list)
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty && !l.startsWith('#'))
        .take(2)
        .toList();
    await Future.wait([
      for (final segment in segments) readAll(listBase.resolve(segment).toString()),
      if (audio != null)
        () async {
          final aBase = base.resolve(audio);
          final a = firstUri(text(await readAll(aBase.toString())));
          if (a != null) await readAll(aBase.resolve(a).toString());
        }(),
    ]);
  }

  // Waits for the checks still running (so the next case starts clean).
  Future<void> settle() async {
    await Future.wait(checks.values.map((c) => c.catchError((Object _) => null)))
        .timeout(const Duration(seconds: 20), onTimeout: () => const []);
  }
}

final _repeats = int.tryParse(Platform.environment['LANE_START_REPEATS'] ?? '') ?? 1;

Future<void> fresh() async {
  FastLane.shared.release();
  FastLane.forgetHosts();
  forgetLandings();
  await Future<void>.delayed(const Duration(milliseconds: 300));
}

int median(List<int> xs) => (List.of(xs)..sort())[xs.length ~/ 2];

// A case: the copies in the player's order, whether the first was tested on the title page, where
// the film resumes (-1: from the start, the resolver's landing known from an earlier film), the
// bar its first picture must meet (ms), and what it took before (1.0.18, 1.0.21).
typedef Case = ({
  List<s.Stream> Function(Hosts) order,
  bool tested,
  double? resume,
  int bar,
  String was,
});

void main() {
  HttpOverrides.global = _Here();
  FastLane.diskFolder = () async => throw UnsupportedError('No store here');
  FastLane.full = true;
  FastLane.loadAhead = true;
  final said = <String>[];
  FastLane.say = said.add;

  List<s.Stream> fastFirst(Hosts h) => h.order([h.fastCopies[0], h.slowCopies[0], h.rdCopies[0]]);
  List<s.Stream> rdFirst(Hosts h) => h.order([h.rdCopies[0], h.fastCopies[0], h.slowCopies[0]]);
  List<s.Stream> rdTop(Hosts h) => h.order([h.rdCopies[0], h.rdCopies[1], h.rdCopies[2]]);
  List<s.Stream> busyFirst(Hosts h) => h.order([h.busyCopies[0], h.fastCopies[0], h.slowCopies[0]]);
  List<s.Stream> busyWaiting(Hosts h) {
    h.busy.retryAfter = 5;
    return busyFirst(h);
  }

  List<s.Stream> proxyFirst(Hosts h) => [...h.proxyCopies, ...h.all];

  final cases = <String, Case>{
    'fast first, quick Play': (
      order: fastFirst,
      tested: false,
      resume: null,
      bar: 1500,
      was: '537, 535',
    ),
    'fast first, tested': (
      order: fastFirst,
      tested: true,
      resume: null,
      bar: 1500,
      was: '351, 342',
    ),
    'fast first, quick Play, resume 40%': (
      order: fastFirst,
      tested: false,
      resume: 0.4,
      bar: 1500,
      was: '645, 646',
    ),
    'debrid first, quick Play': (
      order: rdFirst,
      tested: false,
      resume: null,
      bar: 1500,
      was: '775, 2219',
    ),
    'debrid first, quick Play, landing known': (
      order: rdFirst,
      tested: false,
      resume: -1,
      bar: 1500,
      was: '772, 2248',
    ),
    'debrid first, tested': (
      order: rdFirst,
      tested: true,
      resume: null,
      bar: 1500,
      was: '1120, 1363',
    ),
    'debrid first, quick Play, resume 40%': (
      order: rdFirst,
      tested: false,
      resume: 0.4,
      bar: 1500,
      was: '887, 2017',
    ),
    'slow first (2.5 s), quick Play': (
      order: (h) => h.order([h.slowCopies[0], h.fastCopies[0], h.rdCopies[0]]),
      tested: false,
      resume: null,
      bar: 1500,
      was: '773, 1145',
    ),
    '429 host first, quick Play': (
      order: busyFirst,
      tested: false,
      resume: null,
      bar: 1500,
      was: '708, 850',
    ),
    'debrid top 3, quick Play': (
      order: rdTop,
      tested: false,
      resume: null,
      bar: 1500,
      was: '1425, 1665',
    ),
    'debrid top 3, quick Play, resume 40%': (
      order: rdTop,
      tested: false,
      resume: 0.4,
      bar: 2000,
      was: '1570, 1572',
    ),
    'debrid top 3, quick Play, landing known': (
      order: rdTop,
      tested: false,
      resume: -1,
      bar: 1500,
      was: '1413, 1624',
    ),
    // The host takes 1.2 s to send any first byte: the race's open waits that long, and where the
    // film resumes (and its index at the end) can only be asked for once its size is known,
    // another 1.2 s.
    'proxy host (1.2 s) with 20 copies, quick Play': (
      order: proxyFirst,
      tested: false,
      resume: null,
      bar: 2000,
      was: '3501, 3757',
    ),
    'proxy host (1.2 s) with 20 copies, quick Play, resume 40%': (
      order: proxyFirst,
      tested: false,
      resume: 0.4,
      bar: 3300,
      was: '2841, 3715',
    ),
    'proxy host (1.2 s) with 20 copies, tested': (
      order: proxyFirst,
      tested: true,
      resume: null,
      bar: 2000,
      was: '1469, 1425',
    ),
    '429 host (Retry-After 5) first, quick Play': (
      order: busyWaiting,
      tested: false,
      resume: null,
      bar: 1500,
      was: '711, 710',
    ),
    '429 host (Retry-After 5) first, tested, resume 40%': (
      order: busyWaiting,
      tested: true,
      resume: 0.4,
      bar: 1500,
      was: '1079, 10482',
    ),
    '429 host first, tested, resume 40%': (
      order: busyFirst,
      tested: true,
      resume: 0.4,
      bar: 1500,
      was: '1117, 4470',
    ),
    '429 host (Retry-After 5) first, tested': (
      order: busyWaiting,
      tested: true,
      resume: null,
      bar: 1500,
      was: '698, 5484',
    ),
    '503 debrid (limit 2, Retry-After 3) first, tested, resume 40%': (
      order: (h) {
        h.debrid
          ..limit = 2
          ..retryAfter = 3;
        return rdFirst(h);
      },
      tested: true,
      resume: 0.4,
      bar: 2500,
      was: '2988, 5434',
    ),
    'HLS first, quick Play': (
      order: (h) => h.order([h.hlsCopies[0], h.fastCopies[0], h.slowCopies[0]]),
      tested: false,
      resume: null,
      bar: 2000,
      was: '1479, 1324',
    ),
  };

  for (final e in cases.entries) {
    test('${e.key}: the first picture within ${e.value.bar} ms (was ${e.value.was})', () async {
      final frames = <int>[];
      for (var r = 0; r < _repeats; r++) {
        await fresh();
        said.clear();
        final h = await Hosts.start();
        try {
          final c = e.value;
          final resume = c.resume == -1 ? null : c.resume;
          if (c.resume == -1) {
            noteLanding(
              Uri.parse(h.resolver.url(0)),
              Uri.parse('http://dl.real-debrid.com:${h.debrid.server.port}/d/x'),
            );
          }
          final play = Play(c.order(h), tested: c.tested, resume: resume);
          final row = await play.run();
          final counts = h.counts();
          await play.settle();
          // ignore: avoid_print
          print('${e.key}: $row $counts${said.isEmpty ? '' : '\n  $said'}');
          expect(row['failed'], isNull);
          frames.add(row['frame']! as int);
          // A debrid account never past its most, and a host that takes two at once isn't
          // told too many again and again (the film's own once or twice, and a check of its
          // other copy once the film shows). 1.0.21 heard 4 to 6.
          expect(h.debrid.most, lessThanOrEqualTo(debridMost));
          expect(h.busy.refused, lessThanOrEqualTo(4));
        } finally {
          FastLane.shared.release();
          await h.close();
        }
      }
      expect(median(frames), lessThanOrEqualTo(e.value.bar), reason: '$frames');
    }, timeout: const Timeout(Duration(minutes: 3)));
  }

  // The title page: the list is in and every copy is tested; the copy Play would start on is got
  // ready as soon as its own test has passed (StreamsAhead._test), not once every test is done.
  for (final debridFirst in [false, true]) {
    final name = debridFirst ? 'debrid' : 'fast';
    final bar = debridFirst ? 5500 : 3000;
    final was = debridFirst ? '16660, 17936' : '15332, 15312';
    test('title page ($name is best): Play\'s copy ready within $bar ms (was $was)', () async {
      final readies = <int>[];
      for (var r = 0; r < _repeats; r++) {
        await fresh();
        final h = await Hosts.start();
        try {
          final clock = Stopwatch()..start();
          final tester = Tester(run: testCopy);
          final order = debridFirst ? rdFirst(h) : fastFirst(h);
          Duration? ready, found;
          s.Stream? start;
          Future<void>? warming;
          await testBeforePlay(
            order,
            tester: tester,
            // A two-hour film: what each copy needs is known from its size.
            weighing: Weighing(viewing: const Viewing(minutes: 120), verdictOf: tester.of),
            startFound: (x) {
              start = x;
              found = clock.elapsed;
              return warming = Lane.shared
                  .warm(
                    x.url,
                    x.headers,
                    fraction: 0,
                    // What a two-hour film of its size needs, as the title page asks.
                    bytesPerSecond: total ~/ (120 * 60),
                    known: s.laneKnows(tester.of(x.url)?.answer),
                    light: true,
                  )
                  .then((ok) {
                    expect(ok, isTrue);
                    ready = clock.elapsed;
                  });
            },
          );
          final tested = clock.elapsed;
          await warming;
          expect(start, order.first);
          // ignore: avoid_print
          print('title page ($name): found $found, ready $ready, tested $tested ${h.counts()}');
          readies.add(ready!.inMilliseconds);
          expect(h.debrid.most, lessThanOrEqualTo(debridMost));
          // Play then: on the copy got ready, at once.
          final play = Play(order, tested: true);
          final row = await play.run();
          await play.settle();
          expect(row['frame']! as int, lessThan(500));
        } finally {
          FastLane.shared.release();
          await h.close();
        }
      }
      expect(median(readies), lessThanOrEqualTo(bar), reason: '$readies');
    }, timeout: const Timeout(Duration(minutes: 3)));
  }
}
