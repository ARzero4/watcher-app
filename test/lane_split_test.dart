// How the fast lane brings the part the player waits on after a seek: its rest comes over
// several connections at once, each a stretch of its own, nearest first, and arrives byte for
// byte; a debrid host still gets no more connections than its most; a stretch gone quiet is
// asked again; and parts read ahead still come whole. Every host is in memory on this device.
import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/fast_lane.dart';

import 'fake_hosts.dart';

const mb = 1024 * 1024;

// A host in memory that answers ranges of a made-up film of [length] bytes (filmByte), each
// connection capped to [perConnection] bytes a second. It notes every range asked for, in the
// order asked, and how many answers were under way at once. The first answer to reach byte
// [stallAt] goes quiet there until its request is cut.
class CappedClient implements LaneClient {
  CappedClient(this.length, {required this.perConnection, this.stallAt});

  final int length;
  final int perConnection;
  int? stallAt;
  // Every request to any other address is sent on here, as a resolver's link is to a debrid
  // host.
  Uri? redirect;
  // How long each answer's headers take, the request counted as open meanwhile.
  Duration answerAfter = Duration.zero;
  final ranges = <(int, int)>[];
  int open = 0, most = 0;
  DateTime? stalled;

  @override
  Future<LaneRequest> getUrl(Uri uri) async => _Request(this, uri);
}

class _Request implements LaneRequest {
  _Request(this.client, this.uri);

  final CappedClient client;
  final Uri uri;
  final _headers = <String, String>{};
  final _stop = Completer<void>();

  @override
  void set(String name, String value) => _headers[name.toLowerCase()] = value;

  @override
  void abort([Object? error]) {
    if (!_stop.isCompleted) _stop.complete();
  }

  @override
  Future<LaneResponse> close() async {
    if (_stop.isCompleted) throw const HttpException('Aborted');
    final m = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(_headers['range'] ?? '')!;
    final from = int.parse(m[1]!);
    final to = m[2]!.isEmpty ? client.length - 1 : min(int.parse(m[2]!), client.length - 1);
    client
      ..ranges.add((from, to))
      ..open += 1
      ..most = max(client.most, client.open);
    if (client.answerAfter > Duration.zero) await Future<void>.delayed(client.answerAfter);
    var counted = true;
    void done() {
      if (!counted) return;
      counted = false;
      client.open--;
    }

    final body = StreamController<List<int>>();
    body.onListen = () async {
      const chunk = 64 * 1024;
      for (var at = from; at <= to && !_stop.isCompleted; at += chunk) {
        final end = min(at + chunk, to + 1);
        final stall = client.stallAt;
        if (stall != null && at <= stall && stall < end) {
          client
            ..stallAt = null
            ..stalled = DateTime.now();
          if (stall > at) body.add(filmBytes(at, stall));
          await _stop.future;
          break;
        }
        await Future<void>.delayed(
          Duration(microseconds: (end - at) * 1000000 ~/ client.perConnection),
        );
        if (_stop.isCompleted) break;
        body.add(filmBytes(at, end));
      }
      done();
      if (_stop.isCompleted) body.addError(const HttpException('Aborted'));
      await body.close();
    };
    unawaited(_stop.future.then((_) => done()));
    body.onCancel = abort;
    final redirect = client.redirect;
    return _Response(
      body.stream,
      'bytes $from-$to/${client.length}',
      to - from + 1,
      redirect != null && uri != redirect ? redirect : null,
    );
  }
}

class _Response extends LaneResponse {
  _Response(super.stream, this.range, this.size, this.movedTo);

  final String range;
  final int size;
  @override
  final Uri? movedTo;

  @override
  int get statusCode => 206;
  @override
  int get contentLength => size;
  @override
  String? header(String name) => name.toLowerCase() == 'content-range' ? range : null;
  @override
  ContentType? get contentType => ContentType('video', 'mp4');
  @override
  List<Cookie> get cookies => const [];
  @override
  bool get packed => false;
}

