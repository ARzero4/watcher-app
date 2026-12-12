// The one stream tester (tester.dart): the list readers, timed reads against local hosts, the
// queue on a fake clock, the order downloads take, and the switch when a film falls behind.
// Nothing here reaches the internet.
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/fast_lane.dart' show forgetLandings, noteLanding;
import 'package:watcher/player/hosts.dart';
import 'package:watcher/player/probe.dart';
import 'package:watcher/player/stream_info.dart';
import 'package:watcher/player/streams.dart' as s;
import 'package:watcher/player/tester.dart';
import 'package:watcher/player/torrents.dart';

const _master = '''#EXTM3U
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",LANGUAGE="hi",NAME="Hindi",DEFAULT=YES,URI="hi.m3u8"
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",LANGUAGE="en",NAME="English",URI="en.m3u8"
#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="s",LANGUAGE="fr",NAME="French",URI="fr.m3u8"
#EXT-X-STREAM-INF:BANDWIDTH=1600000,RESOLUTION=1280x720,AUDIO="a"
720/list.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=4000000,AVERAGE-BANDWIDTH=3200000,RESOLUTION=1920x1080,AUDIO="a"
1080/list.m3u8
''';

String _media(int count, {bool ranges = false}) {
  final b = StringBuffer('#EXTM3U\n#EXT-X-TARGETDURATION:4\n');
  for (var i = 0; i < count; i++) {
    b.writeln('#EXTINF:4.0,');
    if (ranges) b.writeln('#EXT-X-BYTERANGE:1000@${i * 1000}');
    b.writeln(ranges ? 'all.ts' : 'seg$i.ts');
  }
  b.writeln('#EXT-X-ENDLIST');
  return '$b';
}

const _mpd = '''<?xml version="1.0"?>
<MPD xmlns="urn:mpeg:dash:schema:mpd:2011" type="static" mediaPresentationDuration="PT40S">
  <Period>
    <AdaptationSet contentType="video" mimeType="video/mp4">
      <SegmentTemplate media="v-\$Number\$.m4s" initialization="v-init.mp4" duration="4" startNumber="1"/>
      <Representation id="low" bandwidth="1000000"/>
      <Representation id="high" bandwidth="3000000"/>
    </AdaptationSet>
    <AdaptationSet contentType="audio" mimeType="audio/mp4" lang="hin">
      <SegmentTemplate media="a-\$Number\$.m4s" duration="4" startNumber="1"/>
      <Representation id="hi" bandwidth="128000"/>
    </AdaptationSet>
    <AdaptationSet contentType="audio" mimeType="audio/mp4" lang="ja">
      <SegmentTemplate media="j-\$Number\$.m4s" duration="4" startNumber="1"/>
      <Representation id="ja" bandwidth="96000"/>
    </AdaptationSet>
  </Period>
</MPD>''';

