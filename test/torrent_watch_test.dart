import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/stream_info.dart';
import 'package:watcher/player/streams.dart' as s;
import 'package:watcher/player/torrents.dart';

void main() {
  final opened = DateTime(2026, 11, 5, 20);
  DateTime at(int seconds) => opened.add(Duration(seconds: seconds));
  // A 2-hour film of 3.6 GB needs 500 kB a second.
  const total = 3600000000;

  test('a torrent no one shares is left after 20 seconds', () {
    final w = TorrentWatch(opened: opened, minutes: 120);
    const nobody = TorrentHealth(total: total);
    expect(w.read(nobody, now: at(10), started: false), isNull);
    expect(w.read(nobody, now: at(20), started: false), 'No one is sharing this torrent');
  });

  test('peers found but none sending: left after 30 seconds', () {
    final w = TorrentWatch(opened: opened, minutes: 120);
    const heard = TorrentHealth(seen: 12, connecting: 5, total: total);
    expect(w.read(heard, now: at(25), started: false), isNull);
    expect(w.read(heard, now: at(30), started: false), 'No one is sending this torrent');
  });

  test('a torrent far too slow to start is left; a good one is kept', () {
    final slow = TorrentWatch(opened: opened, minutes: 120);
    final good = TorrentWatch(opened: opened, minutes: 120);
    for (var t = 0; t <= 34; t += 2) {
      slow.read(
        const TorrentHealth(peers: 2, seen: 9, speed: 100000, total: total),
        now: at(t),
        started: false,
      );
      good.read(
        const TorrentHealth(peers: 9, seen: 40, speed: 2000000, total: total),
        now: at(t),
        started: false,
      );
    }
    expect(
      slow.read(
        const TorrentHealth(peers: 2, seen: 9, speed: 100000, total: total),
        now: at(36),
        started: false,
      ),
      'The torrent is too slow for this film',
    );
    expect(
      good.read(
        const TorrentHealth(peers: 9, seen: 40, speed: 2000000, total: total),
        now: at(36),
        started: false,
      ),
      isNull,
    );
  });

  test('while playing, only a minute well under the film\'s speed counts', () {
    final w = TorrentWatch(opened: opened, minutes: 120);
    String? last;
    for (var t = 0; t <= 88; t += 2) {
      last = w.read(
        const TorrentHealth(peers: 3, seen: 9, speed: 200000, total: total),
        now: at(t),
        started: true,
      );
    }
    expect(last, isNull);
    expect(
      w.read(
        const TorrentHealth(peers: 3, seen: 9, speed: 200000, total: total),
        now: at(90),
        started: true,
      ),
      'The torrent is too slow for this film',
    );
    final fine = TorrentWatch(opened: opened, minutes: 120);
    for (var t = 0; t <= 120; t += 2) {
      last = fine.read(
        const TorrentHealth(peers: 6, seen: 30, speed: 450000, total: total),
        now: at(t),
        started: true,
      );
    }
    expect(last, isNull);
  });

  test('a slow torrent is kept when what\'s still to come arrives in time', () {
    final w = TorrentWatch(opened: opened, minutes: 120);
    // 3.4 GB of 3.6 GB here: 200 MB to come at 200 kB a second takes 1,000 seconds.
    const most = TorrentHealth(peers: 3, seen: 9, speed: 200000, have: 3400000000, total: total);
    for (var t = 0; t <= 88; t += 2) {
      w.read(most, now: at(t), started: true, left: const Duration(minutes: 40));
    }
    expect(w.read(most, now: at(90), started: true, left: const Duration(minutes: 40)), isNull);
    expect(
      w.read(most, now: at(92), started: true, left: const Duration(minutes: 10)),
      'The torrent is too slow for this film',
    );
  });

  test('a film already all here is never left', () {
    final w = TorrentWatch(opened: opened, minutes: 120);
    expect(
      w.read(
        const TorrentHealth(have: total, total: total),
        now: at(60),
        started: false,
      ),
      isNull,
    );
  });

  test('torrents the add-on says no one shares go to the back', () {
    s.Stream torrent(String title) =>
        s.Stream({'url': 'magnet:?xt=urn:btih:$title', 'kind': 'torrent', 'title': title});
    final none = StreamInfo.of(torrent('1080p 👤 0'));
    final many = StreamInfo.of(torrent('1080p 👤 120'));
    expect(none.seeders, 0);
    expect(bestScore(none) > bestScore(many), isTrue);
  });
}
