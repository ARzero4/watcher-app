import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/torrents.dart';

void main() {
  final opened = DateTime(2026, 11, 10, 20);
  // A 2-hour film of 3.6 GB needs 500 kB a second.
  const total = 3600000000;

  test('the helper says whether both ends are here, and its bitrate', () {
    final h = TorrentHealth.fromJson({
      'peers': 4,
      'speed': 900000,
      'have': 10,
      'total': total,
      'head': true,
      'tail': false,
      'bitrate': 500000,
      'ready': false,
    });
    expect((h.head, h.tail, h.bitrate, h.ready), (true, false, 500000, false));
    // An older helper says nothing of them: they don't hold the film up.
    final old = TorrentHealth.fromJson({'peers': 4, 'total': total});
    expect((old.head, old.tail, old.bitrate, old.ready), (true, true, 0, null));
  });

  test('a film starts with both ends here and 1.3 times the speed it needs', () {
    final w = TorrentWatch(opened: opened, minutes: 120);
    expect(w.ready(const TorrentHealth(speed: 900000, total: total, tail: false)), isFalse);
    expect(w.ready(const TorrentHealth(speed: 900000, total: total, head: false)), isFalse);
    expect(w.ready(const TorrentHealth(speed: 600000, total: total)), isFalse);
    expect(w.ready(const TorrentHealth(speed: 650000, total: total)), isTrue);
    expect(
      w.ready(const TorrentHealth(have: total, total: total)),
      isTrue,
      reason: 'all here',
    );
  });

  test('with no length known, the helper\'s bitrate is the need, else the ends are enough', () {
    final w = TorrentWatch(opened: opened);
    expect(w.ready(const TorrentHealth(speed: 600000, bitrate: 500000, total: total)), isFalse);
    expect(w.ready(const TorrentHealth(speed: 700000, bitrate: 500000, total: total)), isTrue);
    expect(w.ready(const TorrentHealth(speed: 1, total: total)), isTrue);
  });

  test('waiting to start ends when it can start, when time runs out, or when let go', () async {
    final readings = [
      const TorrentHealth(speed: 900000, total: total, head: false, tail: false),
      null,
      const TorrentHealth(speed: 900000, total: total, tail: false),
      const TorrentHealth(speed: 900000, total: total),
    ];
    var asked = 0;
    final w = TorrentWatch(opened: opened, minutes: 120);
    expect(
      await w.untilReady(
        () async => readings[asked++],
        every: const Duration(milliseconds: 1),
        most: const Duration(seconds: 5),
      ),
      isTrue,
    );
    expect(asked, 4);

    final slow = TorrentWatch(opened: opened, minutes: 120);
    expect(
      await slow.untilReady(
        () async => const TorrentHealth(speed: 100, total: total),
        every: const Duration(milliseconds: 5),
        most: const Duration(milliseconds: 30),
      ),
      isFalse,
    );

    var wanted = true;
    asked = 0;
    final gone = TorrentWatch(opened: opened, minutes: 120);
    expect(
      await gone.untilReady(
        () async {
          asked++;
          wanted = false;
          return const TorrentHealth(speed: 100, total: total);
        },
        still: () => wanted,
        every: const Duration(milliseconds: 1),
      ),
      isFalse,
    );
    expect(asked, 1);
  });
}
