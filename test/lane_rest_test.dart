// The fast lane with hosts that refuse, rest and misbehave: a host told to rest isn't asked
// again many times a second, and the film carries on when the rest ends; a debrid account's
// connections are counted wherever the lane opens them (its first request, HLS segments); a
// mirror slow to send its first byte, a header a request refuses, a server that couldn't start,
// a signed segment address renewed after its list was read again. Nothing here reaches the
// internet.
import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/fast_lane.dart';
import 'package:watcher/player/probe.dart';

import 'fake_hosts.dart';

const mb = 1024 * 1024;

// A host in memory answering ranges of a made-up film (filmByte), each connection at
// [perConnection] bytes a second. [refuse] says, for each request, whether it's refused (with
// that status, and [retryAfter] when set) instead. Counts what it was asked, what was refused,
// requests cut, and how many answers were under way at once.
class ScriptClient implements LaneClient {
  ScriptClient(this.length, {this.perConnection = 8 * mb});

  final int length;
  int perConnection;
  int? Function(int from)? refuse;
  String? retryAfter;
  Duration answerAfter = Duration.zero;
  // Headers with letters outside ASCII are refused, as dart:io refuses them.
  bool strict = false;
  int requests = 0, refused = 0, aborted = 0, open = 0, most = 0;
  final refusedAt = <DateTime>[];

  @override
  Future<LaneRequest> getUrl(Uri uri) async => _ScriptRequest(this);
}

class _ScriptRequest implements LaneRequest {
  _ScriptRequest(this.client);

  final ScriptClient client;
  final _headers = <String, String>{};
  final _stop = Completer<void>();

  @override
  void set(String name, String value) {
    if (client.strict && value.codeUnits.any((c) => c > 127)) {
      throw const FormatException('Invalid header value');
    }
    _headers[name.toLowerCase()] = value;
  }

  @override
  void abort([Object? error]) {
    if (_stop.isCompleted) return;
    client.aborted++;
    _stop.complete();
  }

