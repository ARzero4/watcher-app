// The fast lane at the connection's full speed: more connections from the start, two parts a
// request from a fast host, the start and an MP4's index together, loading ahead into the store
// while the player is paused, mirrors read together, connections kept open, and the phone's
// mobile-data rule. Every host is on this device.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/engine.dart';
import 'package:watcher/player/fast_lane.dart';
import 'package:watcher/player/lane_worker.dart';

import 'fake_hosts.dart';

const mb = 1024 * 1024;

void main() {
  tearDown(() {
    FastLane.shared.release();
    // Each test's host starts as new, whatever an earlier one on the same port taught the lane.
    FastLane.forgetHosts();
    FastLane.full = true;
    FastLane.loadAhead = true;
  });

  test('a host that caps each connection: the lane reaches many times its speed', () async {
    // Long enough for the lane to add connections, one or two a second, up to its limit.
    final host = await FakeHost.start(length: 128 * mb, perConnection: 4 * mb);
    addTearDown(host.close);
    final one = await speedOf(host.url(), range: 'bytes=0-${8 * mb - 1}');
    final lane = await FastLane.shared.wrap(host.url(), const {});
    final clock = Stopwatch()..start();
    final got = await readAll(lane);
    final fast = got.length / (clock.elapsedMicroseconds / 1e6);
    expect(got.length, 128 * mb);
    expect(got.sublist(90 * mb, 90 * mb + 64), filmBytes(90 * mb, 90 * mb + 64));
    // ignore: avoid_print
    print(
      'Capped at 32 Mbps a connection: one connection ${mbps(one)}, the lane ${mbps(fast)}, '
      '${host.most} connections at most',
    );
    expect(fast, greaterThan(one * 3));
    // Up to 8 fetching, and the one kept free for the part the player waits on.
    expect(host.most, greaterThanOrEqualTo(FastLane.mostAtOnce));
    expect(host.most, lessThanOrEqualTo(FastLane.mostAtOnce + 2));
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('a film opens with its start, the part after it and an MP4 index asked at once', () async {
    const total = 64 * mb, index = 6 * mb;
    final mp4 = Uint8List(total)
      ..setAll(0, [0, 0, 0, 24, ...'ftyp'.codeUnits, ...List.filled(16, 0)]);
    final mdat = ByteData(8)..setUint32(0, total - index - 24);
    mp4.setAll(24, [...mdat.buffer.asUint8List(0, 4), ...'mdat'.codeUnits]);
    final moov = ByteData(8)..setUint32(0, index);
    mp4.setAll(total - index, [...moov.buffer.asUint8List(0, 4), ...'moov'.codeUnits]);
    final host = await FakeHost.start(bytes: mp4, perConnection: 8 * mb);
    addTearDown(host.close);
    await FastLane.shared.wrap(host.url(), const {});
    // The player hasn't asked for anything yet.
    await Future<void>.delayed(const Duration(milliseconds: 700));
    final part = FastLane.part;
    expect(host.starts, containsAll([0, part, (total - index) ~/ part * part]));
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('a fast host gets two parts a request', () async {
    final host = await FakeHost.start(length: 160 * mb);
    addTearDown(host.close);
    final lane = await FastLane.shared.wrap(host.url(), const {});
    final got = await readAll(lane);
    expect(got.length, 160 * mb);
    expect(got.sublist(159 * mb), filmBytes(159 * mb, 160 * mb));
    // 40 parts. The first round, before the host is judged, and any part a reader waits on come
    // one a request; after that, two.
    expect(host.requests - 1, lessThan(32), reason: '${host.requests} requests');
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('connections stay open between parts and between films from one host', () async {
    final host = await FakeHost.start(length: 128 * mb, hangUps: false);
    addTearDown(host.close);
    expect(
      await readAll(await FastLane.shared.wrap(host.url('one.mkv'), const {})),
      hasLength(128 * mb),
    );
    final first = {...host.ports};
    final asked = host.requests;
    // Fewer connections than requests: one asked for its part, then the next.
    expect(first.length, lessThan(asked));
    // The next episode, from the same host.
    FastLane.shared.release();
    final ports = host.ports.length;
    expect(
      await readAll(await FastLane.shared.wrap(host.url('two.mkv'), const {})),
      hasLength(128 * mb),
    );
    // The check of the new film's size has its own connection; its parts reuse the old ones.
    expect(host.ports.length - ports, lessThan(host.requests - asked - 1));
  }, timeout: const Timeout(Duration(seconds: 30)));

  group('loading ahead while paused', () {
    late Directory dir;
    final before = FastLane.diskFolder;
    final kept = FastLane.keptOnDisk;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('watcher-lane-ahead');
      FastLane.diskFolder = () async => dir;
      FastLane.keptOnDisk = 256 * mb;
    });
    tearDown(() {
      FastLane.diskFolder = before;
      FastLane.keptOnDisk = kept;
      FastLane.shared.release();
    });

    // The player reads the first bytes and stops, as when it pauses with its own store full. A
    // plain connection, which closes at once when let go, as a player's does.
    Future<Socket> pausedReader(String lane) async {
      final at = Uri.parse(lane);
      final socket = await Socket.connect(at.host, at.port);
      socket.write('GET ${at.path} HTTP/1.1\r\nHost: ${at.host}:${at.port}\r\n\r\n');
      final first = Completer<void>();
      late final StreamSubscription<List<int>> reading;
      reading = socket.listen((_) {
        if (first.isCompleted) return;
        first.complete();
        reading.pause();
      });
      await first.future;
      return socket;
    }

    Future<int> settled(FakeHost host) async {
      var last = -1;
      for (var i = 0; i < 60 && host.sent != last; i++) {
        last = host.sent;
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
      return host.sent;
    }

    test('fills the store up to its limit, and no further', () async {
      final host = await FakeHost.start(length: 400 * mb);
      addTearDown(host.close);
      final lane = await FastLane.shared.wrap(host.url(), const {});
      final reader = await pausedReader(lane);
      addTearDown(reader.destroy);
      final sent = await settled(host);
      final part = FastLane.part;
      final far = FastLane.farAhead;
      expect(far, 32);
      // What's held in memory ahead of the player, and the store's share past it.
      expect(sent, greaterThanOrEqualTo((FastLane.ahead + far) * part));
      expect(sent, lessThanOrEqualTo((FastLane.mostAhead + far + 2) * part));
      // The store on disk stays within its limit, and what went there left memory.
      final onDisk = dir.listSync().whereType<File>().fold(0, (n, f) => n + f.lengthSync());
      expect(onDisk, lessThanOrEqualTo(FastLane.keptOnDisk));
      expect(FastLane.shared.held, lessThanOrEqualTo(FastLane.mostAhead + 2));
      // ignore: avoid_print
      print('Paused: ${sent ~/ mb} MB fetched ahead, ${onDisk ~/ mb} MB of it in the store');
    }, timeout: const Timeout(Duration(seconds: 60)));

    test('reading on takes what was loaded ahead from the store, not the host', () async {
      final host = await FakeHost.start(length: 320 * mb);
      addTearDown(host.close);
      final lane = await FastLane.shared.wrap(host.url(), const {});
      final reader = await pausedReader(lane);
      addTearDown(reader.destroy);
      // Whole parts: the check of its size took a byte more.
      final ahead = await settled(host) ~/ FastLane.part * FastLane.part;
      final asked = host.starts.length;
      reader.destroy();
      // The lane hears the paused reader has gone.
      await Future<void>.delayed(const Duration(milliseconds: 500));
      final got = await readAll(lane, range: 'bytes=0-${ahead - 1}');
      expect(got.length, ahead);
      expect(got.sublist(ahead - 64), filmBytes(ahead - 64, ahead));
      // What was loaded ahead came from the store; the host is asked only for what's past it,
      // ahead of the reader.
      final again = [
        for (final at in host.starts.skip(asked))
          if (at < ahead) at ~/ FastLane.part,
      ];
      expect(again, isEmpty, reason: 'parts asked for again');
    }, timeout: const Timeout(Duration(seconds: 60)));

    test('a player that lets go leaves the lane fetching nothing more for it', () async {
      FastLane.loadAhead = false;
      final host = await FakeHost.start(length: 400 * mb);
      addTearDown(host.close);
      final lane = await FastLane.shared.wrap(host.url(), const {});
      final reader = await pausedReader(lane);
      final before = await settled(host);
      // A skip: the player closes its connection.
      reader.destroy();
      expect(await settled(host), lessThan(before + 2 * FastLane.part));
    }, timeout: const Timeout(Duration(seconds: 60)));

    test('turned off, a paused film fetches only what is held in memory', () async {
      FastLane.loadAhead = false;
      final host = await FakeHost.start(length: 400 * mb);
      addTearDown(host.close);
      final lane = await FastLane.shared.wrap(host.url(), const {});
      final reader = await pausedReader(lane);
      addTearDown(reader.destroy);
      expect(await settled(host), lessThanOrEqualTo((FastLane.mostAhead + 2) * FastLane.part));
    }, timeout: const Timeout(Duration(seconds: 60)));
  });

  test('two mirrors are read together, each sending part of the film', () async {
    // Each host sends at most 16 MB a second in all, however many connections.
    final a = await FakeHost.start(length: 128 * mb, perHost: 16 * mb);
    final b = await FakeHost.start(length: 128 * mb, perHost: 16 * mb);
    final alone = await FakeHost.start(length: 128 * mb, perHost: 16 * mb);
    addTearDown(() async {
      await a.close();
      await b.close();
      await alone.close();
    });
    final single = await speedOf(await FastLane.shared.wrap(alone.url(), const {}));
    FastLane.shared.release();
    final lane = await FastLane.shared.wrap(
      a.url(),
      const {},
      mirrors: [(url: b.url(), headers: const <String, String>{})],
    );
    final clock = Stopwatch()..start();
    final got = await readAll(lane);
    final both = got.length / (clock.elapsedMicroseconds / 1e6);
    expect(got.sublist(50 * mb, 50 * mb + 64), filmBytes(50 * mb, 50 * mb + 64));
    // ignore: avoid_print
    print('Two mirrors: ${mbps(both)}, one host: ${mbps(single)}');
    expect(b.sent, greaterThan(16 * mb), reason: 'the mirror sent its share');
    expect(both, greaterThan(single * 1.4));
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('off full speed, a film is read over a few connections, as before', () async {
    FastLane.full = false;
    final host = await FakeHost.start(length: 64 * mb, perConnection: 4 * mb);
    addTearDown(host.close);
    expect(await readAll(await FastLane.shared.wrap(host.url(), const {})), hasLength(64 * mb));
    expect(host.most, lessThanOrEqualTo(FastLane.mostAtOnce + 1));
    expect(FastLane.atOnce, 2);
    expect(FastLane.mostAtOnce, 4);
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('full speed on Wi-Fi; on mobile data only when chosen', () {
    for (final (wifi, mobileFull, loadPaused, full, ahead) in [
      (true, false, true, true, true),
      (true, false, false, true, false),
      (false, false, true, false, false),
      (false, true, true, true, true),
      (false, true, false, true, false),
    ]) {
      expect(laneRules(wifi: wifi, mobileFull: mobileFull, loadPaused: loadPaused), (
        full: full,
        ahead: ahead,
      ), reason: 'wifi $wifi, mobileFull $mobileFull, loadPaused $loadPaused');
    }
  });

  test('a copy that needs more than the connection gives starts after a bigger fill', () {
    expect(Engine.slowFor(1.0 * mb, 4.0 * mb), isFalse);
    expect(Engine.slowFor(3.5 * mb, 4.0 * mb), isTrue);
    // Unknown either way: as before.
    expect(Engine.slowFor(null, 4.0 * mb), isFalse);
    expect(Engine.slowFor(3.5 * mb, null), isFalse);
  });

  test('what a film has used, said briefly', () {
    expect(dataUsed(0), isNull);
    expect(dataUsed(310 * mb), '310 MB used');
    expect(dataUsed(1229 * mb), '1.2 GB used');
    expect(dataUsed(12 * 1024 * mb), '12 GB used');
  });

  test('the lane counts what a film has used, until the player closes', () async {
    final host = await FakeHost.start(length: 12 * mb);
    addTearDown(host.close);
    FastLane.shared.release();
    await readAll(await FastLane.shared.wrap(host.url(), const {}));
    expect(FastLane.shared.used, greaterThanOrEqualTo(12 * mb));
    FastLane.shared.release();
    expect(FastLane.shared.used, 0);
  });

  // Timings on awkward hosts, printed as "Measured ..." lines to compare one version of the lane
  // with another. Each also checks the bytes came through right.
  group('measured', () {
    void say(String line) {
      // ignore: avoid_print
      print('Measured $line');
    }

    String ms(Duration d) => '${d.inMilliseconds} ms';

    test('opening a copy on a host slow to answer', () async {
      final host = await FakeHost.start(
        length: 64 * mb,
        perConnection: 8 * mb,
        firstByte: const Duration(milliseconds: 300),
      );
      addTearDown(host.close);
      final clock = Stopwatch()..start();
      final lane = await FastLane.shared.wrap(host.url(), const {});
      final wrapped = clock.elapsed;
      final (_, got) = await readSome(lane, 0, 256 * 1024);
      final first = clock.elapsed;
      expect(got, filmBytes(0, 256 * 1024));
      say(
        'open: address after ${ms(wrapped)}, first 256 KB after ${ms(first)}, '
        '${host.requests} requests',
      );
      // One request instead of a check and then the first part.
      expect(first, lessThan(const Duration(milliseconds: 600)));
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('a seek far ahead while the lane fetches ahead', () async {
      final host = await FakeHost.start(length: 256 * mb, perConnection: 3 * mb);
      addTearDown(host.close);
      final lane = await FastLane.shared.wrap(host.url(), const {});
      await readSome(lane, 0, 4 * mb);
      await Future<void>.delayed(const Duration(seconds: 1));
      final at = DateTime.now();
      final (took, got) = await readSome(lane, 150 * mb, 2 * mb);
      expect(got, filmBytes(150 * mb, 152 * mb));
      await Future<void>.delayed(const Duration(seconds: 3));
      final old = host.sentSince(at, below: 100 * mb);
      say(
        'seek: 2 MB at the new place after ${ms(took)}; '
        '${old ~/ 1024} KB still sent for the old place after it',
      );
      expect(old, lessThan(2 * mb), reason: 'what was fetched at the old place stopped');
    }, timeout: const Timeout(Duration(seconds: 60)));

    test('a host that redirects every part', () async {
      final host = await FakeHost.start(
        length: 64 * mb,
        perConnection: 16 * mb,
        redirect: true,
        firstByte: const Duration(milliseconds: 100),
      );
      addTearDown(host.close);
      final clock = Stopwatch()..start();
      final got = await readAll(await FastLane.shared.wrap(host.url(), const {}));
      expect(got.length, 64 * mb);
      expect(got.sublist(60 * mb, 60 * mb + 64), filmBytes(60 * mb, 60 * mb + 64));
      say(
        'redirects: 64 MB in ${ms(clock.elapsed)}, ${host.redirects} redirects '
        'for ${host.requests - host.redirects} requests',
      );
      expect(host.redirects, lessThanOrEqualTo(2));
    }, timeout: const Timeout(Duration(seconds: 60)));

    test('a host that compresses ranges when asked', () async {
      final host = await FakeHost.start(length: 32 * mb, gzip: true);
      addTearDown(host.close);
      final got = await readAll(await FastLane.shared.wrap(host.url(), const {}));
      final right =
          got.length == 32 * mb &&
          got.sublist(20 * mb, 20 * mb + 64).toString() ==
              filmBytes(20 * mb, 20 * mb + 64).toString();
      say('gzip: ${host.gzipped} of ${host.requests} answers compressed, bytes right: $right');
      expect(host.gzipped, 0);
      expect(right, isTrue);
    }, timeout: const Timeout(Duration(seconds: 60)));

    test('a connection that goes quiet in the middle of a part', () async {
      final host = await FakeHost.start(
        length: 48 * mb,
        perConnection: 8 * mb,
        stallAt: 13 * mb + 12345,
        stallFor: const Duration(seconds: 25),
      );
      addTearDown(host.close);
      final clock = Stopwatch()..start();
      final got = await readAll(await FastLane.shared.wrap(host.url(), const {}));
      expect(got.length, 48 * mb);
      expect(got.sublist(13 * mb, 13 * mb + 64 * 1024), filmBytes(13 * mb, 13 * mb + 64 * 1024));
      say('stall: 48 MB in ${ms(clock.elapsed)} (${host.stalls} stall)');
      // Taken over after about 3 seconds of nothing, not left to the 20-second wait.
      expect(clock.elapsed, lessThan(const Duration(seconds: 12)));
    }, timeout: const Timeout(Duration(seconds: 90)));

    test('two mirrors, one fast and one slow', () async {
      final fast = await FakeHost.start(length: 96 * mb, perHost: 24 * mb);
      final slow = await FakeHost.start(length: 96 * mb, perHost: 2 * mb);
      addTearDown(() async {
        await fast.close();
        await slow.close();
      });
      final lane = await FastLane.shared.wrap(
        fast.url(),
        const {},
        mirrors: [(url: slow.url(), headers: const <String, String>{})],
      );
      await Future<void>.delayed(const Duration(milliseconds: 800));
      final clock = Stopwatch()..start();
      var longest = Duration.zero, last = Duration.zero, got = 0;
      final http = HttpClient();
      addTearDown(() => http.close(force: true));
      final response = await (await http.getUrl(Uri.parse(lane))).close();
      await for (final chunk in response) {
        got += chunk.length;
        final now = clock.elapsed;
        if (now - last > longest) longest = now - last;
        last = now;
      }
      expect(got, 96 * mb);
      say(
        'mirrors 24 and 2 MB/s: 96 MB in ${ms(clock.elapsed)}, longest wait ${ms(longest)}, '
        'slow host sent ${slow.sent ~/ mb} MB',
      );
      // The near parts went to the fast host; the slow one only had a few far ahead.
      expect(slow.sent, lessThan(16 * mb));
      expect(clock.elapsed, lessThan(const Duration(seconds: 10)));
    }, timeout: const Timeout(Duration(seconds: 90)));

    test('a host that refuses more than 4 connections', () async {
      final host = await FakeHost.start(length: 64 * mb, perConnection: 4 * mb, limit: 4);
      addTearDown(host.close);
      final clock = Stopwatch()..start();
      final got = await readAll(await FastLane.shared.wrap(host.url(), const {}));
      expect(got.length, 64 * mb);
      say('refusing host: 64 MB in ${ms(clock.elapsed)}, ${host.refused} refusals');
      // Fewer at once after the first refusals, and not tried again for a minute.
      expect(host.refused, lessThan(8));
    }, timeout: const Timeout(Duration(seconds: 90)));

    test('stills for the timeline while the film plays from its start', () async {
      final host = await FakeHost.start(length: 400 * mb, perConnection: 16 * mb);
      addTearDown(host.close);
      final lane = await FastLane.shared.wrap(host.url(), const {});
      await readSome(lane, 0, 8 * mb);
      await Future<void>.delayed(const Duration(seconds: 1));
      final before = host.sent;
      final still = laneStills(lane);
      // Far past where the lane's own reading ahead gets to meanwhile (about 160 MB here).
      for (final at in [320 * mb, 360 * mb, 390 * mb]) {
        await readSome(
          still,
          at,
          512 * 1024,
        ).timeout(const Duration(seconds: 3), onTimeout: () => (Duration.zero, Uint8List(0)));
      }
      await Future<void>.delayed(const Duration(seconds: 1));
      final far = host.log.where((e) => e.$2 >= 300 * mb).fold(0, (n, e) => n + e.$3);
      say(
        'stills: ${far ~/ mb} MB fetched around the points; '
        '${(host.sent - before) ~/ mb} MB in all meanwhile',
      );
      expect(far, lessThan(8 * mb), reason: 'nothing fetched around the points looked at');
    }, timeout: const Timeout(Duration(seconds: 60)));
  });
}

// The address the timeline's stills read from.
String laneStills(String address) => FastLane.stills(address);
