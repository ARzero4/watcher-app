// The one first-byte question every part of the app asks a host (probe.dart), what each host was
// like lately (hosts.dart), and the pass marks for a copy's bitrate (stream_info.dart).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/hosts.dart';
import 'package:watcher/player/prefs.dart';
import 'package:watcher/player/probe.dart';
import 'package:watcher/player/stream_info.dart';
import 'package:watcher/player/streams.dart' as s;

void main() {
  late HttpServer server;
  late String base;
  const size = 50 * 1024 * 1024;

  setUpAll(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://127.0.0.1:${server.port}';
    server.listen((r) async {
      final res = r.response;
      switch (r.uri.path) {
        case '/film.mkv':
          res.statusCode = 206;
          res.headers.set(HttpHeaders.contentRangeHeader, 'bytes 0-0/$size');
          res.headers.contentType = ContentType('video', 'x-matroska');
          res.add([0]);
        case '/whole.mp4':
          // A host that ignores the range and sends the file from the start.
          res.headers.contentType = ContentType('video', 'mp4');
          res.contentLength = 1000;
          res.add(List.filled(1000, 1));
        case '/gone':
          res.statusCode = 404;
        case '/locked':
          res.statusCode = 403;
        case '/page':
          res.headers.contentType = ContentType.html;
          res.write('<html>Sign in</html>');
        case '/slow':
          await Future<void>.delayed(const Duration(seconds: 3));
          res.statusCode = 206;
      }
      await res.close();
    });
  });

  tearDownAll(() => server.close(force: true));

  Uri at(String path) => Uri.parse('$base$path');

  test('a host is asked for the first byte, and its answer read the same for everyone', () async {
    final film = await askHost(at('/film.mkv'), const {});
    expect(film.parts, isTrue);
    expect(film.total, size);
    expect(film.type, 'video/x-matroska');
    expect(film.waited, isNotNull);
    expect(s.laneKnows(film), (total: size, type: 'video/x-matroska'));

    final whole = await askHost(at('/whole.mp4'), const {});
    expect(whole.parts, isFalse);
    expect(whole.total, 1000);
    expect(s.laneKnows(whole), isNull);

    expect((await askHost(at('/gone'), const {})).gone, isTrue);
    final locked = await askHost(at('/locked'), const {});
    expect(locked.refused, isTrue);
    expect(locked.gone, isFalse);
    expect((await askHost(at('/page'), const {})).html, isTrue);

    final slow = await askHost(at('/slow'), const {}, limit: const Duration(milliseconds: 300));
    expect(slow.timedOut, isTrue);
    expect(slow.trouble, isTrue);

    // Nothing listening there.
    final closed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = closed.port;
    await closed.close();
    final none = await askHost(Uri.parse('http://127.0.0.1:$port/x'), const {});
    expect(none.unreachable, isTrue);
    expect(none.gone, isTrue);
  });

  test('the player\'s check keeps its rules: only a clear no rules a copy out', () async {
    s.Stream copy(String path) => s.Stream({'url': '$base$path', 'kind': 'file', 'name': path});
    HostAnswer? heard;
    final film = copy('/film.mkv');
    expect(await s.checkStream(film, heard: (a) => heard = a), isTrue);
    expect(heard?.total, size);
    expect(film.bytes, size);
    expect(await s.checkStream(copy('/gone')), isFalse);
    // A refusal may only need what the player sends and this check doesn't: it's tried.
    expect(await s.checkStream(copy('/locked')), isNull);
    expect(await s.checkStream(copy('/page')), isFalse);
    expect(await s.checkStream(copy('/slow'), limit: const Duration(milliseconds: 300)), isNull);
  });

  test('a host that failed twice lately goes last, and is forgiven in a day', () {
    var now = DateTime(2026, 11, 8, 20);
    final hosts = Hosts(null, () => now);
    const bad = 'https://slow.example/a.mkv';
    const good = 'https://fast.example/b.mkv';
    hosts.heard(bad, const HostAnswer(timedOut: true));
    expect(hosts.troubled(bad), isFalse);
    hosts.stuck(bad);
    expect(hosts.troubled(bad), isTrue);
    expect(hosts.order([bad, good, 'file.mkv'], (x) => x), [good, 'file.mkv', bad]);
    // A copy picked by hand stays first.
    expect(hosts.order([bad, good], (x) => x, first: 1), [bad, good]);
    // An answer that came clears it.
    hosts.heard(bad, const HostAnswer(status: 206, waited: Duration(milliseconds: 400)));
    expect(hosts.troubled(bad), isFalse);
    expect(hosts.of(bad)?.waitMs, 400);
    hosts.measured(good, 4e6);
    hosts.measured(good, 2e6);
    expect(hosts.of(good)!.speed, closeTo(3.2e6, 1));
    // Trouble is only held against a host for half an hour, and everything goes after a day.
    hosts.stuck(bad);
    hosts.stuck(bad);
    now = now.add(const Duration(minutes: 31));
    expect(hosts.troubled(bad), isFalse);
    now = now.add(const Duration(hours: 24));
    expect(hosts.of(good), isNull);
  });

  test('what was learnt about hosts is there after a restart', () async {
    final folder = Directory.systemTemp.createTempSync('watcher-hosts-');
    addTearDown(() => folder.deleteSync(recursive: true));
    final file = File('${folder.path}/player.json');
    final hosts = Hosts(PlayerPrefs(file));
    hosts.measured('https://fast.example/b.mkv', 5e6);
    hosts.stuck('https://slow.example/a.mkv');
    hosts.stuck('https://slow.example/c.mkv');
    // Written a moment after the last change.
    await Future<void>.delayed(const Duration(milliseconds: 2300));
    final again = Hosts(PlayerPrefs(file));
    expect(again.of('https://fast.example/other.mkv')?.speed, 5e6);
    expect(again.troubled('https://slow.example/anything'), isTrue);
  });

  test('a copy\'s bitrate against the speed', () {
    expect(fitOf(5, 10), Fit.roomy);
    expect(fitOf(7, 10), Fit.fine);
    expect(fitOf(8.4, 10), Fit.tight);
    expect(fitOf(9, 10), Fit.slow);
    expect(playsAt(8, 10), isTrue);
    expect(playsAt(8.4, 10), isFalse);
  });
}
