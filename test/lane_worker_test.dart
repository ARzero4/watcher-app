import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/lane_worker.dart';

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
}
