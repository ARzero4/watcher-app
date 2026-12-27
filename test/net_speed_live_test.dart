import 'dart:io';

import 'range_probe_fixture.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/fast_lane.dart' show forgetLandings, noteLanding;
import 'package:watcher/player/net_speed.dart';
import 'package:watcher/player/prefs.dart';
import 'package:watcher/player/streams.dart';

void main() {
  test('a slower origin does not lower measured network capacity', () async {
    var delay = 0;
    final server = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() => server.close(force: true));
    final piece = Uint8List(64 * 1024);
    server.listen((request) async {
      try {
        await sendProbeRange(request, piece, delay: delay);
      } on Object {
        // The test let go.
      }
    });
    final dir = Directory.systemTemp.createTempSync('watcher-live');
    addTearDown(() => dir.deleteSync(recursive: true));
    final speed = NetSpeed(PlayerPrefs(File('${dir.path}/player.json')));
    final hosts = [
      Stream({'url': 'http://127.0.0.1:${server.port}/film.mkv'}),
    ];
    final seen = <double>[];
    speed.addListener(() {
      if (speed.value != null) seen.add(speed.value!);
    });
    final who = Object();
    speed.keepTesting(who, () => hosts);
    await Future<void>.delayed(const Duration(seconds: 3));
    final fast = speed.value!;
    delay = 50; // about 1.3 MB a second
    await Future<void>.delayed(const Duration(seconds: 7));
    speed.stopTesting(who);
    expect(speed.value!, greaterThanOrEqualTo(fast * .95), reason: 'seen: $seen');
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('Data Saver turned on while a list is open stops the repeated tests', () async {
    final server = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() => server.close(force: true));
    final piece = Uint8List(64 * 1024);
    var requests = 0;
    server.listen((request) async {
      requests++;
      try {
        await sendProbeRange(request, piece);
      } on Object {
        // The test let go.
      }
    });
    final dir = Directory.systemTemp.createTempSync('watcher-saver');
    addTearDown(() => dir.deleteSync(recursive: true));
    final on = ValueNotifier(const NetworkNow(key: 'wifi:home', known: true));
    final speed = NetSpeed(PlayerPrefs(File('${dir.path}/player.json')), null, null, on);
    final hosts = [
      Stream({'url': 'http://127.0.0.1:${server.port}/film.mkv'}),
    ];
    final who = Object();
    addTearDown(() => speed.stopTesting(who));
    speed.keepTesting(who, () => hosts);
    await Future<void>.delayed(const Duration(milliseconds: 4500));
    expect(requests, greaterThan(0));
    on.value = const NetworkNow(key: 'wifi:home', known: true, metered: true, dataSaver: true);
    // A test under way may finish; none starts after it.
    await Future<void>.delayed(const Duration(seconds: 3));
    final asked = requests;
    await Future<void>.delayed(const Duration(seconds: 9));
    expect(requests, asked);
  }, timeout: const Timeout(Duration(seconds: 40)));

  test('the speed test adds up several connections, as the player uses them', () async {
    final server = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() => server.close(force: true));
    final piece = Uint8List(64 * 1024);
    var open = 0, most = 0;
    server.listen((request) async {
      open++;
      most = open > most ? open : most;
      try {
        // About 1 MB a second on each connection.
        await sendProbeRange(request, piece, delay: 60);
      } on Object {
        // Let go.
      } finally {
        open--;
      }
    });
    final dir = Directory.systemTemp.createTempSync('watcher-many');
    addTearDown(() => dir.deleteSync(recursive: true));
    final speed = NetSpeed(PlayerPrefs(File('${dir.path}/player.json')));
    await speed.test([
      Stream({'url': 'http://127.0.0.1:${server.port}/film.mkv'}),
    ]);
    expect(most, greaterThan(1));
    expect(speed.value!, greaterThan(2.5e6), reason: 'more than one capped connection could give');
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('a test of a debrid copy opens only what the lane has spare on its account', () async {
    final server = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() => server.close(force: true));
    final piece = Uint8List(64 * 1024);
    var open = 0, most = 0, asked = 0;
    server.listen((request) async {
      asked++;
      open++;
      most = open > most ? open : most;
      try {
        await sendProbeRange(request, piece, delay: 20);
      } on Object {
        // Let go.
      } finally {
        open--;
      }
    });
    final url = 'http://127.0.0.1:${server.port}/film.mkv';
    // Its links land on a debrid host.
    noteLanding(Uri.parse(url), Uri.parse('https://dl.real-debrid.test/film.mkv'));
    addTearDown(forgetLandings);
    final lent = <(String, int)>[], back = <(String, int)>[];
    var spare = 0;
    final borrow = NetSpeed.borrow, giveBack = NetSpeed.giveBack;
    NetSpeed.borrow = (account, want) async {
      lent.add((account, want));
      return spare;
    };
    NetSpeed.giveBack = (account, n) => back.add((account, n));
    addTearDown(() {
      NetSpeed.borrow = borrow;
      NetSpeed.giveBack = giveBack;
    });
    final dir = Directory.systemTemp.createTempSync('watcher-debrid');
    addTearDown(() => dir.deleteSync(recursive: true));
    final copies = [
      Stream({'url': url}),
    ];
    // The lane has the account full: nothing is asked of the host.
    await NetSpeed(PlayerPrefs(File('${dir.path}/a.json'))).test(copies);
    expect(lent, [('realdebrid', 3)]);
    expect(asked, 0);
    expect(back, isEmpty);
    // One spare: one connection, given back after.
    spare = 1;
    final speed = NetSpeed(PlayerPrefs(File('${dir.path}/b.json')));
    await speed.test(copies);
    expect(asked, 1);
    expect(most, 1);
    expect(back, [('realdebrid', 1)]);
    expect(speed.value, isNotNull);
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('an origin ignoring Range is probed with one connection only', () async {
    final server = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() => server.close(force: true));
    var asked = 0;
    server.listen((request) async {
      asked++;
      try {
        request.response.statusCode = 200;
        for (var i = 0; i < 16; i++) {
          request.response.add(Uint8List(64 * 1024));
          await request.response.flush();
        }
        await request.response.close();
      } on Object {
        // The measurement can stop early.
      }
    });
    final dir = Directory.systemTemp.createTempSync('watcher-no-range');
    addTearDown(() => dir.deleteSync(recursive: true));
    final speed = NetSpeed(PlayerPrefs(File('${dir.path}/player.json')));
    await speed.test([Stream({'url': 'http://127.0.0.1:${server.port}/film.mkv'})]);
    expect(asked, 1);
    expect(speed.value, isNotNull);
  });

  test('a mismatched Content-Range cannot create a speed reading', () async {
    final server = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() => server.close(force: true));
    var asked = 0;
    server.listen((request) async {
      asked++;
      request.response
        ..statusCode = 206
        ..headers.set('content-range', 'bytes 400-500/1000');
      await request.response.close();
    });
    final dir = Directory.systemTemp.createTempSync('watcher-bad-range');
    addTearDown(() => dir.deleteSync(recursive: true));
    final speed = NetSpeed(PlayerPrefs(File('${dir.path}/player.json')));
    await speed.test([Stream({'url': 'http://127.0.0.1:${server.port}/film.mkv'})]);
    expect(asked, 1);
    expect(speed.value, isNull);
  });

  test('a speed test takes a few megabytes in all, not that much on every connection', () async {
    final server = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() => server.close(force: true));
    const size = 64 * 1024 * 1024;
    final piece = Uint8List(64 * 1024);
    var asked = 0;
    server.listen((request) async {
      final m = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(request.headers.value('range') ?? '')!;
      final from = int.parse(m[1]!);
      final to = m[2]!.isEmpty ? size - 1 : int.parse(m[2]!);
      asked += to - from + 1;
      final response = request.response
        ..statusCode = 206
        ..headers.set('content-range', 'bytes $from-$to/$size')
        ..contentLength = to - from + 1;
      try {
        for (var at = from; at <= to; at += piece.length) {
          response.add(Uint8List.sublistView(piece, 0, (to + 1 - at).clamp(0, piece.length)));
          await response.flush();
        }
        await response.close();
      } on Object {
        // Let go.
      }
    });
    final dir = Directory.systemTemp.createTempSync('watcher-cap');
    addTearDown(() => dir.deleteSync(recursive: true));
    final speed = NetSpeed(PlayerPrefs(File('${dir.path}/player.json')));
    await speed.test([
      Stream({'url': 'http://127.0.0.1:${server.port}/film.mkv'}),
    ]);
    expect(speed.value, isNotNull);
    // Six connections each asked for the whole 6 MB before.
    expect(asked, lessThanOrEqualTo(6 * 1024 * 1024 + 64), reason: 'asked for $asked bytes');
  }, timeout: const Timeout(Duration(seconds: 30)));
}
