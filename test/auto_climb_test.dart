// Auto moving up while a film plays, followed second by second: the fast lane filling what it
// holds ahead at the line's speed and then bringing in only what the film plays, the speed read
// from that as the player reads it, the copies Auto could move up to tested when it asks, and
// Auto's own check every few seconds. A film that started at 720p on a fast line once stayed
// there: with what's ahead full, the film brings in only its own bitrate, and on that alone no
// sharper copy ever fitted.
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/auto_probe_budget.dart';
import 'package:watcher/player/stream_info.dart';
import 'package:watcher/player/streams.dart';

const _gb = 1000 * 1000 * 1000;
const _minutes = 100;

(Stream, StreamInfo) _copy(String name, int bytes) {
  final s = Stream({'url': 'https://h.example/$name', 'name': 'Film $name', 'size': bytes});
  return (s, StreamInfo.of(s));
}

// 100 minutes: 1 GB needs about 0.17 MB/s, 4 GB 0.67 MB/s, 30 GB 5 MB/s.
final _copies = [_copy('720p', _gb), _copy('1080p', 4 * _gb), _copy('2160p', 30 * _gb)];

double _need((Stream, StreamInfo) c) => c.$2.bytes! / (_minutes * 60);

String _name(Stream s) => s.url.split('/').last;

// Plays [seconds] of the film from 720p and returns the copies it played, in order. [line] is the
// connection (bytes a second), [hosts] each copy's host, by name (the line's speed where not
// given). [lineCounts]: whether Auto may climb on the line's speed (climbSpeed) or, as before,
// only on what the film brings in.
List<String> _watch({
  required double line,
  Map<String, double> hosts = const {},
  bool lineCounts = true,
  int seconds = 600,
}) {
  const holdsAhead = 60.0;
  var here = _copies.first;
  var ahead = 10.0;
  var lastMove = -1000;
  var lineSeen = 0.0;
  var fetched = 0.0;
  var arriving = 0.0;
  final tested = <String, double>{};
  final played = [_name(here.$1)];
  double hostOf(Stream s) => min(line, hosts[_name(s)] ?? line);

  for (var t = 1; t <= seconds; t++) {
    // A second played; the lane tops what it holds ahead back up as fast as the host brings it.
    final need = _need(here);
    ahead = max(0.0, ahead - 1);
    final room = (holdsAhead - ahead) * need + need;
    final got = min(hostOf(here.$1), room);
    ahead += got / need;
    fetched += got;
    // The player's reading of the speed, every 5 s: what the lane brought in over that time.
    // The line's own speed is raised by any reading over it (net_speed.dart's saw).
    if (t % 5 != 0) continue;
    arriving = fetched / 5;
    fetched = 0;
    lineSeen = max(lineSeen, arriving);
    // Auto's check (watch_page.dart's adapt): allow a short recovery after a move and require
    // enough ahead to prove a switch without risking the playing copy.
    if (t - lastMove < 30 || ahead < 15) continue;
    final speed = lineCounts ? climbSpeed(arriving: arriving, line: lineSeen) : arriving;
    final (move, testFirst) = climbTarget(
      _copies,
      here,
      speed: speed,
      minutes: _minutes,
      proven: (x) {
        final s = tested[x.url];
        return s != null && s >= _need(_copies.firstWhere((c) => c.$1 == x)) * hostMargin;
      },
    );
    if (testFirst) {
      // testAhead: the copies Auto could move up to, tested beside the film.
      for (final x in upCopies(_copies, here.$2, speed: speed, minutes: _minutes)) {
        tested[x.url] = hostOf(x);
      }
    }
    if (move != null) {
      here = _copies.firstWhere((c) => c.$1 == move);
      played.add(_name(move));
      lastMove = t;
      // Moved once its stretch from here was fetched ahead (moveWhenReady).
      ahead = 10;
    }
  }
  return played;
}

