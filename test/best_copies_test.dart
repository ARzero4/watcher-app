// Only the best copies (best_copies.dart): one score per copy on a table of copies, the copy a
// film starts on, the short Quality list, the copy remembered once it played a film through, the
// move off a slow start, and the tests made before Play. Nothing here reaches the internet: tests
// are fakes, and the clock is fixed.
import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/data/catalogue.dart' as data;
import 'package:watcher/player/best_copies.dart';
import 'package:watcher/player/decoders.dart';
import 'package:watcher/player/fast_lane.dart' show forgetLandings, noteLanding;
import 'package:watcher/player/hosts.dart';
import 'package:watcher/player/prefs.dart';
import 'package:watcher/player/stream_info.dart';
import 'package:watcher/player/streams.dart';
import 'package:watcher/player/streams_ahead.dart';
import 'package:watcher/player/tester.dart';

final _at = DateTime(2026, 11, 10, 20);
const _gb = 1000000000;

Stream copy(
  String url,
  String name, {
  int? bytes,
  String kind = 'file',
  String addon = 'Add-on',
  String? binge,
  String? file,
}) => Stream({
  'url': url,
  'name': name,
  'kind': kind,
  'addon': addon,
  'size': ?bytes,
  if (binge != null || file != null) 'behaviorHints': {'bingeGroup': ?binge, 'filename': ?file},
});

// Comes fast: a 2-hour film of 4 GB needs about 555 kB a second.
Verdict fast({int ms = 300}) => Verdict(
  at: _at,
  alive: true,
  speed: 9e6,
  firstByte: Duration(milliseconds: ms),
);
Verdict slow() =>
    Verdict(at: _at, alive: true, speed: 5e5, firstByte: const Duration(milliseconds: 300));
Verdict gone() => Verdict(at: _at, alive: false);

Weighing weighing(
  Map<String, Verdict> verdicts, {
  Viewing viewing = const Viewing(languages: ['hin', 'eng'], screen: 1080, minutes: 120),
  GoodCopy? good,
  String? ep,
  bool hdrScreen = false,
  bool Function(StreamInfo)? hardware,
  Hosts? hosts,
}) => Weighing(
  viewing: viewing,
  verdictOf: (url) => verdicts[url],
  good: good,
  ep: ep,
  hdrScreen: hdrScreen,
  hardware: hardware,
  hosts: hosts,
);