  @override
  Future<LaneResponse> close() async {
    if (_stop.isCompleted) throw const HttpException('Aborted');
    final m = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(_headers['range'] ?? '')!;
    final from = int.parse(m[1]!);
    final to = m[2]!.isEmpty ? client.length - 1 : min(int.parse(m[2]!), client.length - 1);
    client
      ..requests += 1
      ..open += 1
      ..most = max(client.most, client.open);
    var counted = true;
    void done() {
      if (!counted) return;
      counted = false;
      client.open--;
    }

    unawaited(_stop.future.then((_) => done()));
    if (client.answerAfter > Duration.zero) {
      await Future.any([Future<void>.delayed(client.answerAfter), _stop.future]);
      if (_stop.isCompleted) throw const HttpException('Aborted');
    }
    final status = client.refuse?.call(from);
    final body = StreamController<List<int>>();
    if (status != null) {
      client
        ..refused += 1
        ..refusedAt.add(DateTime.now());
      done();
      unawaited(body.close());
      return _ScriptResponse(body.stream, status, null, 0, client.retryAfter);
    }
    body.onListen = () async {
      const chunk = 64 * 1024;
      for (var at = from; at <= to && !_stop.isCompleted; at += chunk) {
        final end = min(at + chunk, to + 1);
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
    body.onCancel = abort;
    return _ScriptResponse(
      body.stream,
      206,
      'bytes $from-$to/${client.length}',
      to - from + 1,
      null,
    );
  }
}

class _ScriptResponse extends LaneResponse {
  _ScriptResponse(super.stream, this.statusCode, this.range, this.size, this.retryAfter);

  @override
  final int statusCode;
  final String? range;
  final int size;
  final String? retryAfter;

  @override
  Uri? get movedTo => null;
  @override
  int get contentLength => size;
  @override
  String? header(String name) => switch (name.toLowerCase()) {
    'content-range' => range,
    'retry-after' => retryAfter,
    _ => null,
  };
  @override
  ContentType? get contentType => ContentType('video', 'mp4');
  @override
  List<Cookie> get cookies => const [];
  @override
  bool get packed => false;
}

// Requests for any address go to [port] on this device instead, as a debrid host's would go
// to that host: for HLS through the lane from an address that names a debrid service.
class ToHere implements LaneClient {
  ToHere(this.port);

  final int port;
  final _http = HttpClient();

  @override
  Future<LaneRequest> getUrl(Uri uri) async =>
      _HereRequest(await _http.getUrl(uri.replace(scheme: 'http', host: '127.0.0.1', port: port)));
}

class _HereRequest implements LaneRequest {
  _HereRequest(this._r);

  final HttpClientRequest _r;

  @override
  void set(String name, String value) => _r.headers.set(name, value);

  @override
  Future<LaneResponse> close() async => _HereResponse(await _r.close());

  @override
  void abort([Object? error]) => _r.abort(error);
}

class _HereResponse extends LaneResponse {
  _HereResponse(this._r) : super(_r);

  final HttpClientResponse _r;

  @override
  int get statusCode => _r.statusCode;
  @override
  int get contentLength => _r.contentLength;
  @override
  String? header(String name) => _r.headers.value(name);
  @override
  ContentType? get contentType => _r.headers.contentType;
  @override
  List<Cookie> get cookies => const [];
  @override
  Uri? get movedTo => null;
  @override
  bool get packed => false;
}

List<String> addresses(String list) => [
  for (final l in list.split('\n'))
    if (l.trim().isNotEmpty && !l.startsWith('#')) l.trim(),
];

Future<String> textOf(String url) async => String.fromCharCodes(await readAll(url));

Future<int> statusOf(String url) async {
  final http = HttpClient();
  try {
    final response = await (await http.getUrl(Uri.parse(url))).close();
    await response.drain<void>().catchError((Object _) {});
    return response.statusCode;
  } finally {
    http.close(force: true);
  }
}

void main() {
  final kept = FastLane.keptOnDisk;
  setUp(FastLane.forgetHosts);
  tearDown(() {
    FastLane.shared.release();
    FastLane.forgetHosts();
    FastLane.keptOnDisk = kept;
    FastLane.loadAhead = true;
    LaneNet.test = null;
  });

  // First in this file, before anything starts the lane's server.
  test('a server that couldn’t start is tried again by the next open', () async {
    final host = await FakeHost.start(length: 32 * mb);
    addTearDown(host.close);
    FastLane.breakServer = true;
    addTearDown(() => FastLane.breakServer = false);
    expect(await FastLane.shared.wrap(host.url(), const {}), host.url());
    FastLane.breakServer = false;
    final lane = await FastLane.shared.wrap(host.url(), const {});
    expect(lane, startsWith('http://127.0.0.1:${FastLane.shared.port}/'));
    final (_, got) = await readSome(lane, 0, mb);
    expect(got, filmBytes(0, mb));
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('a mirror slow to send its first byte doesn’t stop the film', () async {
    FastLane.keptOnDisk = 0;
    final a = await FakeHost.start(length: 96 * mb, perConnection: mb);
    final b = await FakeHost.start(
      length: 96 * mb,
      perConnection: mb,
      firstByte: const Duration(seconds: 3),
    );
    addTearDown(a.close);
    addTearDown(b.close);
    final lane = await FastLane.shared.wrap(
      a.url(),
      const {},
      mirrors: [(url: b.url(), headers: const <String, String>{})],
    );
    FastLane.shared.keepOnly(lane);
    // Long enough that the mirror is added and its first part waits seconds for a first byte
    // (its speed reads as nothing meanwhile) while the film is still read.
    final (_, got) = await readSome(lane, 0, 40 * mb);
    expect(got, filmBytes(0, 40 * mb));
    // Its two samples, and a part at least.
    expect(b.requests, greaterThan(2));
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('a host that says too many without saying how long rests a moment', () async {
    FastLane.keptOnDisk = 0;
    FastLane.loadAhead = false;
    final client = ScriptClient(400 * mb, perConnection: 3 * mb);
    LaneNet.test = (_) => client;
    final lane = await FastLane.shared.wrap('https://cdn.real-debrid.test/film.mkv', const {});
    FastLane.shared.keepOnly(lane);
    await readSome(lane, 0, 2 * mb);
    await Future<void>.delayed(const Duration(seconds: 2));
    // Every request refused for 3 s, with no Retry-After.
    final until = DateTime.now().add(const Duration(seconds: 3));
    client.refuse = (_) => DateTime.now().isBefore(until) ? 429 : null;
    final asked = client.requests;
    final (took, got) = await readSome(lane, 200 * mb, mb);
    expect(got, filmBytes(200 * mb, 201 * mb));
    // A few refusals, not one per round trip, and the film went on once the host took it.
    expect(client.refused, lessThanOrEqualTo(8), reason: '${client.refusedAt}');
    expect(client.requests - asked, lessThan(20));
    expect(took, lessThan(const Duration(seconds: 10)));
  }, timeout: const Timeout(Duration(seconds: 40)));

  test('every host resting: the part waited on is asked for when the rest ends', () async {
    FastLane.keptOnDisk = 0;
    FastLane.loadAhead = false;
    final client = ScriptClient(400 * mb, perConnection: 6 * mb);
    LaneNet.test = (_) => client;
    final lane = await FastLane.shared.wrap('https://example.test/film.mkv', const {});
    FastLane.shared.keepOnly(lane);
    await readSome(lane, 0, 2 * mb);
    // Everything near the start is here; nothing is being fetched.
    await Future<void>.delayed(const Duration(seconds: 3));
    // The next request is told to wait 5 s: the lane rests the host that long.
    var once = true;
    client
      ..retryAfter = '5'
      ..refuse = (_) {
        if (!once) return null;
        once = false;
        return 429;
      };
    final clock = Stopwatch()..start();
    final first = readSome(
      lane,
      200 * mb,
      mb,
    ).catchError((Object _) => (Duration.zero, filmBytes(0, 0)));
    await Future<void>.delayed(const Duration(milliseconds: 500));
    // The player seeks elsewhere while the host rests: nothing can be asked for now, and
    // nothing else is being fetched (the lane's ticks stop after a few idle seconds).
    final (_, got) = await readSome(lane, 100 * mb, mb);
    expect(got, filmBytes(100 * mb, 101 * mb));
    expect(clock.elapsed, greaterThan(const Duration(milliseconds: 4500)));
    expect(clock.elapsed, lessThan(const Duration(seconds: 9)));
    await first;
  }, timeout: const Timeout(Duration(seconds: 40)));

  test('a fetch waiting out a Retry-After lets go of its debrid slot when the film goes', () async {
    FastLane.keptOnDisk = 0;
    FastLane.loadAhead = false;
    final client = ScriptClient(400 * mb, perConnection: 32 * mb);
    LaneNet.test = (_) => client;
    final lane = await FastLane.shared.wrap('https://cdn.real-debrid.test/film.mkv', const {});
    FastLane.shared.keepOnly(lane);
    await readSome(lane, 0, 2 * mb);
    // Everything near the start is here: nothing is under way.
    for (var i = 0; i < 100 && FastLane.countedFor('realdebrid') > 0; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(FastLane.countedFor('realdebrid'), 0);
    var once = true;
    client
      ..retryAfter = '30'
      ..refuse = (_) {
        if (!once) return null;
        once = false;
        return 429;
      };
    unawaited(
      readSome(lane, 200 * mb, mb).catchError((Object _) => (Duration.zero, filmBytes(0, 0))),
    );
    await Future<void>.delayed(const Duration(milliseconds: 600));
    // Waiting to ask again, counted for the account.
    expect(FastLane.countedFor('realdebrid'), greaterThan(0));
    FastLane.shared.release();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(FastLane.countedFor('realdebrid'), 0);
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('the lane’s first request to a debrid host counts for its account', () async {
    final client = ScriptClient(400 * mb)..answerAfter = const Duration(seconds: 1);
    LaneNet.test = (_) => client;
    final opening = FastLane.shared.open('https://cdn.real-debrid.test/film.mkv', const {});
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(FastLane.countedFor('realdebrid'), 1);
    // A check meanwhile counts with it.
    final checking = FastLane.shared.check('https://cdn.real-debrid.test/b.mkv', const {});
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(FastLane.countedFor('realdebrid'), 2);
    await checking;
    final opened = await opening;
    expect(opened.heard?.parts, isTrue);
    FastLane.shared.release();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(FastLane.countedFor('realdebrid'), 0);
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('an open the race at Play stopped is let go, with nothing said of the host', () async {
    final client = ScriptClient(400 * mb)..answerAfter = const Duration(seconds: 2);
    LaneNet.test = (_) => client;
    const url = 'https://cdn.real-debrid.test/film.mkv';
    final opening = FastLane.shared.open(url, const {});
    await Future<void>.delayed(const Duration(milliseconds: 300));
    FastLane.shared.stopOpening([url]);
    final opened = await opening;
    expect(opened.address, url);
    // Not "unreachable": the copy isn't taken as dead, nor its host as in trouble.
    expect(opened.heard, isNotNull);
    expect(opened.heard!.unreachable, isFalse);
    expect(opened.heard!.trouble, isFalse);
    expect(opened.heard!.answered, isFalse);
    expect(client.aborted, greaterThanOrEqualTo(1));
    expect(client.open, 0);
    expect(FastLane.countedFor('realdebrid'), 0);
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('an open on a debrid account with no room waits for it', () async {
    final client = ScriptClient(400 * mb);
    LaneNet.test = (_) => client;
    final lane = FastLane.shared;
    // The account full (a film from it, a speed test).
    expect(lane.borrow('realdebrid', 3), 3);
    final opening = lane.open('https://cdn.real-debrid.test/film.mkv', const {});
    await Future<void>.delayed(const Duration(milliseconds: 700));
    expect(client.requests, 0);
    lane.giveBack('realdebrid', 1);
    final opened = await opening;
    expect(opened.heard?.parts, isTrue);
    expect(client.requests, greaterThanOrEqualTo(1));
    lane.release();
    for (var i = 0; i < 50 && FastLane.countedFor('realdebrid') > 2; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    // Stopped by the race while it waits: let go, nothing asked, nothing said of the host.
    expect(lane.borrow('realdebrid', 1), 1);
    expect(FastLane.countedFor('realdebrid'), 3);
    const other = 'https://cdn.real-debrid.test/other.mkv';
    final waiting = lane.open(other, const {});
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final asked = client.requests;
    lane.stopOpening([other]);
    final stopped = await waiting;
    expect(stopped.address, other);
    expect(stopped.heard?.answered, isFalse);
    expect(stopped.heard?.trouble, isFalse);
    expect(client.requests, asked);
    lane.giveBack('realdebrid', 3);
    expect(FastLane.countedFor('realdebrid'), 0);
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('a 429 from where a host sent its parts isn\'t taken as an expired link', () async {
    FastLane.keptOnDisk = 0;
    FastLane.loadAhead = false;
    final host = await FakeHost.start(length: 400 * mb, perConnection: 16 * mb, redirect: true);
    addTearDown(host.close);
    final lane = await FastLane.shared.wrap(host.url(), const {});
    FastLane.shared.keepOnly(lane);
    await readSome(lane, 0, 2 * mb);
    // Everything near the start is here; nothing is being fetched.
    await Future<void>.delayed(const Duration(seconds: 3));
    final redirects = host.redirects;
    host.tooManyNext = 1;
    final (_, got) = await readSome(lane, 200 * mb, mb);
    expect(got, filmBytes(200 * mb, 201 * mb));
    expect(host.refused, 1);
    // Asked again where it was, not through the host's own address (a fresh link) first.
    expect(host.redirects, redirects);
  }, timeout: const Timeout(Duration(seconds: 40)));

  test('a host that says how long to wait while the film opens is taken at its word', () async {
    FastLane.keptOnDisk = 0;
    FastLane.loadAhead = false;
    final client = ScriptClient(400 * mb, perConnection: 6 * mb);
    LaneNet.test = (_) => client;
    // The film's first answer comes; every request after it is refused for 8 s, saying wait
    // 8 s, while nothing has been shown yet (the player starts where it resumes).
    final until = DateTime.now().add(const Duration(seconds: 8));
    client
      ..retryAfter = '8'
      ..refuse = (from) => from > 0 && DateTime.now().isBefore(until) ? 429 : null;
    final lane = await FastLane.shared.wrap('https://example.test/film.mkv', const {});
    FastLane.shared.keepOnly(lane);
    final (took, got) = await readSome(lane, 200 * mb, mb);
    expect(got, filmBytes(200 * mb, 201 * mb));
    // A couple of refusals, then its wait: not asked again every second of it.
    expect(client.refused, lessThanOrEqualTo(3), reason: '${client.refusedAt}');
    expect(took, greaterThan(const Duration(seconds: 7)));
  }, timeout: const Timeout(Duration(seconds: 40)));

  test('a header a request refuses stops that request, rather than holding it', () async {
    final client = ScriptClient(64 * mb)..strict = true;
    LaneNet.test = (_) => client;
    const odd = {'X-Name': 'Café'};
    final opened = await FastLane.shared.open('https://example.test/film.mkv', odd);
    expect(opened.address, 'https://example.test/film.mkv');
    expect(client.aborted, 1);
    expect(client.requests, 0);
    // An HLS stream's lists too.
    final hls = await FastLane.shared.wrapHls('https://example.test/main.m3u8', odd);
    expect(hls, 'https://example.test/main.m3u8');
    expect(client.aborted, 2);
    expect(client.open, 0);
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('HLS segments from a debrid host count for its account, and keep to its most', () async {
    // Slow enough that the segments fetched ahead keep the account full.
    final host = await StreamHost.start(
      bandwidths: const [800000, 2000000],
      segments: 40,
      perConnection: 192 * 1024,
    );
    addTearDown(host.close);
    final here = ToHere(host.server.port);
    LaneNet.test = (_) => here;
    final lane = await FastLane.shared.wrapHls('https://cdn.real-debrid.test/main.m3u8', const {});
    expect(lane, isNot('https://cdn.real-debrid.test/main.m3u8'));
    FastLane.shared.keepOnly(lane);
    final list = addresses(await textOf(addresses(await textOf(lane)).first));
    // From here on: what the player reads, and everything the lane asks of the host.
    host.most = host.open;
    await readSome(list[0], 0, 1000);
    await Future<void>.delayed(const Duration(seconds: 3));
    // Fetching ahead, slowly: the account is full.
    expect(FastLane.countedFor('realdebrid'), 3);
    // A check before Play finds no room within its time, rather than a fourth connection.
    final check = await FastLane.shared.check(
      'https://other.real-debrid.test/x.mkv',
      const {},
      limit: const Duration(milliseconds: 1500),
    );
    expect(check.heard.answered, isFalse);
    // The account's most, and the one the player waits on.
    expect(host.most, lessThanOrEqualTo(4));
    FastLane.shared.release();
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(FastLane.countedFor('realdebrid'), 0);
  }, timeout: const Timeout(Duration(seconds: 40)));

  test('a signed segment refused after its list was read again is still renewed', () async {
    final host = await StreamHost.start(segments: 60)
      ..token = 1;
    addTearDown(host.close);
    final lane = await FastLane.shared.wrapHls(host.url, const {});
    FastLane.shared.keepOnly(lane);
    final picture = addresses(await textOf(lane)).single;
    final list = addresses(await textOf(picture));
    expect(await readAll(list[0]), host.segment('v3', 0));
    // What it fetches ahead from there is here; then the signature expires, and the host is slow
    // to answer.
    await Future<void>.delayed(const Duration(seconds: 3));
    host
      ..token = 2
      ..firstByte = const Duration(milliseconds: 1500);
    final asked = statusOf(list[40]);
    // While its request waits, the player reads the list again: the lane makes its segments anew.
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(addresses(await textOf(picture)), hasLength(60));
    // Refused as expired, the segment is found in the list read again, and renewed.
    expect(await asked, 200);
    // From whichever picture the lane is on now (a host this slow may have it step down).
    final got = '${await readAll(list[40])}';
    expect([for (var v = 0; v < 4; v++) '${host.segment('v$v', 40)}'], contains(got));
  }, timeout: const Timeout(Duration(seconds: 40)));

  test('where links land is forgotten oldest first, not all at once', () {
    addTearDown(forgetLandings);
    forgetLandings();
    final mine = Uri.parse('https://resolver.example/a');
    noteLanding(mine, Uri.parse('https://dl.real-debrid.test/a'));
    for (var i = 0; i < 499; i++) {
      noteLanding(Uri.parse('https://h$i.example/x'), Uri.parse('https://h$i.example/x'));
    }
    // Seen again: it's the newest now.
    noteLanding(mine, Uri.parse('https://dl.real-debrid.test/b'));
    for (var i = 0; i < 20; i++) {
      noteLanding(Uri.parse('https://more$i.example/x'), Uri.parse('https://more$i.example/x'));
    }
    expect(landingsKept, 500);
    expect(accountOf(mine), 'realdebrid');
    expect(landingKnown(Uri.parse('https://h0.example/y')), isFalse);
    expect(landingKnown(Uri.parse('https://h100.example/y')), isTrue);
  });

  test('a host’s connections not used for a while are closed', () async {
    final host = await FakeHost.start(length: 32 * mb);
    addTearDown(host.close);
    final lane = await FastLane.shared.wrap(host.url(), const {});
    await readSome(lane, 0, mb);
    FastLane.shared.release();
    expect(FastLane.clients, greaterThan(0));
    FastLane.ageClients(const Duration(minutes: 11));
    expect(FastLane.clients, 0);
    // The next film from it opens new ones.
    final again = await FastLane.shared.wrap(host.url(), const {});
    final (_, got) = await readSome(again, 4 * mb, mb);
    expect(got, filmBytes(4 * mb, 5 * mb));
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('a debrid account lends what it has spare to a speed test', () {
    final lane = FastLane.shared;
    expect(lane.borrow('torbox', 3), 3);
    expect(lane.borrow('torbox', 3), 0);
    lane.giveBack('torbox', 2);
    expect(lane.borrow('torbox', 3), 2);
    lane.giveBack('torbox', 3);
    expect(FastLane.countedFor('torbox'), 0);
  });

  test('a host busy for a moment isn’t taken as gone', () {
    for (final status in [429, 502, 503, 504]) {
      final a = HostAnswer(status: status);
      expect(a.gone, isFalse, reason: '$status');
      expect(a.refused, isTrue, reason: '$status');
      expect(a.trouble, isFalse, reason: '$status');
    }
    for (final status in [404, 410, 500, 501]) {
      expect(HostAnswer(status: status).gone, isTrue, reason: '$status');
    }
  });
}