void main() {
  test(
    'Auto keeps a bounded probe budget replenished for newly found copies',
    () {
      const mb = 1024 * 1024;
      final at = DateTime(2027);
      final budget = AutoProbeBudget(initial: 48 * mb, now: at);

      budget.spend(48 * mb);
      expect(budget.available, 0);

      budget.update(
        now: at.add(const Duration(minutes: 4)),
        maximum: 48 * mb,
        refill: 4 * mb,
      );
      expect(budget.available, 0);

      budget.update(
        now: at.add(const Duration(minutes: 10)),
        maximum: 48 * mb,
        refill: 12 * mb,
      );
      expect(budget.available, 24 * mb);

      budget.update(
        now: at.add(const Duration(minutes: 70)),
        maximum: 48 * mb,
        refill: 12 * mb,
      );
      expect(budget.available, 48 * mb);

      budget.update(
        now: at.add(const Duration(minutes: 71)),
        maximum: 4 * mb,
        refill: mb,
      );
      expect(budget.available, 4 * mb);

      budget.spend(4 * mb);
      budget.update(
        now: at.add(const Duration(minutes: 76)),
        maximum: 4 * mb,
        refill: mb,
      );
      expect(budget.available, mb);
    },
  );

  test('a higher quality playlist can be considered once its measured need is known', () {
    final playlist = Stream({'url': 'https://h.example/4k.m3u8', 'name': '4K', 'kind': 'hls'});
    final copies = [_copies.first, (playlist, StreamInfo.of(playlist))];
    double? need(Stream s) => s == playlist ? 2e6 : null;
    expect(upCopies(copies, copies.first.$2, speed: 10e6, minutes: _minutes,
        measuredNeed: need), [playlist]);
    final (move, _) = climbTarget(copies, copies.first, speed: 10e6,
      minutes: _minutes, measuredNeed: need, proven: (_) => true, preferHeight: true);
    expect(move, playlist);
  });

  test('Auto prefers a sharper sustainable encode over a larger file', () {
    final copies = [_copy('1080p', 10 * _gb), _copy('2160p', 6 * _gb)];
    final (move, _) = climbTarget(copies, copies.first, speed: 10e6,
      minutes: _minutes, proven: (_) => true, preferHeight: true);
    expect(move, copies.last.$1);
  });

  test(
    'Auto can climb from a playing torrent to a sharper sustainable stream',
    () {
      final torrent = Stream({
        'url': 'magnet:?xt=urn:btih:720p',
        'name': 'Film 720p',
        'kind': 'torrent',
        'size': _gb,
      });
      final web = _copy('2160p', 30 * _gb);
      final playing = (torrent, StreamInfo.of(torrent));
      final (move, testFirst) = climbTarget(
        [playing, web],
        playing,
        speed: 50e6,
        minutes: _minutes,
        proven: (_) => true,
        preferHeight: true,
      );
      expect(move, web.$1);
      expect(testFirst, isFalse);
    },
  );
  test('on a fast line a film that starts at 720p moves up to what the line carries', () {
    // 3 MB/s carries 1080p (0.67 MB/s) with room, not 2160p (5 MB/s).
    expect(_watch(line: 3e6), ['720p', '1080p']);
  });

  test('on what the film brings in alone, it never left 720p (the old way)', () {
    expect(_watch(line: 3e6, lineCounts: false), ['720p']);
  });

  test('a very fast line gets to the sharpest copy', () {
    // The readings average the lane's bursts with its waits, so the first ones are under the
    // line: it may go by 1080p on the way.
    expect(_watch(line: 50e6).last, '2160p');
  });

  test('a sharper copy on a slow host is tested and left alone', () {
    // 1080p's host brings 0.5 MB/s, short of 0.67 MB/s with its margin; 2160p's too slow too.
    expect(_watch(line: 50e6, hosts: {'1080p': 0.5e6, '2160p': 0.5e6}), ['720p']);
  });

  test('a slow line stays on what it carries', () {
    // 0.5 MB/s: 1080p needs 0.67 MB/s.
    expect(_watch(line: 0.5e6), ['720p']);
  });

  test('it moves up within a few minutes, not at the end of the film', () {
    final first = <int>[];
    for (final seconds in [60, 120, 180, 240]) {
      if (_watch(line: 3e6, seconds: seconds).length > 1) first.add(seconds);
    }
    expect(first, isNotEmpty);
    expect(first.first, lessThanOrEqualTo(180));
  });
}