void main() {
  final kept = FastLane.keptOnDisk;
  setUp(FastLane.forgetHosts);
  tearDown(() {
    FastLane.shared.release();
    FastLane.forgetHosts();
    FastLane.keptOnDisk = kept;
    LaneNet.test = null;
  });

  // Opens [url] through the lane, reads its start as a player does, and gives the host a moment
  // to be known.
  Future<String> opened(String url) async {
    final lane = await FastLane.shared.wrap(url, const {});
    await readSome(lane, 0, 2 * mb);
    await Future<void>.delayed(const Duration(milliseconds: 800));
    return lane;
  }

  test('after a seek, the part waited on comes over several connections, nearest first', () async {
    FastLane.keptOnDisk = 0;
    final client = CappedClient(400 * mb, perConnection: 3 * mb);
    LaneNet.test = (_) => client;
    final lane = await opened('https://films.test/split.mp4');
    final asked = client.ranges.length;
    const seek = 250 * mb + 100000;
    final (_, got) = await readSome(lane, seek, 6 * mb);
    // Byte for byte, across the stretches and on into the part after.
    expect(got.length, 6 * mb);
    expect(got, filmBytes(seek, seek + 6 * mb));
    final part = FastLane.part;
    final k = seek ~/ part;
    final within = [
      for (final r in client.ranges.skip(asked))
        if (r.$1 >= seek && r.$1 < (k + 1) * part) r,
    ];
    // The fetch at the player's byte first, then stretches further in, each asked once.
    expect(within.length, greaterThanOrEqualTo(3), reason: '$within');
    expect(within.first.$1, seek);
    expect(within.map((r) => r.$1).toSet(), hasLength(within.length), reason: '$within');
    // Each asks only for its own stretch of the part, not on into the next.
    for (final r in within) {
      expect(r.$2, lessThan((k + 1) * part), reason: '$r');
    }
    // Those split off at the seek, in one go, are asked for nearest first. (Later splits, as
    // connections come free, go wherever the most is still to come.)
    expect(within[1].$1, lessThan(within[2].$1), reason: '$within');
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('a debrid host gets no more connections at once than its most, split or not', () async {
    FastLane.keptOnDisk = 0;
    final client = CappedClient(400 * mb, perConnection: 3 * mb);
    LaneNet.test = (_) => client;
    final lane = await opened('https://cdn.real-debrid.test/film.mkv');
    final asked = client.ranges.length;
    final seeks = [250 * mb + 100000, 120 * mb, 300 * mb + 3 * mb];
    for (final seek in seeks) {
      final (_, got) = await readSome(lane, seek, 3 * mb);
      expect(got, filmBytes(seek, seek + 3 * mb));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    // It was split: requests start inside a part, not only where the player went.
    final part = FastLane.part;
    final inside = client.ranges.skip(asked).where((r) => r.$1 % part != 0);
    expect(inside.where((r) => !seeks.contains(r.$1)), isNotEmpty, reason: '${client.ranges}');
    // Its stretches never take it past its most (_Host.ceiling).
    expect(client.most, lessThanOrEqualTo(3));
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('a resolver’s link that lands on a debrid host keeps to that host’s few', () async {
    FastLane.keptOnDisk = 0;
    addTearDown(forgetLandings);
    final client = CappedClient(400 * mb, perConnection: 3 * mb)
      ..redirect = Uri.parse('https://dl.real-debrid.test/d/film.mkv');
    LaneNet.test = (_) => client;
    // Its own address names no debrid service.
    const link = 'https://resolver.example/resolve/abc/film.mkv';
    expect(debridHost(Uri.parse(link)), isFalse);
    final lane = await opened(link);
    for (final seek in [250 * mb + 100000, 120 * mb, 300 * mb + 3 * mb]) {
      final (_, got) = await readSome(lane, seek, 3 * mb);
      expect(got, filmBytes(seek, seek + 3 * mb));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    expect(client.most, lessThanOrEqualTo(3));
    // Known for this address from now on, before its next link is asked.
    expect(accountOf(Uri.parse('https://resolver.example/resolve/xyz/other.mkv')), 'realdebrid');
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('checks before Play keep to a debrid account’s few connections', () async {
    final client = CappedClient(400 * mb, perConnection: 3 * mb)
      ..answerAfter = const Duration(milliseconds: 400);
    LaneNet.test = (_) => client;
    final answers = await Future.wait([
      for (var i = 0; i < 7; i++)
        FastLane.shared.check('https://cdn$i.real-debrid.test/d/$i/film.mkv', const {}),
    ]);
    // Every one answered, never more than three at once on the account.
    expect(answers.map((a) => a.heard.status), everyElement(206));
    expect(client.most, lessThanOrEqualTo(3));
    expect(client.most, greaterThan(1));
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('a check waits while the film fills its debrid account', () async {
    FastLane.keptOnDisk = 0;
    final client = CappedClient(400 * mb, perConnection: 3 * mb);
    LaneNet.test = (_) => client;
    final lane = await opened('https://cdn.real-debrid.test/film.mkv');
    // The film reading on, its account's connections all busy.
    final reading = readSome(lane, 200 * mb, 24 * mb);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final a = await FastLane.shared.check('https://other.real-debrid.test/d/x.mkv', const {});
    await reading;
    // Answered (once there was room, or "can't tell" when there was none), and the film and
    // the check together never past the film's own most.
    expect(a.heard.status == 206 || !a.heard.answered, isTrue);
    expect(client.most, lessThanOrEqualTo(4));
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('a check notes where a resolver’s link lands', () async {
    addTearDown(forgetLandings);
    final client = CappedClient(400 * mb, perConnection: 3 * mb)
      ..redirect = Uri.parse('https://dl.real-debrid.test/d/film.mkv');
    LaneNet.test = (_) => client;
    final a = await FastLane.shared.check('https://resolver.example/resolve/a/film.mkv', const {});
    expect(a.heard.status, 206);
    expect(a.landed, Uri.parse('https://dl.real-debrid.test/d/film.mkv'));
    // The next link from the address is that account's before it's asked.
    expect(accountOf(Uri.parse('https://resolver.example/resolve/b/other.mkv')), 'realdebrid');
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('a stretch that goes quiet is asked again, and the part still comes whole', () async {
    FastLane.keptOnDisk = 0;
    const seek = 250 * mb + 100000;
    final client = CappedClient(400 * mb, perConnection: 3 * mb);
    LaneNet.test = (_) => client;
    final lane = await opened('https://films.test/quiet.mp4');
    // Inside a stretch further into the part, not at the player's byte.
    client.stallAt = seek + 1200 * 1024 + 4321;
    final clock = Stopwatch()..start();
    final (_, got) = await readSome(lane, seek, 3 * mb);
    expect(client.stalled, isNotNull);
    expect(got, filmBytes(seek, seek + 3 * mb));
    // Let go after about 3 seconds of nothing, and its stretch brought by another.
    expect(clock.elapsed, lessThan(const Duration(seconds: 9)));
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('parts read ahead still come whole, as before', () async {
    FastLane.keptOnDisk = 0;
    final client = CappedClient(96 * mb, perConnection: 6 * mb);
    LaneNet.test = (_) => client;
    final got = await readAll(await FastLane.shared.wrap('https://films.test/on.mp4', const {}));
    expect(got.length, 96 * mb);
    expect(got.sublist(95 * mb), filmBytes(95 * mb, 96 * mb));
    final part = FastLane.part;
    // Only the first part, which the player waited on as the film opened, came in stretches:
    // every other request starts and ends on the edges of parts.
    final rest = client.ranges.where((r) => r.$1 >= part).toList();
    for (final r in rest) {
      expect(r.$1 % part, 0, reason: '$r');
      expect((r.$2 + 1) % part == 0 || r.$2 == 96 * mb - 1, isTrue, reason: '$r');
    }
    // One request a part or fewer (two parts a request, once the host is judged fast).
    expect(rest.length, lessThanOrEqualTo(96 * mb ~/ part - 1));
  }, timeout: const Timeout(Duration(seconds: 60)));
}