void main() {
  // No lane here: a debrid account's room is always there.
  laneBorrow = (account, want) async => want;
  laneGiveBack = (account, n) {};
  group('the lists', () {
    test('an HLS main list: the sharpest picture, what it needs, and the sound languages', () {
      final r = readHls(_master, 'https://cdn.example/film/main.m3u8');
      expect(r.variant, 'https://cdn.example/film/1080/list.m3u8');
      // The average when given, in bytes a second.
      expect(r.need, 3200000 / 8);
      expect(r.languages, {'hin', 'eng'});
      expect(r.samples, isEmpty);
    });

    test('judged by the picture the lane would choose for this screen and speed', () async {
      const main = 'https://cdn.example/film/main.m3u8';
      // A 720p screen: the 1080p picture isn't what plays.
      final small = readHls(_master, main, height: 720);
      expect(small.variant, 'https://cdn.example/film/720/list.m3u8');
      expect(small.need, 1600000 / 8);
      // A line of 3 Mbps carries 720p with room, not 1080p.
      expect(readHls(_master, main, bits: 3000000).need, 1600000 / 8);
      // A fast line on a big screen: the sharpest, as before.
      expect(readHls(_master, main, height: 2160, bits: 50000000).need, 3200000 / 8);
      // Too slow even for the softest: the softest.
      expect(readHls(_master, main, bits: 500000).need, 1600000 / 8);
      // DASH starts with half the speed to spare: 4 Mbps takes the 1 Mbps picture, not the 3.
      final dash = await readDash(_mpd, 'https://cdn.example/film/manifest.mpd', bits: 4000000);
      expect(dash.need, (1000000 + 128000) / 8);
    });

    test('an HLS picture list: three segments from the middle, with their byte ranges', () {
      final r = readHls(_media(9), 'https://cdn.example/film/1080/list.m3u8');
      expect(r.samples.map((x) => x.url), [
        'https://cdn.example/film/1080/seg4.ts',
        'https://cdn.example/film/1080/seg5.ts',
        'https://cdn.example/film/1080/seg6.ts',
      ]);
      expect(r.samples.first.seconds, 4.0);
      final ranged = readHls(_media(5, ranges: true), 'https://cdn.example/a/list.m3u8');
      expect(
        [for (final x in ranged.samples) (x.from, x.to)],
        [(2000, 2999), (3000, 3999), (4000, 4999)],
      );
      expect(readHls(_media(1), 'https://cdn.example/a/list.m3u8').samples, hasLength(1));
    });

    test('a DASH list: the sharpest picture with the best sound, languages, segments', () async {
      final r = await readDash(_mpd, 'https://cdn.example/film/manifest.mpd');
      expect(r.need, (3000000 + 128000) / 8);
      expect(r.languages, {'hin', 'jpn'});
      expect(r.samples.map((x) => x.url), [
        'https://cdn.example/film/v-6.m4s',
        'https://cdn.example/film/v-7.m4s',
        'https://cdn.example/film/v-8.m4s',
      ]);
      // Not a list at all: nothing learnt, nothing thrown.
      expect((await readDash('<html>', 'https://x.example/a.mpd')).samples, isEmpty);
    });

    test('checks before Play go one at a time on a debrid account', () {
      final waiting = [
        'https://a.real-debrid.com/d/1',
        'https://b.real-debrid.com/d/2',
        'https://cdn.example/3',
        'https://x.torbox.app/4',
      ];
      // Nothing under way: the first.
      expect(nextCheck(waiting, {}), 0);
      // One under way on the account: the next on another, of any kind.
      expect(nextCheck(waiting, {'realdebrid': 1}), 2);
      expect(nextCheck(waiting.sublist(0, 2), {'realdebrid': 1}), isNull);
      expect(nextCheck(waiting, {'realdebrid': 0}), 0);
    });

    test('before the first picture, nothing on the opening copy\'s host or account', () {
      final waiting = [
        'https://cdn.example/1',
        'https://a.real-debrid.com/d/2',
        'https://b.real-debrid.com/d/3',
        'https://other.example/4',
      ];
      // Opening from cdn.example: its other copies wait; so do its debrid account's.
      expect(nextCheck(waiting, {}, beside: 'https://cdn.example/9'), 1);
      expect(nextCheck(waiting, {}, beside: 'https://c.real-debrid.com/d/9'), 0);
      expect(nextCheck(waiting.sublist(1, 3), {}, beside: 'https://c.real-debrid.com/d/9'), isNull);
      expect(nextCheck(waiting.sublist(1), {}, beside: 'https://c.real-debrid.com/d/9'), 2);
      expect(sameSource('https://cdn.example/1', 'https://cdn.example/2'), isTrue);
      expect(sameSource('https://cdn.example/1', 'http://cdn.example/1'), isFalse);
      expect(checksBeforePicture, inInclusiveRange(1, 2));
    });

    test('a resolver’s links are checked one at a time until it’s known where they land', () {
      addTearDown(forgetLandings);
      forgetLandings();
      final waiting = [
        'https://resolver.example/r/1',
        'https://resolver.example/r/2',
        'https://cdn.example/3',
      ];
      expect(checkKey(waiting.first), '?https://resolver.example:443');
      // The first from the address goes alone; another address needn't wait for it.
      expect(nextCheck(waiting, {}), 0);
      expect(nextCheck(waiting.sublist(1), {'?https://resolver.example:443': 1}), 1);
      // Once its links are seen to land on a debrid host, they count for that account.
      noteLanding(Uri.parse(waiting.first), Uri.parse('https://x.download.real-debrid.com/d/1'));
      expect(checkKey(waiting[1]), 'realdebrid');
      expect(nextCheck(waiting.sublist(1), {'realdebrid': 1}), 1);
      // Seen to land nowhere special, they wait for nothing.
      noteLanding(Uri.parse('https://cdn.example/3'), Uri.parse('https://cdn.example/3'));
      expect(checkKey('https://cdn.example/4'), isNull);
      // Not a web link: nothing to count.
      expect(checkKey('magnet:?xt=urn:btih:abc'), isNull);
    });

    test('language codes as StreamInfo writes them', () {
      expect(languageCode('hi'), 'hin');
      expect(languageCode('en-US'), 'eng');
      expect(languageCode('ger'), 'deu');
      expect(languageCode('tam'), 'tam');
      expect(languageCode('und'), isNull);
      expect(languageCode('<b>'), isNull);
    });
  });

  group('timed against local hosts', () {
    late HttpServer server;
    late String base;
    final hits = <String>[];
    const size = 40 * 1024 * 1024;
    final chunk = List.filled(64 * 1024, 7);

    // Sends [bytes] in 64 kB pieces, [gap] apart: a host with a capped speed.
    Future<void> trickle(HttpResponse res, int bytes, Duration gap) async {
      for (var sent = 0; sent < bytes; sent += chunk.length) {
        res.add(chunk.sublist(0, (bytes - sent).clamp(0, chunk.length)));
        await res.flush();
        await Future<void>.delayed(gap);
      }
    }

    setUpAll(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      base = 'http://127.0.0.1:${server.port}';
      server.listen((r) async {
        final res = r.response;
        hits.add(r.uri.path);
        final range = r.headers.value(HttpHeaders.rangeHeader);
        final from = int.tryParse(RegExp(r'bytes=(\d+)-').firstMatch(range ?? '')?[1] ?? '');
        final to = int.tryParse(RegExp(r'bytes=\d+-(\d+)').firstMatch(range ?? '')?[1] ?? '');
        try {
          switch (r.uri.path) {
            case '/film.mkv' || '/slowstart.mkv':
              if (r.uri.path == '/slowstart.mkv') {
                await Future<void>.delayed(const Duration(milliseconds: 400));
              }
              final start = from ?? 0, end = to ?? size - 1;
              res.statusCode = range == null ? 200 : 206;
              if (range != null) {
                res.headers.set(HttpHeaders.contentRangeHeader, 'bytes $start-$end/$size');
              }
              res.headers.contentType = ContentType('video', 'x-matroska');
              res.contentLength = end - start + 1;
              // About 1.3 MB a second on each connection.
              await trickle(res, end - start + 1, const Duration(milliseconds: 50));
            case '/whole.mp4':
              // Ignores the range: the whole file, from the start.
              res.headers.contentType = ContentType('video', 'mp4');
              res.contentLength = size;
              await trickle(res, size, const Duration(milliseconds: 20));
            case '/gone.mkv':
              res.statusCode = 404;
            case '/locked.mkv':
              res.statusCode = 403;
            case '/page.mkv':
              res.headers.contentType = ContentType.html;
              res.write('<html>Sign in</html>');
            case '/hls/main.m3u8':
              res.write(_master);
            case '/hls/1080/list.m3u8':
              res.write(_media(10));
            case '/hls/720/list.m3u8':
              res.write(_media(10));
            case '/dash/manifest.mpd':
              res.write(_mpd);
            case '/hls/missing.m3u8':
              res.statusCode = 404;
            case '/hls/page.m3u8':
              res.headers.contentType = ContentType.html;
              res.write('<html>Nope</html>');
            default:
              if (r.uri.path.endsWith('.ts') || r.uri.path.endsWith('.m4s')) {
                // Segments of 1 MB, sent slowly: about 650 kB a second.
                res.contentLength = 1024 * 1024;
                await trickle(res, 1024 * 1024, const Duration(milliseconds: 100));
              } else {
                res.statusCode = 404;
              }
          }
        } on Object {
          // The tester hung up, as it does once it has enough.
        }
        try {
          await res.close();
        } on Object {
          // Already gone.
        }
      });
    });

    tearDownAll(() => server.close(force: true));

    test('a web file: timed from its middle, with the wait for the first byte', () async {
      hits.clear();
      final v = await testCopy(
        TestOrder(
          '$base/slowstart.mkv',
          'file',
          cap: 1024 * 1024,
          window: const Duration(seconds: 2),
        ),
      );
      expect(v.alive, isTrue);
      expect(v.parts, isTrue);
      expect(v.bytes, size);
      expect(v.firstByte!.inMilliseconds, greaterThanOrEqualTo(380));
      // Three connections at about 1.3 MB a second each.
      expect(v.speed, inInclusiveRange(1.0e6, 8e6));
      // A first-byte question for the size, then no more than the cap.
      expect(v.read, lessThanOrEqualTo(1024 * 1024 + 2 * 64 * 1024 * 3 + 1024));
      expect(v.answer?.waited, isNotNull);
    });

    test(
      'a size already known goes straight to the middle; a host with no parts is timed too',
      () async {
        final known = await testCopy(
          TestOrder('$base/film.mkv', 'file', bytes: size, cap: 768 * 1024),
        );
        expect(known.alive, isTrue);
        expect(known.speed, isNotNull);
        final whole = await testCopy(TestOrder('$base/whole.mp4', 'file', cap: 512 * 1024));
        expect(whole.alive, isTrue);
        expect(whole.parts, isFalse);
        expect(whole.speed, isNotNull);
      },
    );

    test('only a clear no is dead, as the player\'s check rules', () async {
      expect((await testCopy(TestOrder('$base/gone.mkv', 'file'))).rate(), Rating.dead);
      expect((await testCopy(TestOrder('$base/page.mkv', 'file'))).dead, isTrue);
      final locked = await testCopy(TestOrder('$base/locked.mkv', 'file'));
      expect(locked.alive, isNull);
      expect(locked.dead, isFalse);
      final closed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = closed.port;
      await closed.close();
      expect((await testCopy(TestOrder('http://127.0.0.1:$port/x.mkv', 'file'))).dead, isTrue);
    });

    test('HLS: the list, the sharpest picture\'s list, and three slow segments at once', () async {
      hits.clear();
      final v = await testCopy(
        TestOrder(
          '$base/hls/main.m3u8',
          'hls',
          cap: 3 * 1024 * 1024,
          window: const Duration(seconds: 4),
        ),
      );
      expect(v.alive, isTrue);
      expect(v.languages, {'hin', 'eng'});
      expect(v.need, 3200000 / 8);
      // Three connections of about 650 kB a second each, as the lane reads them.
      expect(v.speed, inInclusiveRange(1.2e6, 3e6));
      expect(v.firstByte, isNotNull);
      expect(hits.take(2), ['/hls/main.m3u8', '/hls/1080/list.m3u8']);
      expect(hits.skip(2).toSet(), {'/hls/1080/seg5.ts', '/hls/1080/seg6.ts', '/hls/1080/seg7.ts'});
      // The cap holds, the lists aside.
      expect(v.read, lessThanOrEqualTo(3 * 1024 * 1024 + 3 * 64 * 1024 + 4096));
      // At about 2 MB a second, a picture that needs 400 kB a second plays; one that needs 4 MB
      // a second wouldn't.
      expect(v.rate(), Rating.good);
      expect(v.rate(4e6), Rating.slow);
    });

    test('DASH: the list and a segment or two, and the sound languages', () async {
      hits.clear();
      final v = await testCopy(TestOrder('$base/dash/manifest.mpd', 'dash', cap: 1024 * 1024));
      expect(v.alive, isTrue);
      expect(v.languages, {'hin', 'jpn'});
      expect(v.speed, isNotNull);
      expect(hits.first, '/dash/manifest.mpd');
      expect(hits.skip(1).first, '/dash/v-6.m4s');
    });

    test('a list that\'s gone or isn\'t a list is dead', () async {
      expect((await testCopy(TestOrder('$base/hls/missing.m3u8', 'hls'))).dead, isTrue);
      expect((await testCopy(TestOrder('$base/hls/page.m3u8', 'hls'))).dead, isTrue);
    });

    test('a test runs on a thread of its own', () async {
      final v = await testOffThread(
        TestOrder('$base/film.mkv', 'file', bytes: size, cap: 512 * 1024),
      );
      expect(v.alive, isTrue);
      expect(v.speed, isNotNull);
    });
  });

  group('verdicts', () {
    final at = DateTime(2026, 11, 9, 20);

    test('a verdict rates against what the copy needs', () {
      Verdict v(double speed) => Verdict(at: at, alive: true, speed: speed);
      expect(v(10).rate(5), Rating.good);
      expect(v(10).rate(7.5), Rating.good);
      expect(v(10).rate(8.4), Rating.tight);
      expect(v(10).rate(9), Rating.slow);
      expect(v(10).rate(), isNull);
      expect(Verdict(at: at, alive: true, speed: 10, need: 9).rate(), Rating.slow);
      expect(Verdict(at: at, alive: false, speed: 10).rate(5), Rating.dead);
      expect(Verdict(at: at, alive: true).rate(5), isNull);
    });

    test('a check\'s answer, by the player\'s rules', () {
      Verdict of(HostAnswer a, [String kind = 'file']) => Verdict.fromAnswer(a, kind: kind, at: at);
      expect(of(const HostAnswer(status: 206, fromStart: true, total: 9)).alive, isTrue);
      expect(of(const HostAnswer(status: 206, fromStart: true, total: 9)).bytes, 9);
      expect(of(const HostAnswer(status: 404)).dead, isTrue);
      expect(of(const HostAnswer(unreachable: true)).dead, isTrue);
      expect(of(const HostAnswer(status: 403)).alive, isNull);
      expect(of(const HostAnswer(timedOut: true)).alive, isNull);
      expect(of(const HostAnswer(status: 200, type: 'text/html')).dead, isTrue);
      expect(of(const HostAnswer(status: 200, type: 'text/html'), 'hls').dead, isFalse);
    });

    test('a later, plainer answer keeps what was measured, unless the copy has gone', () {
      final timed = Verdict(at: at, alive: true, speed: 5e6, languages: const {'hin'});
      final plain = Verdict(at: at, alive: true).over(timed);
      expect(plain.speed, 5e6);
      expect(plain.languages, {'hin'});
      expect(Verdict(at: at, alive: false).over(timed).speed, isNull);
    });

    test('a torrent: no one sharing is dead, too slow is slow', () {
      const total = 3600000000; // a 2-hour film needs 500 kB a second
      final nobody = Verdict.fromHealth(
        const TorrentHealth(total: total),
        at: at,
        minutes: 120,
        why: 'No one is sharing this torrent',
      );
      expect(nobody.rate(), Rating.dead);
      final slow = Verdict.fromHealth(
        const TorrentHealth(peers: 2, speed: 100000, total: total),
        at: at,
        minutes: 120,
        average: 100000,
        why: 'The torrent is too slow for this film',
      );
      expect(slow.rate(), Rating.slow);
      final good = Verdict.fromHealth(
        const TorrentHealth(peers: 9, speed: 2000000, total: total),
        at: at,
        minutes: 120,
      );
      expect(good.alive, isTrue);
      expect(good.rate(), Rating.good);
    });
  });

  group('the queue', () {
    var now = DateTime(2026, 11, 9, 20);
    s.Stream copy(String url, {String kind = 'file', String name = ''}) =>
        s.Stream({'url': url, 'kind': kind, 'name': name});

    test('one test per host at a time, hosts at once, and only the next few', () async {
      final running = <String, int>{};
      var most = 0, together = 0, mostTogether = 0;
      final asked = <String>[];
      final tester = Tester(
        clock: () => now,
        run: (o) async {
          final host = Uri.parse(o.url).host;
          asked.add(o.url);
          running[host] = (running[host] ?? 0) + 1;
          together++;
          if (running[host]! > most) most = running[host]!;
          if (together > mostTogether) mostTogether = together;
          await Future<void>.delayed(const Duration(milliseconds: 30));
          running[host] = running[host]! - 1;
          together--;
          return Verdict(at: now, alive: true, speed: 4e6, read: 1000);
        },
      );
      final list = [
        copy('https://a.example/1.mkv'),
        copy('https://a.example/2.mkv'),
        copy('magnet:?xt=urn:btih:abc', kind: 'torrent'),
        copy('/home/me/film.mkv'),
        copy('https://b.example/3.m3u8', kind: 'hls'),
        copy('https://c.example/4.mpd', kind: 'dash'),
        copy('https://d.example/5.mkv'),
      ];
      final spent = await tester.ahead(list);
      // Torrents and files here aren't tested; the first four that can be are.
      expect(asked.toSet(), {
        'https://a.example/1.mkv',
        'https://a.example/2.mkv',
        'https://b.example/3.m3u8',
        'https://c.example/4.mpd',
      });
      expect(most, 1);
      expect(mostTogether, 3);
      expect(spent, 4000);
      expect(tester.of('https://a.example/2.mkv')?.speed, 4e6);
      // Tested lately: not again.
      asked.clear();
      await tester.ahead(list);
      expect(asked, ['https://d.example/5.mkv']);
      // Ten minutes on, what was found is forgotten and tested again.
      now = now.add(const Duration(minutes: 11));
      expect(tester.of('https://a.example/1.mkv'), isNull);
      asked.clear();
      await tester.ahead(list);
      expect(asked, hasLength(4));
    });

    test(
      'within the budget: each test takes its share and gives back what it didn\'t use',
      () async {
        final caps = <int>[];
        final tester = Tester(
          clock: () => now,
          run: (o) async {
            caps.add(o.cap);
            // Seen to land where it was asked (no debrid host): not held to [Tester.perAccount].
            return Verdict(at: now, alive: true, speed: 1e6, read: o.cap ~/ 2, landed: o.url);
          },
        );
        final list = [for (var i = 0; i < 4; i++) copy('https://same.example/$i.mkv')];
        final spent = await tester.ahead(list, budget: 6 * 1024 * 1024);
        // 4 MB, half used; then what's left (4 MB), half used; then 2 MB; then 1 MB.
        expect(caps, [4 * 1024 * 1024, 4 * 1024 * 1024, 2 * 1024 * 1024, 1024 * 1024]);
        expect(spent, caps.fold<int>(0, (a, b) => a + b ~/ 2));
        caps.clear();
        final none = await Tester(
          clock: () => now,
          run: (o) async {
            caps.add(o.cap);
            return Verdict(at: now, read: o.cap);
          },
        ).ahead(list, budget: 100 * 1024);
        expect(none, 0);
        expect(caps, isEmpty);
      },
    );

    test('what a test finds goes to the host\'s memory and onto the copy', () async {
      final hosts = Hosts(null, () => now);
      final tester = Tester(
        hosts: hosts,
        clock: () => now,
        run: (o) async => Verdict(
          at: now,
          alive: true,
          speed: 3e6,
          bytes: 2000000000,
          languages: const {'hin', 'eng'},
          answer: const HostAnswer(status: 206, waited: Duration(milliseconds: 300)),
        ),
      );
      final film = copy('https://fast.example/film.m3u8', kind: 'hls', name: 'Film 1080p');
      final file = copy('https://fast.example/film.mkv', name: 'Film 1080p');
      await tester.ahead([film, file]);
      expect(hosts.of(film.url)?.speed, closeTo(3e6, 1));
      expect(hosts.of(film.url)?.waitMs, 300);
      final info = StreamInfo.of(film);
      expect(info.languages, {'hin', 'eng'});
      expect(info.multiAudio, isTrue);
      // A size from the host goes on a file, not on a list.
      expect(film.bytes, isNull);
      expect(file.bytes, 2000000000);
    });

    test('tests stop starting once told to (a player opened)', () async {
      final asked = <String>[];
      var go = true;
      final tester = Tester(
        clock: () => now,
        run: (o) async {
          asked.add(o.url);
          // Play is pressed while the first test runs.
          go = false;
          return Verdict(at: now, alive: true, speed: 4e6, read: 1000);
        },
      );
      final list = [for (var i = 0; i < 4; i++) copy('https://same.example/$i.mkv')];
      await tester.ahead(list, still: () => go);
      expect(asked, ['https://same.example/0.mkv']);
      // Not marked as tested: a later call tests them.
      go = true;
      await tester.ahead(list, still: () => go);
      expect(asked, hasLength(2));
    });

    test('checks and readings from elsewhere count, and Try again forgets them', () {
      final tester = Tester(clock: () => now);
      tester.answered('https://x.example/a.mkv', const HostAnswer(status: 404));
      expect(tester.knownDead('https://x.example/a.mkv'), isTrue);
      tester.forget(['https://x.example/a.mkv']);
      expect(tester.of('https://x.example/a.mkv'), isNull);
    });
  });

  test('downloads take copies by what\'s known: gone left out, slow and troubled after', () {
    var now = DateTime(2026, 11, 9, 20);
    final hosts = Hosts(null, () => now);
    final tester = Tester(clock: () => now);
    const fine = 'https://fine.example/a.mkv';
    const slow = 'https://slow.example/b.mkv';
    const dead = 'https://dead.example/c.mkv';
    const troubled = 'https://bad.example/d.mkv';
    const unknown = 'https://new.example/e.mkv';
    tester.heard(slow, Verdict(at: now, alive: true, speed: 1e6));
    tester.heard(fine, Verdict(at: now, alive: true, speed: 9e6));
    tester.heard(dead, Verdict(at: now, alive: false));
    hosts.stuck(troubled);
    hosts.stuck(troubled);
    final ranked = byVerdicts(
      [troubled, slow, dead, fine, unknown],
      (x) => x,
      hosts: hosts,
      tester: tester,
      need: (_) => 2e6,
    );
    expect(ranked, [fine, unknown, slow, troubled]);
    // With nothing known, the order stays.
    expect(byVerdicts([slow, fine], (x) => x), [slow, fine]);
  });

  group('keeping up', () {
    test(
      'not in a copy\'s first minute and a half; then when the stretch shrinks too slowly fed',
      () {
        var now = DateTime(2026, 11, 9, 20);
        final k = KeepingUp(clock: () => now);
        k.started();
        bool reading(double ahead, {double arriving = 3e5, double? need = 5e5}) {
          now = now.add(const Duration(seconds: 5));
          return k.behind(arriving: arriving, ahead: ahead, need: need);
        }

        // Falling behind from the start: not before 90 seconds.
        expect([for (var a = 19.0; a > 2; a -= 1) reading(a)], everyElement(false));
        expect(reading(2), isTrue);
        k.moved();
        // Then 2 minutes before the next move, and on the new copy a minute and a half.
        now = now.add(const Duration(seconds: 40));
        k.started();
        expect([for (var a = 19.0; a > 5; a -= 1) reading(a)], everyElement(false));
        now = now.add(const Duration(minutes: 1));
        expect([reading(15), reading(13), reading(11)].last, isTrue);
        k.moved();
        // After a second move, 5 minutes.
        k.started();
        now = now.add(const Duration(minutes: 4));
        expect([reading(15), reading(13), reading(11)].last, isFalse);
        now = now.add(const Duration(minutes: 1));
        expect([reading(15), reading(13), reading(11)].last, isTrue);
      },
    );

    test('moves stay rare: never for speed with 25 s loaded, longer waits each time', () {
      var now = DateTime(2026, 11, 9, 20);
      final m = Moves(clock: () => now)..started();
      expect(m.may(), isFalse, reason: 'a minute and a half on a copy first');
      now = now.add(const Duration(seconds: 91));
      expect(m.may(), isTrue);
      expect(m.may(ahead: 25), isFalse);
      expect(m.may(ahead: 40, forSpeed: false), isTrue, reason: 'a sharper copy is no rescue');
      for (final wait in const [2, 5, 15, 15]) {
        m
          ..moved()
          ..started();
        now = now.add(Duration(minutes: wait) - const Duration(seconds: 1));
        expect(m.may(), isFalse, reason: 'within $wait minutes');
        now = now.add(const Duration(seconds: 1));
        expect(m.may(), isTrue, reason: 'after $wait minutes');
      }
    });

    test('two stops in a copy\'s first minute and a half: down at once', () {
      var now = DateTime(2026, 12, 12, 20);
      final m = Moves(clock: () => now)..started();
      now = now.add(const Duration(seconds: 20));
      expect(m.may(stalls: 1), isFalse, reason: 'one stop is no bad start');
      expect(m.may(stalls: 2), isTrue);
      expect(m.may(stalls: 2, forSpeed: false), isFalse, reason: 'only down, for speed');
      // Even right after a move, which otherwise waits minutes.
      m
        ..moved()
        ..started();
      now = now.add(const Duration(seconds: 10));
      expect(m.may(), isFalse);
      expect(m.may(stalls: 2), isTrue);
      // Past the first minute and a half, the usual waits again.
      now = now.add(const Duration(seconds: 85));
      expect(m.may(stalls: 2), isFalse, reason: 'within 2 minutes of the last move');
    });

    test('a stretch that holds, a long one, or a copy that arrives fast enough is left alone', () {
      var now = DateTime(2026, 11, 9, 20);
      final k = KeepingUp(clock: () => now)..started();
      now = now.add(const Duration(minutes: 2));
      bool three(List<double> ahead, {double arriving = 3e5, double? need = 5e5}) =>
          [for (final a in ahead) k.behind(arriving: arriving, ahead: a, need: need)].last;
      expect(three([12, 12, 11]), isFalse);
      expect(three([60, 50, 40]), isFalse);
      // Shrinking, but it arrives fast enough: a skip ahead or a pause, not the host.
      expect(three([15, 13, 11], arriving: 9e5), isFalse);
      // Not known what it needs: the shrinking alone says so.
      expect(three([15, 13, 11], arriving: 0, need: null), isTrue);
      // Readings from before a pause don't count.
      k.pause();
      expect(k.behind(arriving: 3e5, ahead: 5, need: 5e5), isFalse);
    });

    test('the copy moved to: one known good for what it needs, no sharper where there\'s one', () {
      final at = DateTime(2026, 11, 9, 20);
      s.Stream copy(String url, String name, int gb) =>
          s.Stream({'url': url, 'kind': 'file', 'name': name, 'size': gb * 1000000000});
      final playing = StreamInfo.of(copy('https://p.example/a.mkv', '1080p', 4));
      final sharp = copy('https://k.example/4k.mkv', '2160p', 8);
      final same = copy('https://s.example/b.mkv', '1080p', 4);
      final slow = copy('https://w.example/c.mkv', '1080p', 4);
      final untested = copy('https://u.example/d.mkv', '720p', 2);
      final verdicts = {
        sharp.url: Verdict(at: at, alive: true, speed: 9e6),
        same.url: Verdict(at: at, alive: true, speed: 9e5),
        slow.url: Verdict(at: at, alive: true, speed: 5e5),
      };
      // A 2-hour film: 4 GB needs about 555 kB a second.
      final others = [
        for (final c in [sharp, slow, untested, same]) (c, StreamInfo.of(c)),
      ];
      expect(keepUpWith(others, playing, verdictOf: (u) => verdicts[u], minutes: 120), same);
      // Only the sharper one is known good: it's taken rather than nothing.
      verdicts.remove(same.url);
      expect(keepUpWith(others, playing, verdictOf: (u) => verdicts[u], minutes: 120), sharp);
      verdicts.remove(sharp.url);
      expect(keepUpWith(others, playing, verdictOf: (u) => verdicts[u], minutes: 120), isNull);
    });
  });

  test('copies the service found missing go after the rest, and still play', () {
    s.Stream copy(String url, Map<String, Object?> extra) =>
        s.Stream({'url': url, 'kind': 'file', 'name': url, ...extra});
    final missing = copy('https://a.example/1.mp4', {'answers': false});
    final fine = copy('https://b.example/2.mp4', {'seeks': true});
    expect(missing.hostLacks, isTrue);
    expect(s.playOrder([missing, fine], null, null), [fine, missing]);
  });

  test(
    'torrents are looked at before opening, side by side: nobody sharing is passed over',
    () async {
      s.Stream torrent(String url) => s.Stream({'url': url, 'kind': 'torrent', 'name': url});
      final asked = <String>[];
      var running = 0, most = 0;
      final tester = Tester(
        run: (_) async => throw StateError('no file tests here'),
        peek: (url) async {
          asked.add(url);
          most = max(most, ++running);
          await Future<void>.delayed(const Duration(milliseconds: 20));
          running--;
          return switch (url) {
            'magnet:?xt=urn:btih:shared' => const TorrentHealth(peers: 3, seeders: 1, total: 900),
            'magnet:?xt=urn:btih:nobody' => const TorrentHealth(),
            _ => const TorrentHealth(connecting: 4),
          };
        },
      );
      final copies = [
        torrent('magnet:?xt=urn:btih:shared'),
        torrent('magnet:?xt=urn:btih:nobody'),
        for (var i = 0; i < 6; i++) torrent('magnet:?xt=urn:btih:more$i'),
      ];
      await tester.ahead(copies);
      // Six at most each time, all at once, and only those not known yet.
      expect(asked, hasLength(Tester.peeks));
      expect(most, Tester.peeks);
      expect(tester.of('magnet:?xt=urn:btih:shared')?.alive, isTrue);
      expect(tester.of('magnet:?xt=urn:btih:shared')?.bytes, 900);
      expect(tester.knownDead('magnet:?xt=urn:btih:nobody'), isTrue);
      // Still reaching peers when the wait ended: not known either way.
      expect(tester.of('magnet:?xt=urn:btih:more0')?.alive, isNull);
      await tester.ahead(copies);
      expect(asked.skip(Tester.peeks), ['magnet:?xt=urn:btih:more4', 'magnet:?xt=urn:btih:more5']);
    },
  );

  group('tests a title page may make', () {
    final now = DateTime(2026, 12, 11, 20);
    s.Stream copy(String url, {String name = ''}) =>
        s.Stream({'url': url, 'kind': 'file', 'name': name});

    test('at most three on a debrid account, and none it says isn\'t on the service', () async {
      addTearDown(forgetLandings);
      forgetLandings();
      final asked = <String>[];
      final tester = Tester(
        clock: () => now,
        run: (o) async {
          asked.add(o.url);
          return Verdict(at: now, alive: true, speed: 4e6, read: 1000, landed: o.url);
        },
      );
      final copies = [
        for (var i = 0; i < 10; i++) copy('https://x$i.download.real-debrid.com/d/$i/film.mkv'),
        copy('https://a.example/1.mkv'),
        copy('https://a.example/2.mkv'),
        copy('https://a.example/3.mkv'),
        copy('https://a.example/4.mkv'),
      ];
      await tester.ahead(copies, count: copies.length, perHost: 2);
      expect(asked.where((u) => u.contains('real-debrid')), hasLength(Tester.perAccount));
      expect(asked.where((u) => u.contains('a.example')), hasLength(4), reason: 'not debrid');

      // A resolver's links: the first says where they land, and they count on that account.
      asked.clear();
      final resolver = [for (var i = 0; i < 8; i++) copy('https://resolver.example/rd/$i')];
      final landing = Tester(
        clock: () => now,
        run: (o) async {
          asked.add(o.url);
          return Verdict(
            at: now,
            alive: true,
            speed: 4e6,
            read: 1000,
            landed: 'https://y.download.real-debrid.com/d/film.mkv',
          );
        },
      );
      await landing.ahead(resolver, count: resolver.length, perHost: 2);
      expect(asked, hasLength(Tester.perAccount));

      // Marked as not on the service yet: never asked for, so never added to the account.
      asked.clear();
      forgetLandings();
      final marked = [
        copy('https://torrentio.example/resolve/1', name: '[RD download] Torrentio 1080p'),
        copy('https://comet.example/play/2', name: '[RD⬇️] Comet 4K'),
        copy('https://mf.example/p/3', name: 'MediaFusion ⏳ 1080p'),
        copy('https://torrentio.example/resolve/4', name: '[RD+] Torrentio 1080p'),
      ];
      expect(marked.map(Tester.uncached), [true, true, true, false]);
      await Tester(
        clock: () => now,
        run: (o) async {
          asked.add(o.url);
          return Verdict(at: now, alive: true, speed: 4e6, read: 1000);
        },
      ).ahead(marked, count: marked.length);
      expect(asked, ['https://torrentio.example/resolve/4']);
    });

    test('torrents aren\'t peeked at where data costs, or once Play is pressed', () async {
      final peeked = <String>[];
      final tester = Tester(
        clock: () => now,
        run: (_) async => throw StateError('none'),
        peek: (url) async {
          peeked.add(url);
          return const TorrentHealth(peers: 2);
        },
      );
      final torrents = [
        s.Stream({'url': 'magnet:?xt=urn:btih:a', 'kind': 'torrent', 'name': 'a'}),
      ];
      await tester.ahead(torrents, metered: true);
      await tester.ahead(torrents, still: () => false);
      expect(peeked, isEmpty);
      await tester.ahead(torrents);
      expect(peeked, ['magnet:?xt=urn:btih:a']);
    });

    test('a bad address leaves nothing marked as under test; old verdicts are swept', () async {
      var at = now;
      final tester = Tester(
        clock: () => at,
        run: (o) async => Verdict(at: at, alive: true, speed: 4e6, read: 1000),
      );
      // Not an address Uri.parse takes: its host's tests still end, and the copies after it
      // are tested on another round.
      final bad = copy('https://[bad/1.mkv');
      final next = copy('https://[bad/2.mkv');
      await tester.ahead([bad, next], perHost: 2);
      await tester.ahead([copy('https://ok.example/1.mkv')]);
      for (var i = 0; i < 20; i++) {
        tester.heard('https://h$i.example/f', Verdict(at: at, alive: true));
      }
      final before = tester.kept;
      expect(before, greaterThanOrEqualTo(20));
      at = at.add(Tester.keep + const Duration(minutes: 1));
      tester.heard('https://new.example/f', Verdict(at: at, alive: true));
      expect(tester.kept, 1);
    });
  });
}
