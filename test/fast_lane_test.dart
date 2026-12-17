import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/fast_lane.dart';

import 'fake_hosts.dart';

// A host that caps each connection at about 4 MB a second, as many do.
Future<HttpServer> slowHost(Uint8List file, {bool ranges = true}) async {
  final server = await HttpServer.bind('127.0.0.1', 0);
  server.listen((request) async {
    final response = request.response;
    var from = 0, to = file.length - 1;
    final m = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(request.headers.value('range') ?? '');
    if (ranges && m != null) {
      from = int.parse(m[1]!);
      if (m[2]!.isNotEmpty) to = int.parse(m[2]!).clamp(0, file.length - 1);
      response
        ..statusCode = 206
        ..headers.set('content-range', 'bytes $from-$to/${file.length}');
    }
    response.headers.contentType = ContentType('video', 'x-matroska');
    response.contentLength = to - from + 1;
    try {
      for (var at = from; at <= to; at += 128 * 1024) {
        response.add(Uint8List.sublistView(file, at, (at + 128 * 1024).clamp(0, to + 1)));
        await response.flush();
        await Future<void>.delayed(const Duration(milliseconds: 30));
      }
      await response.close();
    } on Object {
      // The reader let go.
    }
  });
  return server;
}

Future<Uint8List> fetch(String url, [String? range]) async {
  final http = HttpClient();
  try {
    final request = await http.getUrl(Uri.parse(url));
    if (range != null) request.headers.set('range', range);
    final response = await request.close();
    final bytes = BytesBuilder();
    await response.forEach(bytes.add);
    return bytes.takeBytes();
  } finally {
    http.close(force: true);
  }
}