void main() {
  // No lane here: a debrid account's room is always there.
  laneBorrow = (account, want) async => want;
  laneGiveBack = (account, n) {};
  group('the score', () {
    test('on a table of copies: language, speed, cinema recordings and the gone', () {
      final hindi = copy('https://a.example/1', '1080p WEB-DL Hindi', bytes: 4 * _gb);
      final english = copy('https://b.example/2', '1080p BluRay English', bytes: 4 * _gb);
      final slowHindi = copy('https://c.example/3', '1080p WEB-DL Hindi', bytes: 4 * _gb);
      final untested = copy('https://d.example/4', '720p WEB-DL Hindi', bytes: 2 * _gb);
      final cam = copy('https://e.example/5', '1080p HDCAM Hindi', bytes: 2 * _gb);
      final telesync = copy('https://e.example/6', 'Film 2026 TELESYNC Hindi', bytes: 2 * _gb);
      final dead = copy('https://f.example/7', '2160p WEB-DL Hindi', bytes: 9 * _gb);
      final w = weighing({
        hindi.url: fast(),
        english.url: fast(),
        slowHindi.url: slow(),
        cam.url: fast(),
        telesync.url: fast(),
        dead.url: gone(),
      });
      expect(w.sorted([dead, cam, telesync, slowHindi, english, untested, hindi]), [
        hindi,
        untested,
        english,
        slowHindi,
        cam,
        telesync,
        dead,
      ]);
    });

    test(
      'a codec this phone decodes in hardware goes first; HDR only on a screen that shows it',
      () {
        final h264 = copy('https://a.example/1', '1080p WEB-DL x264 Hindi', bytes: 4 * _gb);
        final hevc = copy('https://a.example/2', '1080p WEB-DL x265 Hindi', bytes: 4 * _gb);
        final chip = Decoders({'H.264': (height: 1080, tenBitHeight: 0)});
        expect(weighing({}, hardware: chip.inHardware).sorted([hevc, h264]), [h264, hevc]);
        // A computer says nothing of its chip: the add-on's order stays.
        expect(weighing({}).sorted([hevc, h264]), [hevc, h264]);
        final hdr = copy('https://a.example/3', '1080p WEB-DL HDR Hindi', bytes: 4 * _gb);
        final sdr = copy('https://a.example/4', '1080p WEB-DL Hindi', bytes: 4 * _gb);
        // A screen that doesn't show HDR (or hasn't said): the ordinary copy first, whatever the
        // add-on's order.
        expect(weighing({}).sorted([sdr, hdr]), [sdr, hdr]);
        expect(weighing({}).sorted([hdr, sdr]), [sdr, hdr]);
        // One that does: either is as good, so the add-on's order stays.
        expect(weighing({}, hdrScreen: true).sorted([sdr, hdr]), [sdr, hdr]);
        expect(weighing({}, hdrScreen: true).sorted([hdr, sdr]), [hdr, sdr]);
        // Dolby Vision is HDR too.
        final dv = copy('https://a.example/5', '1080p WEB-DL DV HDR10 Hindi', bytes: 4 * _gb);
        expect(weighing({}).sorted([dv, sdr]), [sdr, dv]);
      },
    );

    test('HDR on screens that show it and screens that don’t, by the score alone', () {
      final hdr = StreamInfo.of(copy('https://a.example/1', '2160p WEB-DL HDR10 Hindi'));
      final sdr = StreamInfo.of(copy('https://a.example/2', '2160p WEB-DL Hindi'));
      final s = copy('https://a.example/1', '2160p WEB-DL HDR10 Hindi');
      expect(copyScore(s, hdr) - copyScore(s, sdr), 25);
      expect(copyScore(s, hdr, hdrScreen: true) - copyScore(s, sdr, hdrScreen: true), 0);
    });

    test('a quick first byte, surround sound and a clean bitrate count', () {
      final quick = copy('https://a.example/1', '1080p WEB-DL Hindi', bytes: 4 * _gb);
      final waits = copy('https://b.example/2', '1080p WEB-DL Hindi', bytes: 4 * _gb);
      expect(weighing({quick.url: fast(), waits.url: fast(ms: 3500)}).sorted([waits, quick]), [
        quick,
        waits,
      ]);
      final stereo = copy('https://a.example/3', '1080p WEB-DL Hindi 2.0', bytes: 4 * _gb);
      final surround = copy('https://a.example/4', '1080p WEB-DL Hindi DDP5.1', bytes: 4 * _gb);
      expect(weighing({}).sorted([stereo, surround]), [surround, stereo]);
      // 700 MB for two hours of 1080p is squeezed: blocks in every dark scene.
      final squeezed = copy('https://a.example/5', '1080p WEB-DL Hindi', bytes: 700000000);
      final clean = copy('https://a.example/6', '1080p WEB-DL Hindi', bytes: 4 * _gb);
      expect(weighing({}).sorted([squeezed, clean]), [clean, squeezed]);
    });

    test('by the host\'s speed: a 4K film on a 2 MB/s host loses to a 1080p that fits', () {
      // A 140-minute film: 20.9 GB of 4K needs about 2.5 MB/s; 4 GB of 1080p about 0.5 MB/s.
      const viewing = Viewing(languages: ['hin', 'eng'], screen: 2160, minutes: 140, speed: 26e6);
      final uhd = copy(
        'https://pixeldrain.example/u',
        '2160p BluRay REMUX Hindi',
        bytes: 20900000000,
      );
      final hd = copy('https://pixeldrain.example/h', '1080p WEB-DL Hindi', bytes: 4 * _gb);
      final hosts = Hosts(null, () => _at);
      // Nothing known of the host: the line's 26 MB/s carries either, and the 4K film goes
      // first, as before.
      expect(weighing({}, viewing: viewing, hosts: hosts).sorted([hd, uhd]), [uhd, hd]);
      // The host brings 2 MB/s: the 4K film needs more than it, the 1080p fits with room.
      hosts.measured(uhd.url, 2e6);
      final w = weighing({}, viewing: viewing, hosts: hosts);
      expect(w.hostSpeed(uhd), 2e6);
      expect(w.sorted([uhd, hd]), [hd, uhd]);
      // The same by a test's floor: what the race read of each.
      final floors = weighing({
        uhd.url: Verdict(at: _at, alive: true, speed: 2e6, atLeast: true),
        hd.url: Verdict(at: _at, alive: true, speed: 2e6, atLeast: true),
      }, viewing: viewing);
      expect(floors.sorted([uhd, hd]), [hd, uhd]);
      // A floor that far under what the 4K film needs says it's slow; one near it says nothing.
      expect(floors.rating(uhd), isNull);
      expect(Verdict(at: _at, alive: true, speed: 0.5e6, atLeast: true).rate(2.5e6), Rating.slow);
      // Fits by 1.3 times: 2.5 MB/s needs 3.25.
      expect(fitsHost(2.5e6, 3.25e6), isTrue);
      expect(fitsHost(2.5e6, 3.2e6), isFalse);
      // A fast host: the 4K film fits again, and goes first.
      final r2 = copy('https://r2.example/u', '2160p BluRay REMUX Hindi', bytes: 20900000000);
      hosts.measured(r2.url, 11e6);
      expect(weighing({}, viewing: viewing, hosts: hosts).sorted([hd, r2]), [r2, hd]);
      // Auto's choice too: the sharpest whose bitrate fits its host.
      final copies = [
        for (final c in [uhd, hd]) (c, StreamInfo.of(c)),
      ];
      expect(bestFor(copies, 26e6, 140), uhd);
      expect(bestFor(copies, 26e6, 140, hostOf: w.hostSpeed), hd);
    });

    test('a heavy remux gets no extra for its bitrate', () {
      final remux = StreamInfo.of(
        copy('https://a.example/1', '2160p REMUX Hindi', bytes: 60 * _gb),
      );
      final web = StreamInfo.of(copy('https://a.example/2', '2160p WEB-DL Hindi', bytes: 15 * _gb));
      final s = copy('https://a.example/1', '2160p Hindi');
      // Only the source's own rank tells them apart: a remux is the cleanest.
      expect(
        copyScore(s, remux, viewing: const Viewing(minutes: 120)) -
            copyScore(s, web, viewing: const Viewing(minutes: 120)),
        -(remux.sourceRank - web.sourceRank) * 8,
      );
    });

    test('a host in trouble goes after one that answers', () {
      final hosts = Hosts(null, () => _at);
      final bad = copy('https://bad.example/1', '1080p WEB-DL Hindi', bytes: 4 * _gb);
      final fine = copy('https://fine.example/2', '1080p WEB-DL Hindi', bytes: 4 * _gb);
      hosts.stuck(bad.url);
      hosts.stuck(bad.url);
      expect(weighing({}, hosts: hosts).sorted([bad, fine]), [fine, bad]);
    });

    test('torrents by peers and speed', () {
      Stream torrent(String id) =>
          copy('magnet:?xt=urn:btih:$id', '1080p WEB-DL Hindi', kind: 'torrent', bytes: 4 * _gb);
      final few = torrent('few'), many = torrent('many'), some = torrent('some');
      final quick = torrent('quick');
      final w = weighing({
        few.url: Verdict(at: _at, alive: true, peers: 2),
        many.url: Verdict(at: _at, alive: true, peers: 25),
        some.url: Verdict(at: _at, alive: true, peers: 6),
        quick.url: Verdict(at: _at, alive: true, peers: 25, speed: 9e6),
      });
      expect(w.sorted([few, some, many, quick]), [quick, many, some, few]);
    });

    test('a copy remembered for this title goes first', () {
      final best = copy('https://a.example/1', '1080p WEB-DL Hindi', bytes: 4 * _gb);
      final mine = copy('https://b.example/2', '720p WEB Hindi', bytes: 2 * _gb);
      final good = GoodCopy(at: _at, url: mine.url);
      expect(weighing({}).sorted([best, mine]), [best, mine]);
      expect(weighing({}, good: good).sorted([best, mine]), [mine, best]);
    });

    test('Auto starts on the best tested copy, through the player\'s order', () {
      final hindi = copy('https://a.example/1', '1080p WEB-DL Hindi', bytes: 4 * _gb);
      final english = copy('https://b.example/2', '1080p BluRay English', bytes: 4 * _gb);
      final w = weighing({hindi.url: fast(), english.url: fast()});
      final ranked = playOrder([english, hindi], null, null, viewing: w.viewing, weigh: w.score);
      expect(ranked, [hindi, english]);
      expect(w.startOn(ranked), hindi);
    });
  });

  group('the copy a film starts on', () {
    test('the remembered one, then the first tested good in a language wanted, else none', () {
      final english = copy('https://a.example/1', '1080p English', bytes: 4 * _gb);
      final hindi = copy('https://b.example/2', '1080p Hindi', bytes: 4 * _gb);
      final untested = copy('https://c.example/3', '1080p Hindi', bytes: 4 * _gb);
      final verdicts = {english.url: fast(), hindi.url: fast()};
      // English tested good isn't started on while a Hindi copy is offered, untested or not;
      // with no Hindi on offer, it is.
      expect(weighing({english.url: fast()}).startOn([english, untested]), isNull);
      expect(weighing({english.url: fast()}).startOn([english]), english);
      final tamil = copy('https://d.example/4', '1080p Tamil', bytes: 4 * _gb);
      expect(weighing({tamil.url: fast()}).startOn([tamil]), isNull);
      expect(weighing(verdicts).startOn([english, hindi, untested]), hindi);
      expect(weighing({}).startOn([english, hindi, untested]), isNull);
      final good = GoodCopy(at: _at, url: untested.url);
      expect(weighing(verdicts, good: good).startOn([english, hindi, untested]), untested);
      // Remembered but gone since: the tested one instead.
      expect(
        weighing({...verdicts, untested.url: gone()}, good: good).startOn([hindi, untested]),
        hindi,
      );
    });

    test('from the release the episode before came from, while it\'s offered', () {
      final a = copy('https://a.example/1', '1080p Hindi', bytes: 4 * _gb, binge: 'pack-a');
      final b = copy('https://b.example/2', '1080p Hindi', bytes: 4 * _gb, binge: 'pack-b');
      final w = weighing({a.url: fast(), b.url: fast()});
      expect(w.startOn([a, b], binge: 'pack-b'), b);
      expect(w.startOn([a, b], binge: 'pack-c'), a);
      // Its release is offered but not tested yet: Auto's own rule picks, as before.
      expect(weighing({a.url: fast()}).startOn([a, b], binge: 'pack-b'), isNull);
    });

    test('with none known, the light copies: 720p, else the next size up, else below', () {
      final uhd = copy('https://a.example/1', '2160p Hindi', bytes: 20 * _gb);
      final full = copy('https://b.example/2', '1080p Hindi', bytes: 4 * _gb);
      final hd = copy('https://c.example/3', '720p Hindi', bytes: 2 * _gb);
      final hd2 = copy('https://d.example/4', '720p Hindi', bytes: _gb);
      final sd = copy('https://e.example/5', '480p Hindi', bytes: _gb ~/ 2);
      final english = copy('https://f.example/6', '720p English', bytes: _gb);
      final w = weighing({});
      expect(w.lightStart([uhd, full, hd, english, hd2, sd]), [hd, hd2]);
      expect(w.lightStart([uhd, full, sd]), [full]);
      expect(w.lightStart([sd]), [sd]);
      expect(w.lightStart([copy('https://g.example/7', 'Film Hindi', bytes: _gb)]), isEmpty);
      expect(startHeight([2160, 1080, 480]), 1080);
      expect(startHeight([480, 360]), 480);
      expect(startHeight([]), isNull);
    });
  });

  group('the short list', () {
    test('plays-well copies first, the rest folded with why, a dead torrent not at all', () {
      final best = copy('https://a.example/1', '1080p WEB-DL Hindi', bytes: 4 * _gb, file: 'f.mkv');
      final twin = copy('https://b.example/2', '1080p WEB Hindi', bytes: 4 * _gb, file: 'F.mkv');
      final other = copy('https://c.example/3', '720p WEB-DL Hindi', bytes: 2 * _gb);
      final cam = copy('https://d.example/4', 'HDCAM Hindi');
      final crawl = copy('https://e.example/5', '1080p WEB-DL Hindi', bytes: 5 * _gb);
      final down = copy('https://f.example/6', '1080p WEB-DL Hindi', bytes: 3 * _gb);
      final checking = copy('https://g.example/7', '1080p WEB-DL Hindi');
      final nobody = copy('magnet:?xt=urn:btih:x', '1080p Hindi', kind: 'torrent');
      final all = [cam, crawl, other, twin, best, down, checking, nobody];
      final w = weighing({
        best.url: fast(),
        twin.url: fast(ms: 900),
        crawl.url: slow(),
        nobody.url: gone(),
      });
      final list = shortList(all, w, gone: (s) => s == down);
      // No copy leaves the list: one still being checked is listed as any other.
      expect([for (final c in list.best) c.stream], unorderedEquals([best, other, checking]));
      expect(list.best.first.stream, best);
      expect(
        {for (final c in list.more) c.stream: c.why},
        {
          twin: 'Same file from another add-on',
          crawl: 'May pause to load',
          cam: 'Cinema recording',
          down: 'Not answering',
          nobody: 'Nobody is sharing it',
        },
      );
      expect(list.best.length + list.more.length, all.length);
      // The index is the player's own, for choosing.
      expect(list.best.first.index, all.indexOf(best));
      // The one playing always shows, first, whatever it is.
      final playing = shortList(all, w, playing: all.indexOf(cam));
      expect(playing.best.first.stream, cam);
      // Downloads don't fold a copy away for its speed.
      final saving = shortList(all, w, forPlay: false);
      expect([for (final c in saving.best) c.stream], contains(crawl));
    });

    test('this connection too slow for a copy folds it too', () {
      final big = copy('https://a.example/1', '2160p WEB-DL Hindi', bytes: 20 * _gb);
      final small = copy('https://b.example/2', '1080p WEB-DL Hindi', bytes: 4 * _gb);
      final w = weighing(
        {},
        viewing: const Viewing(languages: ['hin', 'eng'], screen: 2160, speed: 1e6, minutes: 120),
      );
      final list = shortList([big, small], w);
      expect([for (final c in list.best) c.stream], [small]);
      expect(list.more.single.why, 'May pause to load');
    });
  });

  group('known good', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('watcher-good'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('remembered once most of a film played, for a week, on this device', () {
      var now = _at;
      final prefs = PlayerPrefs(File('${dir.path}/player.json'));
      final good = GoodCopies(prefs, () => now);
      final film = copy('https://a.example/1', '1080p WEB-DL Hindi', file: 'Film.2026.mkv');
      good.played('film', null, film, 3000, 7200);
      expect(good.of('film'), isNull);
      good.played('film', null, film, 6000, 7200);
      expect(good.of('film')?.label, '1080p, Hindi');
      // Kept in the player's settings, so it's there after Watcher starts again.
      final again = GoodCopies(PlayerPrefs(File('${dir.path}/player.json')), () => now);
      expect(again.of('film')?.url, film.url);
      // The same file from a fresh address is still the one.
      final fresh = copy(
        'https://a.example/new-token',
        '1080p WEB-DL Hindi',
        file: 'film.2026.MKV',
      );
      expect(again.of('film')!.matches(fresh, null), isTrue);
      expect(
        again.of('film')!.matches(copy('https://x/2', '1080p', file: 'Other.mkv'), null),
        isFalse,
      );
      now = now.add(const Duration(days: 8));
      expect(again.of('film'), isNull);
    });

    test('the next episode, from the same pack and add-on; a copy that failed is let go', () {
      final good = GoodCopies(null, () => _at);
      final e1 = copy('https://a.example/e1', '1080p', addon: 'A', binge: 'pack|1080p');
      good.played('show', '1:1', e1, 1500, 1500);
      final e2 = copy('https://a.example/e2', '1080p', addon: 'A', binge: 'pack|1080p');
      final elsewhere = copy('https://b.example/e2', '1080p', addon: 'B', binge: 'pack|1080p');
      final mine = good.of('show')!;
      expect(mine.matches(e2, '1:2'), isTrue);
      expect(mine.matches(elsewhere, '1:2'), isFalse);
      // Things on this device aren't remembered: they're always first anyway.
      good.played('film', null, copy('/films/a.mkv', 'Downloaded', addon: 'This device'), 1, 1);
      expect(good.of('film'), isNull);
      good.failed('show', '1:2', e2);
      expect(good.of('show'), isNull);
    });
  });

  group('a slow start', () {
    test('moves to a copy tested good and faster, never back to one it left', () {
      final opening = copy('https://a.example/1', '1080p Hindi', bytes: 4 * _gb);
      final quick = copy('https://b.example/2', '1080p Hindi', bytes: 4 * _gb);
      final waits = copy('https://c.example/3', '1080p Hindi', bytes: 4 * _gb);
      final torrent = copy('magnet:?xt=urn:btih:t', '1080p Hindi', kind: 'torrent');
      final w = weighing({quick.url: fast(), waits.url: fast(ms: 2500), torrent.url: fast()});
      final others = [torrent, waits, quick];
      expect(fasterStart(others, opening, w), quick);
      expect(fasterStart(others, opening, w, left: {quick.url}), isNull);
      // The one opening already tested as fast: nothing is faster by enough.
      final known = weighing({opening.url: fast(), quick.url: fast()});
      expect(fasterStart([quick], opening, known), isNull);
      // Nothing tested: wait, as before.
      expect(fasterStart(others, opening, weighing({})), isNull);
    });

    test('weighs the copy opening by how fast it is coming in, when the player has read it', () {
      final opening = copy('https://a.example/1', '1080p Hindi', bytes: 4 * _gb);
      final quick = copy('https://b.example/2', '1080p Hindi', bytes: 4 * _gb);
      // Its test said fast, but it's coming in at a trickle now: the faster one is taken.
      final w = weighing({opening.url: fast(), quick.url: fast()});
      expect(fasterStart([quick], opening, w), isNull);
      expect(fasterStart([quick], opening, w, speedNow: 2e5), quick);
      // Coming in near as fast as the other: kept.
      expect(fasterStart([quick], opening, w, speedNow: 8e6), isNull);
    });
  });

  group('torrents at Play', () {
    Stream torrent(String id, String name, {int? bytes}) =>
        copy('magnet:?xt=urn:btih:$id', name, kind: 'torrent', bytes: bytes);

    test('lightest that the speed carries first, web copies in their places', () {
      final web = copy('https://a.example/1', '1080p Hindi', bytes: 4 * _gb);
      final big = torrent('a', '2160p DV Remux 👤 80', bytes: 60 * _gb);
      final hdr = torrent('b', '2160p HDR 👤 50', bytes: 20 * _gb);
      final small = torrent('c', '1080p x264 👤 40', bytes: 3 * _gb);
      final few = torrent('d', '720p 👤 1', bytes: 1 * _gb);
      final ranked = [big, web, hdr, few, small];
      // 3 MB a second: the 20 GB 4K one (2.8 MB a second) doesn't fit, the 60 GB one either.
      expect(lighterTorrents(ranked, speed: 3e6, minutes: 120), [small, web, big, hdr, few]);
      // A fast line carries every one: 1080p first, then the sharper ones, few seeders last.
      expect(lighterTorrents(ranked, speed: 50e6, minutes: 120), [small, web, big, hdr, few]);
      // No speed known: only picture and seeders count.
      expect(lighterTorrents(ranked, minutes: 120), [small, web, big, hdr, few]);
      // One torrent, or none: as it was.
      expect(lighterTorrents([web, big], speed: 1e6, minutes: 120), [web, big]);
    });
  });

  group('tested before Play', () {
    test(
      'every copy at once, a share of 24 MB each (1 MB at most); of 6 MB on mobile data',
      () async {
        const mb = 1024 * 1024;
        final asked = <String>[];
        final caps = <int>[];
        var running = 0, most = 0;
        final tester = Tester(
          clock: () => _at,
          run: (o) async {
            asked.add(o.url);
            caps.add(o.cap);
            most = max(most, ++running);
            await Future<void>.delayed(const Duration(milliseconds: 20));
            running--;
            // One host slower than its share of the line: its speed is its own.
            final speed = o.url.contains('h3.') ? 5e5 : 4e6;
            return Verdict(at: _at, alive: true, speed: speed, read: o.cap);
          },
        );
        final copies = [
          copy('/films/mine.mkv', 'Downloaded', addon: 'This device'),
          for (var i = 0; i < 9; i++) copy('https://h$i.example/$i', '1080p Hindi'),
          copy('https://cam.example/c', 'HDCAM Hindi'),
        ];
        // A line of 320 Mbps: a tenth each, of which h3 came far short.
        final spent = await testBeforePlay(
          copies,
          tester: tester,
          weighing: Weighing(viewing: const Viewing(speed: 4e7), verdictOf: tester.of),
        );
        expect(asked, hasLength(10));
        expect(most, 10);
        expect(asked, isNot(contains('/films/mine.mkv')));
        expect(caps, everyElement(mb));
        expect(spent, 10 * mb);
        // Each had a share of the line: the fast ones are "at least", the slow one as it was.
        expect(tester.of('https://h0.example/0')!.atLeast, isTrue);
        expect(tester.of('https://h3.example/3')!.atLeast, isFalse);
        // With the line's speed unknown, nothing says h3 wasn't only held back by the others.
        tester.forget(asked);
        asked.clear();
        caps.clear();
        await testBeforePlay(copies, tester: tester);
        expect(tester.of('https://h3.example/3')!.atLeast, isTrue);
        final phone = Tester(
          clock: () => _at,
          run: (o) async {
            caps.add(o.cap);
            return Verdict(at: _at, alive: true, read: o.cap);
          },
        );
        caps.clear();
        await testBeforePlay(copies, tester: phone, metered: true);
        expect(caps, hasLength(10));
        expect(caps, everyElement(6 * mb ~/ 10));
      },
    );

    test('the copy Play would start on is told as soon as its own test passes', () async {
      final order = <String>[];
      final gate = Completer<void>();
      final tester = Tester(
        clock: () => _at,
        run: (o) async {
          order.add('test ${o.url}');
          // The others' tests take a while.
          if (!o.url.contains('a.real')) await gate.future;
          return Verdict(at: _at, alive: true, speed: 4e6, read: o.cap);
        },
      );
      Stream? told;
      final warm = Completer<void>();
      final testing = testBeforePlay(
        [
          copy('https://a.real-debrid.com/d/1', '1080p Hindi', bytes: 4 * _gb),
          copy('https://b.real-debrid.com/d/2', '1080p Hindi', bytes: 4 * _gb),
          copy('https://c.example/3', '1080p Hindi', bytes: 4 * _gb),
        ],
        tester: tester,
        weighing: Weighing(viewing: const Viewing(speed: 4e7, minutes: 100), verdictOf: tester.of),
        startFound: (s) {
          told = s;
          order.add('warm ${s.url}');
          return warm.future;
        },
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      // Told while the others are still being tested: every copy was tested at once, within
      // the debrid account's connections.
      expect(told?.url, 'https://a.real-debrid.com/d/1');
      expect(order, contains('test https://b.real-debrid.com/d/2'));
      expect(order, contains('test https://c.example/3'));
      warm.complete();
      gate.complete();
      await testing;
    });

    test('a test on a debrid account takes only the room the lane has left there', () async {
      var room = 1;
      final borrowed = <int>[];
      laneBorrow = (account, want) async {
        final n = min(want, room);
        room -= n;
        borrowed.add(n);
        return n;
      };
      laneGiveBack = (account, n) => room += n;
      addTearDown(() {
        laneBorrow = (a, w) async => w;
        laneGiveBack = (a, n) {};
      });
      final running = <int>[];
      var now = 0;
      final tester = Tester(
        clock: () => _at,
        run: (o) async {
          running.add(++now);
          await Future<void>.delayed(const Duration(milliseconds: 30));
          now--;
          return Verdict(at: _at, alive: true, read: o.cap);
        },
      );
      await testBeforePlay([
        for (var i = 0; i < 3; i++) copy('https://x.real-debrid.com/d/$i', '1080p Hindi'),
      ], tester: tester);
      // One connection free (the lane holds the rest): one test at a time, and all given back.
      expect(running.reduce(max), 1);
      expect(room, 1);
    });

    test(
      'beside a film: every speed a floor, and the copy playing and its account left alone',
      () async {
        final asked = <String>[];
        final tester = Tester(
          clock: () => _at,
          run: (o) async {
            asked.add(o.url);
            return Verdict(at: _at, alive: true, speed: 5e5, read: o.cap);
          },
        );
        await testBeforePlay(
          [
            copy('https://a.example/1', '1080p Hindi'),
            copy('https://b.example/2', '1080p Hindi'),
            copy('https://x.real-debrid.com/d/3', '1080p Hindi'),
            copy('https://y.real-debrid.com/d/4', '1080p Hindi'),
          ],
          tester: tester,
          weighing: Weighing(viewing: const Viewing(speed: 4e7), verdictOf: tester.of),
          alongside: true,
          playing: 'https://y.real-debrid.com/d/4',
        );
        expect(asked..sort(), ['https://a.example/1', 'https://b.example/2']);
        expect(tester.of('https://a.example/1')!.atLeast, isTrue);
        expect(tester.of('https://b.example/2')!.atLeast, isTrue);
      },
    );

    test('all at once on one host; a debrid account\'s three connections at once', () async {
      final running = <String, int>{}, most = <String, int>{};
      final tester = Tester(
        clock: () => _at,
        run: (o) async {
          final h = Uri.parse(o.url).host;
          // Counted in connections: a debrid account's tests read over one each.
          running[h] = (running[h] ?? 0) + o.connections;
          most[h] = max(most[h] ?? 0, running[h]!);
          await Future<void>.delayed(const Duration(milliseconds: 20));
          running[h] = running[h]! - o.connections;
          return Verdict(at: _at, alive: true, read: o.cap);
        },
      );
      // Its links are known to land on it, not on a debrid account.
      addTearDown(forgetLandings);
      noteLanding(Uri.parse('https://one.example/x'), Uri.parse('https://one.example/x'));
      noteLanding(Uri.parse('https://capped.example/x'), Uri.parse('https://capped.example/x'));
      await testBeforePlay([
        for (var i = 0; i < 4; i++) copy('https://one.example/$i', '1080p Hindi'),
        for (var i = 0; i < 3; i++) copy('https://x.real-debrid.com/d/$i', '1080p Hindi'),
      ], tester: tester);
      // Four tests of three connections each, together.
      expect(most['one.example'], 12);
      expect(most['x.real-debrid.com'], Tester.perAccount);
      // A host the lane learned refuses more than two at once: two tests at a time there, over
      // one connection each.
      Hosts.laneLimit = (u) => u.host == 'capped.example' ? 2 : null;
      addTearDown(() => Hosts.laneLimit = null);
      await testBeforePlay([
        for (var i = 0; i < 5; i++) copy('https://capped.example/$i', '1080p Hindi'),
      ], tester: tester);
      expect(most['capped.example'], 2);
    });

    test('a resolver whose links land on a debrid host keeps to its connections', () async {
      addTearDown(forgetLandings);
      final running = <String, int>{}, most = <String, int>{};
      final tester = Tester(
        clock: () => _at,
        run: (o) async {
          final h = Uri.parse(o.url).host;
          running[h] = (running[h] ?? 0) + o.connections;
          most[h] = max(most[h] ?? 0, running[h]!);
          await Future<void>.delayed(const Duration(milliseconds: 20));
          running[h] = running[h]! - o.connections;
          // Every link of this add-on is sent on to the debrid service's download host.
          final landed = h == 'resolve.example'
              ? 'https://dl.real-debrid.com/d/${o.url.hashCode}'
              : null;
          return Verdict(at: _at, alive: true, read: o.cap, landed: landed);
        },
      );
      // Known already: the lane saw one of its links land there.
      noteLanding(Uri.parse('https://known.example/a'), Uri.parse('https://x.rdeb.io/d/a'));
      await testBeforePlay([
        for (var i = 0; i < 4; i++) copy('https://resolve.example/r/$i', '1080p Hindi'),
        for (var i = 0; i < 3; i++) copy('https://known.example/r/$i', '1080p Hindi'),
      ], tester: tester);
      // The first of an add-on not known yet goes alone; it lands on the debrid host, so the
      // rest follow within its three connections. One known to land there never had more.
      expect(most['resolve.example'], lessThanOrEqualTo(Tester.perAccount));
      expect(most['known.example'], lessThanOrEqualTo(Tester.perAccount));
      expect(running.values.every((n) => n == 0), isTrue);
    });

    test(
      'a title page\'s copies are tested as soon as they\'re found, and kept to say so',
      () async {
        final movie = data.Title(
          slug: 'a-film',
          title: 'A Film',
          year: 2026,
          type: 'movie',
          genres: const [],
          runtime: 120,
          episodes: null,
          director: const [],
          cast: const [],
          poster: null,
        );
        final tested = <List<Stream>>[];
        StreamsAhead.testing = (m, ep, copies) async => tested.add(copies);
        addTearDown(() => StreamsAhead.testing = null);
        final film = copy('https://a.example/1', '1080p Hindi');
        var asks = 0;
        final ticks = StreamsAhead.changes.value;
        StreamsAhead.askWith(
          () async {
            asks++;
            return StreamAnswer(streams: [film]);
          },
          movie,
          null,
        );
        // Asked again while fresh: not asked twice.
        StreamsAhead.askWith(
          () async {
            asks++;
            return StreamAnswer(streams: [film]);
          },
          movie,
          null,
        );
        await pumpEventQueue();
        expect(asks, 1);
        expect(tested.single, [film]);
        expect(StreamsAhead.found('a-film', null), [film]);
        expect(StreamsAhead.changes.value, ticks + 2);
        // Play takes the answer; the copies stay for the Play button.
        expect(await StreamsAhead.take('a-film', null), isA<StreamAnswer>());
        expect(StreamsAhead.found('a-film', null), [film]);
        // Play taking the list before it came: no tests beside the opening film.
        final slow = Completer<StreamAnswer>();
        StreamsAhead.askWith(() => slow.future, movie, '2:1');
        final taken = StreamsAhead.take('a-film', '2:1');
        slow.complete(StreamAnswer(streams: [film]));
        await taken;
        await pumpEventQueue();
        expect(tested, hasLength(1));
        // A failed answer isn't kept or tested.
        StreamsAhead.askWith(() async => const StreamAnswer(error: true), movie, '1:1');
        await pumpEventQueue();
        expect(StreamsAhead.take('a-film', '1:1'), isNull);
        expect(tested, hasLength(1));
      },
    );
  });

  test('the Play button\'s words: the picture and the sound language', () {
    StreamInfo info(String name) => StreamInfo.of(copy('https://x/1', name));
    expect(describe(info('1080p WEB-DL Hindi'), const ['hin', 'eng']), '1080p, Hindi');
    expect(describe(info('2160p Hindi English'), const ['hin', 'eng']), '4K, Hindi');
    expect(describe(info('720p Tamil'), const ['hin', 'eng']), '720p, Tamil');
    expect(describe(info('1080p Tamil Telugu'), const ['hin', 'eng']), '1080p');
    expect(describe(info('Plain'), const ['hin', 'eng']), isNull);
  });

  test('quality lists go by bitrate, highest first, ties in score order', () {
    Listed at(int i, String name, int? bytes) {
      final s = copy('https://h$i.example/$i', name);
      if (bytes != null) s.raw['size'] = bytes;
      return (index: i, stream: s, info: StreamInfo.of(s), why: null);
    }

    final scored = [
      at(0, '1080p WEB-DL', 2000000000),
      at(1, '2160p WEB-DL', 9000000000),
      at(2, '720p WEB-DL', null),
      at(3, '1080p BluRay', 4000000000),
      at(4, '1080p WEBRip', 2000000000),
    ];
    expect([for (final c in inBitrateOrder(scored)) c.index], [1, 3, 0, 4, 2]);
  });
}
