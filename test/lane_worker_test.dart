import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/lane_worker.dart';

import 'fake_hosts.dart';
import 'fast_lane_test.dart' show fetch, slowHost;

void main() {
  final file = Uint8List.fromList(List.generate(9 * 1024 * 1024 + 777, (i) => (i * 17 + 3) % 251));

  test('the lane on its own thread hands over the same bytes and says how much came in', () async {
    final host = await slowHost(file);
    addTearDown(() => host.close(force: true));
    final direct = 'http://127.0.0.1:${host.port}/film.mkv';
    final lane = await Lane.shared.wrap(direct, const {});
    addTearDown(Lane.shared.release);
    expect(lane, isNot(direct));
    expect(lane, startsWith('http://127.0.0.1:'));
    expect(await Lane.shared.onItsOwnThread, isTrue);
    Lane.shared.keepOnly(lane);
    expect(await fetch(lane), file);
    // The lane's own count reaches this thread within a moment.
    for (var i = 0; i < 20 && Lane.shared.received < file.length; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(Lane.shared.received, greaterThanOrEqualTo(file.length));
    expect(Lane.shared.playing, isNotNull);
    // An address that isn't the web is handed back as it is.
    expect(await Lane.shared.wrap('magnet:?xt=urn:btih:abc', const {}), 'magnet:?xt=urn:btih:abc');
  });

  test('opening on the lane’s thread says what the host said', () async {
    final host = await slowHost(file);
    addTearDown(() => host.close(force: true));
    addTearDown(Lane.shared.release);
    final opened = await Lane.shared.open('http://127.0.0.1:${host.port}/film.mkv', const {});
    expect(opened.address, startsWith('http://127.0.0.1:'));
    expect(opened.heard?.parts, isTrue);
    expect(opened.heard?.total, file.length);
    expect(await fetch(opened.address, 'bytes=0-99'), file.sublist(0, 100));
  });
  test('the copy playing is known until its player lets go of it', () async {
    final host = await slowHost(file);
    addTearDown(() => host.close(force: true));
    final direct = 'http://127.0.0.1:${host.port}/film.mkv';
    final opened = await Lane.shared.open(direct, const {});
    Lane.shared.keepOnly(opened.address);
    expect(Lane.shared.playingUrl, direct);
    // Its player closing lets go of it.
    Lane.shared.release(opened.address);
    expect(Lane.shared.playingUrl, isNull);
  });

  test('opening a copy that doesn’t answer in time plays it directly', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    // Takes the request and never answers.
    server.listen((_) {});
    final deadline = Lane.deadline;
    Lane.deadline = const Duration(seconds: 1);
    addTearDown(() => Lane.deadline = deadline);
    final url = 'http://127.0.0.1:${server.port}/film.mkv';
    final clock = Stopwatch()..start();
    final opened = await Lane.shared.open(url, const {});
    expect(opened.address, url);
    expect(opened.heard, isNull);
    expect(clock.elapsed, lessThan(const Duration(seconds: 4)));
  }, timeout: const Timeout(Duration(seconds: 30)));

  // Last: it ends the lane's thread for the rest of this file.
  test('a call waiting when the lane’s thread ends hears so at once', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    // Takes the request and never answers: the lane's first request waits its 10 s.
    server.listen((_) {});
    final deadline = Lane.deadline;
    Lane.deadline = const Duration(seconds: 30);
    addTearDown(() => Lane.deadline = deadline);
    expect(await Lane.shared.onItsOwnThread, isTrue);
    final url = 'http://127.0.0.1:${server.port}/film.mkv';
    final clock = Stopwatch()..start();
    final opening = Lane.shared.open(url, const {});
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await Lane.shared.stopThread();
    final opened = await opening;
    // Played directly, at once, not after the call's own limit.
    expect(opened.address, url);
    expect(clock.elapsed, lessThan(const Duration(seconds: 3)));
    // From now on the lane runs on this thread.
    expect(await Lane.shared.onItsOwnThread, isFalse);
    final host = await slowHost(file);
    addTearDown(() => host.close(force: true));
    addTearDown(Lane.shared.release);
    final lane = await Lane.shared.wrap('http://127.0.0.1:${host.port}/film.mkv', const {});
    expect(lane, isNot('http://127.0.0.1:${host.port}/film.mkv'));
    expect(await fetch(lane, 'bytes=0-99'), file.sublist(0, 100));
  }, timeout: const Timeout(Duration(seconds: 30)));
}
