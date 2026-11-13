import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/net_speed.dart';
import 'package:watcher/player/prefs.dart';
import 'package:watcher/player/streams.dart';

void main() {
  test('while a list is open the speed follows the connection, down as well as up', () async {
    var delay = 0;
    final server = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() => server.close(force: true));
    final piece = Uint8List(64 * 1024);
    server.listen((request) async {
      request.response.statusCode = 206;
      try {
        for (var i = 0; i < 64; i++) {
          request.response.add(piece);
          await request.response.flush();
          if (delay > 0) await Future<void>.delayed(Duration(milliseconds: delay));
        }
        await request.response.close();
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
    expect(speed.value!, lessThan(fast / 4), reason: 'seen: $seen');
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('the speed test adds up several connections, as the player uses them', () async {
    final server = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() => server.close(force: true));
    final piece = Uint8List(64 * 1024);
    var open = 0, most = 0;
    server.listen((request) async {
      request.response.statusCode = 206;
      open++;
      most = open > most ? open : most;
      try {
        // About 1 MB a second on each connection.
        for (var i = 0; i < 64; i++) {
          request.response.add(piece);
          await request.response.flush();
          await Future<void>.delayed(const Duration(milliseconds: 60));
        }
        await request.response.close();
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