void main() {
  final file = Uint8List.fromList(
    List.generate(16 * 1024 * 1024 + 12345, (i) => (i * 31 + 7) % 251),
  );

  test('the fast lane hands over the same bytes, faster than one connection', () async {
    final host = await slowHost(file);
    addTearDown(() => host.close(force: true));
    final direct = 'http://127.0.0.1:${host.port}/film.mkv';
    final lane = await FastLane.shared.wrap(direct, const {});
    addTearDown(FastLane.shared.release);
    expect(lane, isNot(direct));
    expect(lane, startsWith('http://127.0.0.1:'));

    final clock = Stopwatch()..start();
    final through = await fetch(lane);
    final fast = clock.elapsedMilliseconds;
    expect(through.length, file.length);
    expect(through, file);

    clock.reset();
    await fetch(direct, 'bytes=0-');
    final slow = clock.elapsedMilliseconds;
    expect(fast, lessThan(slow * 0.6), reason: 'lane ${fast}ms, one connection ${slow}ms');

    // The first bytes after a jump deep into a part come at once, not after the bytes before
    // them. A fresh start, so nothing fetched above helps.
    final fresh = await FastLane.shared.wrap(direct, const {});
    clock.reset();
    final http = HttpClient();
    final request = await http.getUrl(Uri.parse(fresh));
    request.headers.set('range', 'bytes=15000000-');
    final first = await (await request.close()).first;
    expect(first.take(4).toList(), file.sublist(15000000, 15000004));
    expect(clock.elapsedMilliseconds, lessThan(300));
    http.close(force: true);

    // A part from the middle, as after a seek, and the end of the file, as an index is read.
    final middle = await fetch(fresh, 'bytes=5000000-5000099');
    expect(middle, Uint8List.sublistView(file, 5000000, 5000100));
    // Bytes before where the jump landed, from the same part: fetched again from there.
    final before = await fetch(fresh, 'bytes=14000000-14000099');
    expect(before, Uint8List.sublistView(file, 14000000, 14000100));
    final end = await fetch(fresh, 'bytes=-100');
    expect(end, Uint8List.sublistView(file, file.length - 100));
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('a host that caps each connection gets more of them while that helps', () async {
    // Long enough for the lane to find the host's limit past the connections it starts with.
    final big = Uint8List(96 * 1024 * 1024);
    var open = 0, most = 0;
    final server = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      final m = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(request.headers.value('range') ?? '')!;
      final from = int.parse(m[1]!);
      final to = m[2]!.isEmpty ? big.length - 1 : int.parse(m[2]!);
      final response = request.response
        ..statusCode = 206
        ..headers.set('content-range', 'bytes $from-$to/${big.length}')
        ..contentLength = to - from + 1;
      open++;
      most = open > most ? open : most;
      try {
        // About 1 MB a second on each connection.
        for (var at = from; at <= to; at += 64 * 1024) {
          response.add(Uint8List.sublistView(big, at, (at + 64 * 1024).clamp(0, to + 1)));
          await response.flush();
          await Future<void>.delayed(const Duration(milliseconds: 60));
        }
        await response.close();
      } on Object {
        // Let go.
      } finally {
        open--;
      }
    });
    final lane = await FastLane.shared.wrap('http://127.0.0.1:${server.port}/big.mkv', const {});
    addTearDown(FastLane.shared.release);
    expect((await fetch(lane)).length, big.length);
    expect(most, greaterThan(FastLane.atOnce + 1), reason: 'connections at most: $most');
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('the same file on two hosts comes from both, and a different file is left out', () async {
    final other = Uint8List.fromList(List.generate(file.length, (i) => (i * 7) % 253));
    final a = await slowHost(file), b = await slowHost(file), c = await slowHost(other);
    addTearDown(() async {
      await a.close(force: true);
      await b.close(force: true);
      await c.close(force: true);
    });
    String at(HttpServer h) => 'http://127.0.0.1:${h.port}/film.mkv';
    final lane = await FastLane.shared.wrap(
      at(a),
      const {},
      mirrors: [
        (url: at(b), headers: const <String, String>{}),
        (url: at(c), headers: const <String, String>{}),
      ],
    );
    addTearDown(FastLane.shared.release);
    // Give the mirrors their check before the film is read.
    await Future<void>.delayed(const Duration(milliseconds: 800));
    final got = await fetch(lane);
    expect(got, file, reason: 'every byte the same, wherever it came from');
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('a film let go while the player has stopped reading ends its answer', () async {
    final host = await slowHost(file);
    addTearDown(() => host.close(force: true));
    final lane = await FastLane.shared.wrap('http://127.0.0.1:${host.port}/film.mkv', const {});
    addTearDown(FastLane.shared.release);
    final http = HttpClient();
    addTearDown(() => http.close(force: true));
    final response = await (await http.getUrl(Uri.parse(lane))).close();
    final ended = Completer<void>();
    var got = 0;
    var paused = false;
    late final StreamSubscription<List<int>> reading;
    reading = response.listen(
      (chunk) {
        got += chunk.length;
        // The player stops reading after the first bytes, as when it pauses.
        if (!paused) {
          paused = true;
          reading.pause();
        }
      },
      onDone: () => ended.isCompleted ? null : ended.complete(),
      onError: (Object _) => ended.isCompleted ? null : ended.complete(),
    );
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    FastLane.shared.release();
    reading.resume();
    await ended.future.timeout(const Duration(seconds: 10));
    expect(got, lessThan(file.length));
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('a switch that doesn’t happen lets go of what was fetched for it', () async {
    final host = await slowHost(file);
    addTearDown(() => host.close(force: true));
    addTearDown(FastLane.shared.release);
    final url = 'http://127.0.0.1:${host.port}/film.mkv';
    // Too short a wait for the parts to arrive.
    final ready = await FastLane.shared.warm(
      url,
      const {},
      fraction: 0.5,
      bytesPerSecond: 1024 * 1024,
      limit: const Duration(milliseconds: 50),
    );
    expect(ready, isFalse);
    expect(FastLane.shared.films, 0);
    expect(FastLane.shared.parts, 0);

    // In time, but the player went elsewhere.
    expect(
      await FastLane.shared.warm(url, const {}, fraction: 0.5, bytesPerSecond: 1024 * 1024),
      isTrue,
    );
    expect(FastLane.shared.parts, greaterThan(0));
    FastLane.shared.unwarm(url);
    expect(FastLane.shared.films, 0);
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('only the film the player went on with is kept', () async {
    final a = await slowHost(file), b = await slowHost(file);
    addTearDown(() async {
      await a.close(force: true);
      await b.close(force: true);
    });
    addTearDown(FastLane.shared.release);
    final first = await FastLane.shared.wrap('http://127.0.0.1:${a.port}/film.mkv', const {});
    // A slow answer for a copy the player has since moved on from.
    final stale = await FastLane.shared.wrap('http://127.0.0.1:${b.port}/film.mkv', const {});
    expect(FastLane.shared.films, 2);
    FastLane.shared.discard(stale);
    expect(FastLane.shared.films, 1);
    // The same copy again (a reconnect) reuses its parts, and giving back the second address
    // leaves the first alone.
    final again = await FastLane.shared.wrap('http://127.0.0.1:${a.port}/film.mkv', const {});
    expect(again, first);
    FastLane.shared.discard(again);
    expect(FastLane.shared.films, 1);
    FastLane.shared.keepOnly(first);
    expect(FastLane.shared.films, 1);
    expect((await fetch(first, 'bytes=0-99')), Uint8List.sublistView(file, 0, 100));
    // A film the player reads directly lets go of them all.
    FastLane.shared.keepOnly('http://elsewhere.example/film.mkv');
    expect(FastLane.shared.films, 0);
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('a host that won’t give parts of a file is played directly', () async {
    final host = await slowHost(Uint8List(8 * 1024 * 1024), ranges: false);
    addTearDown(() => host.close(force: true));
    final direct = 'http://127.0.0.1:${host.port}/film.mkv';
    expect(await FastLane.shared.wrap(direct, const {}), direct);
    expect(
      await FastLane.shared.wrap('/films/on/this/device.mkv', const {}),
      '/films/on/this/device.mkv',
    );
  });

  Uint8List box(String type, int size) {
    final b = ByteData(8)..setUint32(0, size);
    return Uint8List.fromList([...b.buffer.asUint8List(0, 4), ...type.codeUnits]);
  }

  test('an MP4 says where its index is from its first boxes', () {
    // The index after the pictures and sound, as most files keep it.
    final ftyp = [...box('ftyp', 24), ...List.filled(16, 0)];
    final after = Uint8List.fromList([...ftyp, ...box('mdat', 30000000), ...List.filled(64, 0)]);
    expect(mp4Index(after, 40000000), (from: 30000024, to: 39999999));
    // The index first, bigger than the part read.
    final first = Uint8List.fromList([...ftyp, ...box('moov', 9000000), ...List.filled(64, 0)]);
    expect(mp4Index(first, 40000000), (from: 24, to: 9000023));
    // A 64-bit size for a big mdat.
    final big = ByteData(16)
      ..setUint32(0, 1)
      ..setUint32(4, 0x6d646174)
      ..setUint64(8, 5000000000);
    final wide = Uint8List.fromList([...ftyp, ...big.buffer.asUint8List(), ...List.filled(8, 0)]);
    expect(mp4Index(wide, 5100000000), (from: 5000000024, to: 5099999999));
    // Not an MP4, or one whose start doesn't add up.
    expect(mp4Index(Uint8List.fromList([0x1a, 0x45, 0xdf, 0xa3, 0, 0, 0, 0]), 1000), isNull);
    expect(mp4Index(Uint8List.fromList([...ftyp, ...box('mdat', 4)]), 1000), isNull);
    expect(mp4Index(Uint8List.fromList([...ftyp, ...box('mdat', 2000)]), 1000), isNull);
  });

  test('a switch to an MP4 fetches all of its index, not only the last part', () async {
    const total = 40 * 1024 * 1024, index = 10 * 1024 * 1024;
    final mp4 = Uint8List(total)
      ..setAll(0, [...box('ftyp', 24), ...List.filled(16, 0)])
      ..setAll(24, box('mdat', total - index - 24))
      ..setAll(total - index, box('moov', index));
    final host = await slowHost(mp4);
    addTearDown(() => host.close(force: true));
    addTearDown(FastLane.shared.release);
    final url = 'http://127.0.0.1:${host.port}/film.mp4';
    expect(
      await FastLane.shared.warm(url, const {}, fraction: 0, bytesPerSecond: 100 * 1024),
      isTrue,
    );
    // The start, the stretch after it, and the index's three parts.
    expect(FastLane.shared.parts, 5);
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('mirrors are looked for once a film, each host once', () async {
    final a = await slowHost(file), b = await slowHost(file);
    addTearDown(() async {
      await a.close(force: true);
      await b.close(force: true);
    });
    addTearDown(FastLane.shared.release);
    String at(HttpServer h) => 'http://127.0.0.1:${h.port}/film.mkv';
    final mirrors = [
      (url: at(b), headers: const <String, String>{}),
      (url: at(b), headers: const <String, String>{}),
    ];
    final first = await FastLane.shared.wrap(at(a), const {}, mirrors: mirrors);
    await Future<void>.delayed(const Duration(milliseconds: 800));
    // A reconnect wraps the same film again.
    final again = await FastLane.shared.wrap(at(a), const {}, mirrors: mirrors);
    expect(again, first);
    await Future<void>.delayed(const Duration(milliseconds: 800));
    expect(FastLane.shared.hosts, [2]);
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('parts hold memory only once they are being fetched', () async {
    // Long enough for many parts to queue ahead of the reader.
    final host = await slowHost(Uint8List(80 * 1024 * 1024));
    addTearDown(() => host.close(force: true));
    addTearDown(FastLane.shared.release);
    final lane = await FastLane.shared.wrap('http://127.0.0.1:${host.port}/film.mkv', const {});
    final http = HttpClient();
    addTearDown(() => http.close(force: true));
    final response = await (await http.getUrl(Uri.parse(lane))).close();
    final first = Completer<void>();
    final reading = response.listen((_) => first.isCompleted ? null : first.complete());
    addTearDown(reading.cancel);
    await first.future;
    reading.pause();
    expect(FastLane.shared.parts, greaterThan(FastLane.atOnce + 1));
    expect(FastLane.shared.held, lessThanOrEqualTo(FastLane.atOnce + 1));
  }, timeout: const Timeout(Duration(seconds: 30)));

  group('opening a copy', () {
    tearDown(FastLane.shared.release);

    test('the first request is the check: one request, and what the host said', () async {
      final host = await FakeHost.start(length: 40 * 1024 * 1024, perConnection: 2 * 1024 * 1024);
      addTearDown(host.close);
      final opened = await FastLane.shared.open(host.url(), const {});
      expect(opened.address, startsWith('http://127.0.0.1:${FastLane.shared.port}/'));
      final heard = opened.heard!;
      expect(heard.parts, isTrue);
      expect(heard.total, 40 * 1024 * 1024);
      expect(heard.type, 'video/mp4');
      expect(heard.waited, isNotNull);
      final (_, got) = await readSome(opened.address, 0, 64 * 1024);
      expect(got, filmBytes(0, 64 * 1024));
      // No separate check: the start was asked for once. A host nothing is known of opens in
      // order: nothing past the first part until the player shows its picture.
      expect(host.starts.where((s) => s == 0), hasLength(1));
      expect(host.starts.where((s) => s >= FastLane.part), isEmpty);
      FastLane.shared.pictured(opened.address);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(host.starts.where((s) => s >= FastLane.part), isNotEmpty);
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('a host whose connections add up opens with the part after the start too', () async {
      final host = await FakeHost.start(length: 40 * 1024 * 1024, perConnection: 2 * 1024 * 1024);
      addTearDown(host.close);
      addTearDown(FastLane.forgetHosts);
      FastLane.knowHost(Uri.parse(host.url()));
      final opened = await FastLane.shared.open(host.url(), const {});
      final (_, got) = await readSome(opened.address, 0, 64 * 1024);
      expect(got, filmBytes(0, 64 * 1024));
      // While the player waits for its first bytes only the part after it is fetched too (and
      // the rest of the first part, in stretches over connections of their own).
      expect(host.starts.where((s) => s == 0), hasLength(1));
      expect(host.starts.where((s) => s >= FastLane.part).toSet(), {FastLane.part});
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('a copy the lane can’t carry is played directly, with what the host said', () async {
      final whole = await slowHost(Uint8List(8 * 1024 * 1024), ranges: false);
      addTearDown(() => whole.close(force: true));
      final direct = 'http://127.0.0.1:${whole.port}/film.mkv';
      final opened = await FastLane.shared.open(direct, const {});
      expect(opened.address, direct);
      expect(opened.heard!.status, 200);
      expect(opened.heard!.parts, isFalse);
      // A file that isn't there, and a host that isn't.
      final gone = await FastLane.shared.open('http://127.0.0.1:${whole.port}/x', const {});
      expect(gone.heard!.answered, isTrue);
      final socket = await ServerSocket.bind('127.0.0.1', 0);
      final port = socket.port;
      await socket.close();
      final nobody = await FastLane.shared.open('http://127.0.0.1:$port/film.mkv', const {});
      expect(nobody.heard!.unreachable, isTrue);
      expect(FastLane.shared.films, 0);
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('the player’s own check passed in is taken as known', () async {
      final host = await FakeHost.start(length: 40 * 1024 * 1024);
      addTearDown(host.close);
      final opened = await FastLane.shared.open(
        host.url(),
        const {},
        known: (total: 40 * 1024 * 1024, type: 'video/mp4'),
      );
      expect(opened.heard, isNull);
      expect(await readAll(opened.address, range: 'bytes=0-99'), filmBytes(0, 100));
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('where the film resumes and an MKV’s index are fetched with the start', () async {
      const total = 96 * 1024 * 1024, cues = 90 * 1024 * 1024 + 4321;
      final mkv = Uint8List(total)..setAll(0, mkvStart(cues));
      final host = await FakeHost.start(bytes: mkv, perConnection: 8 * 1024 * 1024);
      addTearDown(host.close);
      addTearDown(FastLane.forgetHosts);
      // A host whose connections add up: all at once, with the parts after them.
      FastLane.knowHost(Uri.parse(host.url('film.mkv')));
      await FastLane.shared.open(host.url('film.mkv'), const {}, resume: 0.5);
      await Future<void>.delayed(const Duration(milliseconds: 700));
      final part = FastLane.part;
      final middle = total ~/ 2 ~/ part * part;
      expect(host.starts, containsAll([0, part, middle, cues ~/ part * part]));
    }, timeout: const Timeout(Duration(seconds: 30)));

    test(
      'on a host nothing is known of: the header, then the index, then where it resumes',
      () async {
        const total = 96 * 1024 * 1024, cues = 90 * 1024 * 1024 + 4321;
        final mkv = Uint8List(total)..setAll(0, mkvStart(cues));
        final host = await FakeHost.start(
          bytes: mkv,
          perConnection: 8 * 1024 * 1024,
          firstByte: const Duration(milliseconds: 100),
        );
        addTearDown(host.close);
        final opened = await FastLane.shared.open(host.url('film.mkv'), const {}, resume: 0.5);
        await Future<void>.delayed(const Duration(milliseconds: 1500));
        final middle = total ~/ 2 ~/ FastLane.part * FastLane.part;
        // One after another, each asked for as the one before ends; the header only its first
        // 1 MB, the index only its first 1 MB, and nothing else until the picture.
        expect(host.starts, [0, cues, middle]);
        expect(host.sent, FastLane.firstAsk * 2 + FastLane.part);
        // The player reads on past the header: the rest of it comes then.
        final (_, rest) = await readSome(opened.address, FastLane.firstAsk, 64 * 1024);
        expect(rest, Uint8List.sublistView(mkv, FastLane.firstAsk, FastLane.firstAsk + 64 * 1024));
        expect(host.starts[3], FastLane.firstAsk);
      },
      timeout: const Timeout(Duration(seconds: 30)),
    );

    test('an MKV says where its index is from its first bytes', () {
      expect(mkvIndex(mkvStart(5000000), 90000000), (
        from: 5000000,
        to: 5000000 + FastLane.part - 1,
      ));
      // Near the end, no further than the file.
      expect(mkvIndex(mkvStart(8999000), 9000000), (from: 8999000, to: 8999999));
      expect(mkvIndex(Uint8List.fromList([0, 0, 0, 24, ...'ftyp'.codeUnits]), 9000000), isNull);
      // A table that doesn't name the index.
      expect(mkvIndex(mkvStart(5000000, id: 0x1254C367), 9000000), isNull);
    });

    test('a host that redirects every part is asked directly after the first', () async {
      FastLane.loadAhead = false;
      addTearDown(() => FastLane.loadAhead = true);
      final host = await FakeHost.start(length: 256 * 1024 * 1024, redirect: true);
      addTearDown(host.close);
      final lane = await FastLane.shared.wrap(host.url(), const {});
      final first = await readAll(lane, range: 'bytes=0-${24 * 1024 * 1024 - 1}');
      expect(first.length, 24 * 1024 * 1024);
      expect(host.redirects, 1);
      // The address it sent on to expires: the lane goes back to the host's own, once.
      host.expired = true;
      final (_, rest) = await readSome(lane, 200 * 1024 * 1024, 1024 * 1024);
      expect(rest.sublist(0, 64), filmBytes(200 * 1024 * 1024, 200 * 1024 * 1024 + 64));
      expect(host.forbidden, greaterThan(0));
      // Each refusal sends the lane back once; parts already on their way to the host's own
      // address meanwhile are each sent on too (on a slower computer, a few of them).
      expect(host.redirects, lessThanOrEqualTo(1 + host.forbidden + FastLane.mostAtOnce));
    }, timeout: const Timeout(Duration(seconds: 30)));
  });

  test('debrid hosts are known by name', () {
    for (final h in [
      'https://abc.download.real-debrid.com/d/X/film.mkv',
      'https://x.alldebrid.com/f/film.mkv',
      'https://dl.premiumize.me/x',
      'https://store-1.torbox.app/x',
    ]) {
      expect(debridHost(Uri.parse(h)), isTrue, reason: h);
    }
    expect(debridHost(Uri.parse('https://cdn.example.com/film.mkv')), isFalse);
  });

  test('the timeline’s stills have an address of their own, only for the lane', () {
    const lane = 'http://127.0.0.1:5000/0123456789abcdef/film.mkv';
    expect(FastLane.stills(lane), 'http://127.0.0.1:5000/0123456789abcdef~still/film.mkv');
    // The torrent helper, a downloaded file and the web are left as they are.
    for (final other in [
      'http://127.0.0.1:6000/torrents/1/stream/0',
      '/films/film.mkv',
      'https://cdn.example.com/film.mkv',
    ]) {
      expect(FastLane.stills(other), other);
    }
  });

  test('a film read again comes from this device, not the host', () async {
    // Long enough that the lane lets its first parts go from memory once the end is read.
    final film = Uint8List.fromList(List.generate(120 * 1024 * 1024, (i) => (i * 13 + 5) % 253));
    final dir = Directory.systemTemp.createTempSync('watcher-lane-test');
    final before = FastLane.diskFolder;
    FastLane.diskFolder = () async => dir;
    addTearDown(() {
      FastLane.diskFolder = before;
      FastLane.shared.release();
    });
    // A host that counts the parts asked of it.
    var asked = 0;
    final server = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      final response = request.response;
      final m = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(request.headers.value('range') ?? '');
      final from = m == null ? 0 : int.parse(m[1]!);
      final to = m == null || m[2]!.isEmpty ? film.length - 1 : int.parse(m[2]!);
      if (from > 0 || to > 0) asked++;
      response
        ..statusCode = 206
        ..headers.set('content-range', 'bytes $from-$to/${film.length}')
        ..contentLength = to - from + 1;
      response.add(Uint8List.sublistView(film, from, to + 1));
      await response.close();
    });
    final lane = await FastLane.shared.wrap('http://127.0.0.1:${server.port}/film.mkv', const {});
    FastLane.shared.keepOnly(lane);
    expect(await fetch(lane), film);
    // The player goes back to near the start and reads on, as after an audio track change.
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(dir.listSync().whereType<File>().any((f) => f.lengthSync() > 0), isTrue);
    final askedBefore = asked;
    expect(await fetch(lane, 'bytes=1000-8000000'), Uint8List.sublistView(film, 1000, 8000001));
    expect(asked, askedBefore, reason: 'the parts came from the copy on this device');
  });

  test('a film with nothing left to fetch stops ticking, and starts again with a fetch', () async {
    final host = await slowHost(file);
    addTearDown(() => host.close(force: true));
    addTearDown(FastLane.shared.release);
    final lane = await FastLane.shared.wrap('http://127.0.0.1:${host.port}/film.mkv', const {});
    FastLane.shared.keepOnly(lane);
    expect(await fetch(lane), file);
    expect(FastLane.shared.ticking, isTrue);
    // A few seconds with nothing to fetch.
    for (var i = 0; i < 50 && FastLane.shared.ticking; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(FastLane.shared.ticking, isFalse);
    // A part let go and read again is fetched, with the ticks on.
    final again = await FastLane.shared.wrap('http://127.0.0.1:${host.port}/other.mkv', const {});
    expect(FastLane.shared.ticking, isTrue);
    expect(await fetch(again, 'bytes=0-99'), file.sublist(0, 100));
  }, timeout: const Timeout(Duration(seconds: 60)));
}
