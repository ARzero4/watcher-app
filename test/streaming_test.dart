// Streaming, from the sources to the picture (docs/plan.md, "Planned: streaming"): routing each
// kind of input, ranking, the race at Play, rare moves, per-network speed, health, and the
// player's store. Local only: fakes, fake clocks and servers on 127.0.0.1.
import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/best_copies.dart';
import 'package:watcher/player/decoders.dart';
import 'package:watcher/player/engine.dart';
import 'package:watcher/player/health.dart';
import 'package:watcher/player/hosts.dart';
import 'package:watcher/player/net_speed.dart';
import 'package:watcher/player/prefs.dart';
import 'package:watcher/player/stream_info.dart';
import 'package:watcher/player/streams.dart';
import 'package:watcher/player/tester.dart';

PlayerPrefs _prefs() {
  final dir = Directory.systemTemp.createTempSync('watcher-streaming');
  addTearDown(() => dir.deleteSync(recursive: true));
  return PlayerPrefs(File('${dir.path}/player.json'));
}

void main() {
  // No lane here: a debrid account's room is always there.
  laneBorrow = (account, want) async => want;
  laneGiveBack = (account, n) {};
  group('every kind of input', () {
    test('each source field goes its own way', () {
      Input of(Map<String, dynamic> raw) => Stream(raw).input;
      expect(of({'url': 'https://h.example/film.mkv', 'kind': 'file'}), Input.web);
      expect(of({'url': 'https://h.example/a.m3u8'}), Input.hls);
      expect(of({'url': 'https://h.example/a.mpd'}), Input.dash);
      expect(of({'url': 'https://h.example/a.m3u8', 'kind': 'hls', 'live': true}), Input.live);
      expect(of({'url': 'rtmp://h.example/live'}), Input.live);
      expect(of({'url': 'rtsp://cam.example/1'}), Input.live);
      expect(of({'url': '/home/me/film.mkv'}), Input.local);
      expect(of({'url': 'content://media/external/video/1'}), Input.local);
      expect(of({'infoHash': 'a' * 40}), Input.torrent);
      expect(of({'url': 'magnet:?xt=urn:btih:abc', 'kind': 'torrent'}), Input.torrent);
      expect(of({'ytId': 'dQw4w9WgXcQ'}), Input.youtube);
      expect(of({'externalUrl': 'https://site.example/watch'}), Input.link);
      expect(
        of({
          'rarUrls': [
            {'url': 'https://h.example/a.rar', 'bytes': 1},
          ],
        }),
        Input.archive,
      );
      expect(of({'nzbUrl': 'https://h.example/a.nzb'}), Input.usenet);
      expect(of({'name': 'nothing'}), Input.none);
    });

    test('what plays here, what opens in the browser, and what isn\'t offered', () {
      final yt = Stream({'ytId': 'dQw4w9WgXcQ'});
      expect(yt.kind, 'link');
      expect(yt.playsHere, isFalse);
      expect(yt.externalUrl, 'https://www.youtube.com/watch?v=dQw4w9WgXcQ');
      final torrent = Stream({'infoHash': 'A' * 40});
      expect(torrent.kind, 'torrent');
      expect(torrent.url, 'magnet:?xt=urn:btih:${'a' * 40}');
      expect(Stream({'nzbUrl': 'https://h.example/a.nzb'}).playsHere, isFalse);
      expect(Stream({'url': 'https://h.example/a.m3u8', 'drm': true}).playsHere, isFalse);
      expect(Stream({'url': 'https://h.example/a.m3u8', 'drm': true}).notOffered, 'protected');
      final one = Stream({
        'rarUrls': [
          {'url': 'https://h.example/a.rar'},
        ],
      });
      expect(one.kind, 'archive');
      expect(one.playsHere, isTrue);
      expect(one.url, 'https://h.example/a.rar');
      final volumes = Stream({
        'rarUrls': ['https://h.example/a.part1.rar', 'https://h.example/a.part2.rar'],
      });
      expect(volumes.notOffered, 'download');
      // Not ready for a browser says nothing about this player: it plays like any other.
      final mkv = Stream({
        'url': 'https://h.example/film.mkv',
        'behaviorHints': {'notWebReady': true},
      });
      expect(mkv.kind, 'file');
      expect(mkv.playsHere, isTrue);
    });

    test('an add-on\'s proxyHeaders are sent, with what the service passed on', () {
      final s = Stream({
        'url': 'https://h.example/film.mkv',
        'headers': {'Referer': 'https://from.example'},
        'behaviorHints': {
          'proxyHeaders': {
            'request': {'User-Agent': 'Agent, with a comma', 'Bad Name': 'x', 'Origin': 'a\nb'},
            'response': {'Content-Type': 'video/mp4'},
          },
        },
      });
      expect(s.headers, {'User-Agent': 'Agent, with a comma', 'Referer': 'https://from.example'});
    });

    test('a live stream or an Android content:// file isn\'t checked ahead', () async {
      expect(await checkStream(Stream({'url': 'rtmp://h.example/live'})), isNull);
      expect(await checkStream(Stream({'url': 'content://media/external/video/1'})), isNull);
      final dir = Directory.systemTemp.createTempSync('watcher-local');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/film.mkv')..writeAsStringSync('x');
      expect(await checkStream(Stream({'url': file.uri.toString()})), isTrue);
      expect(await checkStream(Stream({'url': file.path})), isTrue);
    });

    test('a stored archive streams; a compressed one doesn\'t', () {
      Uint8List zip(int method, {bool locked = false}) => Uint8List.fromList([
        0x50, 0x4B, 0x03, 0x04, 20, 0, locked ? 1 : 0, 0, method, 0, //
        ...List.filled(20, 0),
      ]);
      expect(storedArchive(zip(0)), isTrue);
      expect(storedArchive(zip(8)), isFalse);
      expect(storedArchive(zip(0, locked: true)), isFalse);
      List<int> rar4(int method) => [
        0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x00, //
        // The archive's own block: 13 bytes.
        0, 0, 0x73, 0, 0, 13, 0, 0, 0, 0, 0, 0, 0,
        // A file block, its method at 25.
        0, 0, 0x74, 0, 0x80, 40, 0, ...List.filled(18, 0), method, ...List.filled(14, 0),
      ];
      expect(storedArchive(rar4(0x30)), isTrue);
      expect(storedArchive(rar4(0x33)), isFalse);
      List<int> rar5(int compression) => [
        0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x01, 0x00, //
        // The main header: check sum, size 3, type 1, flags 0, archive flags 0.
        0, 0, 0, 0, 3, 1, 0, 0,
        // A file header: check sum, size, type 2, flags 2 (data size follows), data size 5,
        // file flags 0, unpacked size 5, attributes 0, then the compression.
        0, 0, 0, 0, 12, 2, 2, 5, 0, 5, 0, compression & 0x7F | 0x80, compression >> 7,
      ];
      expect(storedArchive(rar5(0)), isTrue);
      expect(storedArchive(rar5(3 << 7)), isFalse);
      // A header whose data size is written in 63 bits (as large as it allows): not understood,
      // never an error.
      final huge = [
        0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x01, 0x00, //
        0, 0, 0, 0, 3, 3, 2, ...List.filled(8, 0xFF), 0x7F, //
        ...List.filled(40, 0),
      ];
      expect(storedArchive(huge), isNull);
      final wraps = [
        0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x01, 0x00, //
        0, 0, 0, 0, ...List.filled(8, 0xFF), 0x40, 3, 0, //
        ...List.filled(40, 0),
      ];
      expect(storedArchive(wraps), isNull);
      final tar = List<int>.filled(512, 0)..setAll(257, 'ustar'.codeUnits);
      expect(storedArchive(tar), isTrue);
      expect(storedArchive([1, 2, 3]), isNull);
      expect(
        archiveAddress('https://h.example/a b.rar', 'Film/film.mkv'),
        'archive://https%3A%2F%2Fh.example%2Fa%20b.rar|/Film/film.mkv',
      );
      expect(archiveAddress('https://h.example/a.rar', null), 'https://h.example/a.rar');
    });

    test('HLS and DASH: a protected list and a live one are told apart', () {
      expect(
        readHls('#EXTM3U\n#EXT-X-KEY:METHOD=SAMPLE-AES,URI="skd://x"\n', 'https://h/a').drm,
        isTrue,
      );
      expect(
        readHls(
          '#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="k",KEYFORMAT="com.widevine"\n',
          'https://h/a',
        ).drm,
        isTrue,
      );
      expect(readHls('#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="k"\n', 'https://h/a').drm, isFalse);
      const live = '#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXTINF:6,\na.ts\n#EXTINF:6,\nb.ts\n';
      expect(readHls(live, 'https://h/a').live, isTrue);
      expect(readHls('$live#EXT-X-ENDLIST\n', 'https://h/a').live, isFalse);
      expect(readHls('#EXT-X-PLAYLIST-TYPE:VOD\n$live', 'https://h/a').live, isFalse);
    });

    test('DASH: ContentProtection is protected, a dynamic list is live', () async {
      const locked =
          '<MPD><Period><AdaptationSet><ContentProtection schemeIdUri="urn:uuid:x"/>'
          '</AdaptationSet></Period></MPD>';
      expect((await readDash(locked, 'https://h/a.mpd')).drm, isTrue);
      const moving = '<MPD type="dynamic"><Period></Period></MPD>';
      expect((await readDash(moving, 'https://h/a.mpd')).live, isTrue);
    });

    test('a test that found a live or protected stream marks the copy', () async {
      final tester = Tester(
        run: (o) async => Verdict(at: DateTime.now(), alive: true, drm: o.url.contains('drm')),
      );
      final drm = Stream({'url': 'https://h.example/drm.m3u8', 'kind': 'hls'});
      await tester.ahead([drm]);
      expect(drm.drm, isTrue);
      expect(drm.playsHere, isFalse);
      expect(Tester.testable(drm), isFalse);
    });
  });

  group('choosing copies', () {
    final at = DateTime(2026, 11, 10, 20);

    test('a speed that\'s only a floor calls a copy slow only when far under its need', () {
      final floor = Verdict(at: at, alive: true, speed: 1e6, atLeast: true);
      expect(floor.rate(2e6), isNull);
      expect(floor.rate(5e6), Rating.slow, reason: 'under a third of what it needs');
      expect(floor.rate(5e5), Rating.good);
      expect(Verdict(at: at, alive: true, speed: 1e6).rate(5e6), Rating.slow);
      // A later, plainer reading keeps the floor with its speed.
      expect(Verdict(at: at, alive: true).over(floor).atLeast, isTrue);
    });

    test('a test reads what the copy needs: at least 1 MB, at most the cap', () {
      const mb = 1024 * 1024;
      expect(Tester.sizeFor(null, 4 * mb), 4 * mb);
      expect(Tester.sizeFor(1e5, 4 * mb), mb);
      expect(Tester.sizeFor(1e6, 4 * mb), 3000000);
      expect(Tester.sizeFor(1e7, 4 * mb), 4 * mb);
    });

    test('tests take the need into account', () async {
      final caps = <int>[];
      final tester = Tester(
        run: (o) async {
          caps.add(o.cap);
          return Verdict(at: at, alive: true, speed: 1e6, read: 1000);
        },
      );
      await tester.ahead([
        Stream({'url': 'https://a.example/1.mkv'}),
      ], need: (_) => 2e5);
      expect(caps, [1024 * 1024]);
    });

    test('a copy whose test ended at its limit at once is a floor', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      const size = 64 * 1024 * 1024;
      server.listen((r) async {
        final m = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(r.headers.value('range') ?? '');
        final from = int.parse(m?[1] ?? '0');
        final to = (m?[2] ?? '').isEmpty ? size - 1 : int.parse(m![2]!);
        r.response
          ..statusCode = 206
          ..headers.set('content-range', 'bytes $from-$to/$size')
          ..contentLength = to - from + 1;
        try {
          for (var at = from; at <= to; at += 64 * 1024) {
            r.response.add(Uint8List(min(64 * 1024, to + 1 - at)));
            await r.response.flush();
          }
          await r.response.close();
        } on Object {
          // Let go.
        }
      });
      final v = await testCopy(
        TestOrder('http://127.0.0.1:${server.port}/film.mkv', 'file', bytes: size, cap: 1 << 20),
      );
      expect(v.alive, isTrue);
      expect(v.atLeast, isTrue);
      // Its answer says the host gives parts, so the fast lane needn't ask again.
      expect(laneKnows(v.answer)?.total, size);
    });

    test('a hardware-less computer ranks 4K HEVC well down; a stalling host too', () {
      final prefs = _prefs();
      final hevc = Stream({'url': 'https://a.example/1.mkv', 'name': '2160p HEVC'});
      final info = StreamInfo.of(hevc);
      expect(Decoders.computerDecodes(info, prefs), isTrue);
      Decoders.decodedOnComputer('HEVC', false, false, prefs);
      expect(Decoders.computerDecodes(info, prefs), isFalse);
      final h264 = StreamInfo.of(Stream({'url': 'u', 'name': '2160p x264'}));
      expect(Decoders.computerDecodes(h264, prefs), isTrue);
      final plain = copyScore(hevc, info);
      final soft = copyScore(hevc, info, hardware: (i) => Decoders.computerDecodes(i, prefs));
      expect(soft - plain, 120);
      Decoders.decodedOnComputer('HEVC', false, true, prefs);
      expect(Decoders.computerDecodes(info, prefs), isTrue);
      final stalls = HostRecord(at: at, stalls: 0.2, startMs: 12000);
      expect(copyScore(hevc, info, host: stalls) - plain, 140);
    });

    test('an expired link is matched to the same file in a fresh answer', () {
      Stream copy(String url, String addon, {String? file, String name = '1080p', int? size}) =>
          Stream({
            'url': url,
            'kind': 'file',
            'addon': addon,
            'name': name,
            'size': ?size,
            if (file != null) 'behaviorHints': {'filename': file},
          });
      final old = copy('https://d.example/old', 'A', file: 'Film.2024.1080p.mkv');
      final fresh = [
        copy('https://d.example/other', 'A', file: 'Other.mkv'),
        copy('https://e.example/same', 'B', file: 'Film.2024.1080p.mkv'),
        copy('https://d.example/new', 'A', file: 'Film.2024.1080p.mkv'),
      ];
      expect(sameFileIn(fresh, old)?.url, 'https://d.example/new');
      expect(sameFileIn(fresh.take(2).toList(), old)?.url, 'https://e.example/same');
      // Nothing names the file: only the same add-on's copy of the same name.
      final bare = copy('https://d.example/x', 'A', name: 'Film 1080p');
      expect(sameFileIn([copy('https://e.example/y', 'B', name: 'Film 1080p')], bare), isNull);
      expect(
        sameFileIn([copy('https://d.example/z', 'A', name: 'Film 1080p')], bare)?.url,
        'https://d.example/z',
      );
    });
  });

  group('the race at Play', () {
    Stream copy(String n) => Stream({'url': 'https://$n.example/f'});
    // A read that answers after [after], its first bytes at [speed] bytes a second.
    Future<Verdict> answers(Duration after, {double? speed, bool? alive = true}) async {
      await Future<void>.delayed(after);
      return Verdict(at: DateTime.now(), alive: alive, speed: speed, atLeast: true);
    }

    test('every copy is asked at once; the best-ranked that passes plays', () async {
      final asked = <String>[];
      final copies = [
        for (final n in ['a', 'b', 'c', 'd', 'e']) copy(n),
      ];
      final clock = Stopwatch()..start();
      final won = await race(copies, (s) {
        asked.add(s.url);
        // The first answers a little later than the rest, and passes: it plays, without
        // waiting for anything after it.
        return answers(Duration(milliseconds: s.url.contains('a.') ? 150 : 20), speed: 5e6);
      }, need: (_) => 1e6);
      expect(won?.url, 'https://a.example/f');
      expect(asked, hasLength(5), reason: 'all asked together, not the top few in turn');
      expect(clock.elapsed, lessThan(const Duration(milliseconds: 600)));
    });

    test('a copy passes only when its first bytes come at 1.3 times its bitrate', () async {
      final copies = [
        for (final n in ['a', 'b', 'c']) copy(n),
      ];
      // a: alive but at 1.2 times what it needs; b: 1.4 times; c: what it needs isn't known.
      final speeds = {'a': 1.2e6, 'b': 1.4e6, 'c': null};
      final won = await race(
        copies,
        (s) => answers(
          const Duration(milliseconds: 20),
          speed: speeds[Uri.parse(s.url).host.split('.').first],
        ),
        need: (s) => s.url.contains('c.') ? null : 1e6,
      );
      expect(won?.url, 'https://b.example/f');
      // What it needs unknown: answering is enough.
      final unknown = await race(
        [copies[0], copies[2]],
        (s) => answers(const Duration(milliseconds: 20), speed: s.url.contains('a.') ? 1e6 : null),
        need: (s) => s.url.contains('c.') ? null : 1e6,
      );
      expect(unknown?.url, 'https://c.example/f');
      expect(startsWell(Verdict(at: DateTime.now(), alive: true, speed: 1.3e6), 1e6), isTrue);
      expect(startsWell(Verdict(at: DateTime.now(), alive: true, speed: 1.29e6), 1e6), isFalse);
      expect(startsWell(Verdict(at: DateTime.now(), alive: true), null), isTrue);
      expect(startsWell(Verdict(at: DateTime.now(), alive: true), 1e6), isFalse);
    });

    test('no more than atOnce reads run together', () async {
      var now = 0, most = 0;
      final copies = [
        for (final n in ['a', 'b', 'c', 'd', 'e', 'f']) copy(n),
      ];
      final won = await race(
        copies,
        (s) async {
          most = max(most, ++now);
          try {
            return await answers(
              const Duration(milliseconds: 30),
              speed: s.url.contains('f.') ? 5e6 : 1,
            );
          } finally {
            now--;
          }
        },
        need: (_) => 1e6,
        atOnce: 3,
      );
      expect(won?.url, 'https://f.example/f');
      expect(most, 3);
    });

    test('only sharper copies the speed carries are checked, sharpest first', () {
      const gb = 1000 * 1000 * 1000;
      (Stream, StreamInfo) c(String name, int bytes) {
        final s = Stream({'url': 'https://h.example/$name', 'name': 'Film $name', 'size': bytes});
        return (s, StreamInfo.of(s));
      }

      final copies = [
        c('720p', gb),
        c('1080p', 4 * gb),
        c('1080p.x', 12 * gb),
        c('2160p', 30 * gb),
      ];
      // 100 minutes: 4 GB needs about 0.67 MB/s, 12 GB 2 MB/s.
      List<String> up(double speed, {int? most, int at = 0}) => [
        for (final x in upCopies(copies, copies[at].$2, speed: speed, minutes: 100, most: most))
          x.url.split('/').last,
      ];
      // 100 minutes: 30 GB needs 5 MB/s.
      expect(up(1.5e6), ['1080p']);
      expect(up(5e6), ['1080p.x', '1080p']);
      expect(up(0.5e6), isEmpty);
      // A fast line: 4K first, straight from 720p.
      expect(up(50e6), ['2160p', '1080p.x', '1080p']);
      expect(up(50e6, at: 1), ['2160p']);
      expect(up(50e6, most: 1080), ['1080p.x', '1080p']);
      expect(up(50e6, at: 3), isEmpty);
    });

    test('a lower copy that passes waits for better-ranked ones still reading', () async {
      final copies = [
        for (final n in ['a', 'b']) copy(n),
      ];
      final clock = Stopwatch()..start();
      // b passes at once; a, ranked first, passes at 300 ms: a plays.
      final first = await race(
        copies,
        (s) => s.url.contains('a.')
            ? answers(const Duration(milliseconds: 300), speed: 5e6)
            : answers(const Duration(milliseconds: 10), speed: 5e6),
        need: (_) => 1e6,
      );
      expect(first?.url, 'https://a.example/f');
      // a too slow: b plays as soon as a is heard of, not at the give-up.
      clock.reset();
      final second = await race(
        copies,
        (s) => s.url.contains('a.')
            ? answers(const Duration(milliseconds: 300), speed: 0.5e6)
            : answers(const Duration(milliseconds: 10), speed: 5e6),
        need: (_) => 1e6,
      );
      expect(second?.url, 'https://b.example/f');
      expect(clock.elapsed, lessThan(const Duration(milliseconds: 1500)));
      // a never answers: b plays at the give-up.
      clock.reset();
      final late = await race(
        copies,
        (s) => s.url.contains('a.')
            ? Completer<Verdict>().future
            : answers(const Duration(milliseconds: 10), speed: 5e6),
        need: (_) => 1e6,
        limit: const Duration(milliseconds: 300),
      );
      expect(late?.url, 'https://b.example/f');
      expect(clock.elapsed, greaterThanOrEqualTo(const Duration(milliseconds: 280)));
    });

    test('a better copy still reading has a head start only when clearly better', () async {
      final copies = [
        for (final n in ['a', 'b']) copy(n),
      ];
      Future<Verdict> look(Stream s) => s.url.contains('a.')
          ? answers(const Duration(seconds: 3), speed: 5e6)
          : answers(const Duration(milliseconds: 10), speed: 5e6);
      // Not clearly better: b plays at once.
      final clock = Stopwatch()..start();
      final even = await race(copies, look, need: (_) => 1e6, leadOver: (_, _) => Duration.zero);
      expect(even?.url, 'https://b.example/f');
      expect(clock.elapsed, lessThan(const Duration(milliseconds: 300)));
      // Clearly better: a is waited for its head start, then b plays.
      clock.reset();
      final held = await race(
        copies,
        look,
        need: (_) => 1e6,
        leadOver: (_, _) => const Duration(milliseconds: 400),
      );
      expect(held?.url, 'https://b.example/f');
      expect(clock.elapsed, greaterThanOrEqualTo(const Duration(milliseconds: 380)));
      expect(clock.elapsed, lessThan(const Duration(milliseconds: 1500)));
      final w = Weighing();
      Stream named(String name) => Stream({'url': 'https://x.example/$name', 'name': name});
      final sharp = named('Film 2160p WEB-DL'), soft = named('Film 480p WEBRip');
      expect(raceLead(w, sharp, soft), const Duration(milliseconds: 1500));
      expect(raceLead(w, soft, sharp), Duration.zero);
    });

    test('none passes: the one nearest what it needs; none answering, null', () async {
      final heard = <String>[];
      final copies = [
        for (final n in ['a', 'b', 'c']) copy(n),
      ];
      final speeds = {'a': 0.3e6, 'b': 0.9e6, 'c': 0.6e6};
      final nearest = await race(
        copies,
        (s) => answers(
          const Duration(milliseconds: 10),
          speed: speeds[Uri.parse(s.url).host.split('.').first],
        ),
        need: (_) => 1e6,
        found: (s, _) => heard.add(s.url),
      );
      expect(nearest?.url, 'https://b.example/f');
      expect(heard, hasLength(3));
      final none = await race(
        copies,
        (s) => answers(const Duration(milliseconds: 10), alive: false),
      );
      expect(none, isNull);
      final slow = await race(
        copies,
        (s) => Completer<Verdict>().future,
        limit: const Duration(milliseconds: 100),
      );
      expect(slow, isNull);
    });

    test('within what each host allows at once; the rest follow as reads end', () async {
      final running = <String, int>{}, most = <String, int>{};
      final copies = [
        for (var i = 0; i < 5; i++) Stream({'url': 'https://rd.example/$i'}),
        for (var i = 0; i < 3; i++) Stream({'url': 'https://pd.example/$i'}),
        for (var i = 0; i < 4; i++) Stream({'url': 'https://free.example/$i'}),
      ];
      String key(Stream s) => Uri.parse(s.url).host;
      final won = await race(
        copies,
        (s) async {
          final k = key(s);
          running[k] = (running[k] ?? 0) + 1;
          most[k] = max(most[k] ?? 0, running[k]!);
          await Future<void>.delayed(const Duration(milliseconds: 30));
          running[k] = running[k]! - 1;
          return Verdict(at: DateTime.now(), alive: false);
        },
        keyOf: key,
        most: (k) => switch (k) {
          'rd.example' => 3,
          'pd.example' => 1,
          _ => null,
        },
      );
      expect(won, isNull);
      expect(most, {'rd.example': 3, 'pd.example': 1, 'free.example': 4});
      // A debrid account's three connections, an address whose landing isn't known one at a
      // time, a host the lane learned a limit for, that limit.
      expect(raceMost('debrid:rd'), Tester.perAccount);
      expect(raceMost('?https://hub.example:443'), 1);
      Hosts.laneLimit = (u) => u.host == 'pixeldrain.com' ? 2 : null;
      addTearDown(() => Hosts.laneLimit = null);
      expect(raceMost('host:pixeldrain.com'), 2);
      expect(raceMost('host:r2.example'), isNull);
    });

    test('a quick read stops at once when another copy is chosen', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((r) async {
        r.response
          ..statusCode = 206
          ..headers.set('content-range', 'bytes 0-1048575/9000000');
        // A trickle: 16 KB every 50 ms.
        for (var i = 0; i < 64; i++) {
          r.response.add(Uint8List(16 * 1024));
          await r.response.flush();
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        await r.response.close();
      });
      final stop = Completer<void>();
      final clock = Stopwatch()..start();
      final reading = quickRead(
        Stream({'url': 'http://127.0.0.1:${server.port}/film.mkv'}),
        stop: stop.future,
      );
      Timer(const Duration(milliseconds: 200), stop.complete);
      final v = await reading;
      expect(clock.elapsed, lessThan(const Duration(seconds: 1)));
      expect(v.speed, isNull, reason: 'stopped: its speed is untold');
      // With what it needs known, the read ends once its bytes clearly can't come fast enough.
      clock.reset();
      final slow = await quickRead(
        Stream({'url': 'http://127.0.0.1:${server.port}/film.mkv'}),
        need: 2e6,
      );
      expect(clock.elapsed, lessThan(const Duration(seconds: 2)));
      expect(slow.alive, isTrue);
      expect(startsWell(slow, 2e6), isFalse);
    });

    test('a quick read: the start of a file, whether it gives parts, its size', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((r) async {
        if (r.uri.path == '/gone.mkv') {
          r.response.statusCode = 404;
        } else {
          r.response
            ..statusCode = 206
            ..headers.set('content-range', 'bytes 0-262143/9000000')
            ..add(Uint8List(262144));
        }
        await r.response.close();
      });
      final base = 'http://127.0.0.1:${server.port}';
      final v = await quickRead(Stream({'url': '$base/film.mkv'}));
      expect(v.alive, isTrue);
      expect(v.parts, isTrue);
      expect(v.bytes, 9000000);
      expect(v.firstByte, isNotNull);
      expect((await quickRead(Stream({'url': '$base/gone.mkv'}))).dead, isTrue);
    });
  });

  group('moving copies', () {
    test('a copy moved to must come 1.3 times as fast as the one playing', () {
      final at = DateTime(2026, 11, 10, 20);
      Stream copy(String url) => Stream({'url': url, 'kind': 'file', 'name': '1080p'});
      final playing = StreamInfo.of(copy('https://p.example/a'));
      final other = copy('https://o.example/b');
      final verdicts = {other.url: Verdict(at: at, alive: true, speed: 1.2e6)};
      final others = [(other, StreamInfo.of(other))];
      Stream? pick(double arriving) =>
          keepUpWith(others, playing, verdictOf: (u) => verdicts[u], arriving: arriving);
      // Its need unknown, a measured speed rates nothing: give it one.
      verdicts[other.url] = Verdict(at: at, alive: true, speed: 1.2e6, need: 5e5);
      expect(pick(1e6), isNull);
      expect(pick(9e5), other);
      expect(pick(0), other);
    });
  });

  group('the speed, per network', () {
    test('each network keeps its own, an old one fades, and the lane flat out lowers it', () {
      var now = DateTime(2026, 11, 10, 20);
      final on = ValueNotifier(const NetworkNow(key: 'wifi:home', known: true));
      final speed = NetSpeed(_prefs(), null, () => now, on);
      speed.saw(5e6);
      expect(speed.value, 5e6);
      on.value = const NetworkNow(key: 'mobile', metered: true, known: true, down: 2e6);
      // Nothing measured on mobile data: half the system's estimate.
      expect(speed.value, 1e6);
      speed.saw(1.5e6);
      expect(speed.value, 1.5e6);
      on.value = const NetworkNow(key: 'wifi:home', known: true);
      expect(speed.value, 5e6);
      now = now.add(const Duration(hours: 6));
      expect(speed.value, closeTo(3.75e6, 1));
      now = now.add(const Duration(days: 8));
      expect(speed.value, isNull);
      speed.saw(4e6);
      speed.flatOut(2e6);
      expect(speed.value, closeTo(3.4e6, 1));
      speed.flatOut(9e6);
      expect(speed.value, 9e6);
    });

    test('a reading from the future (the clock put back) counts as new, not as more', () {
      var now = DateTime(2026, 11, 10, 20);
      final on = ValueNotifier(const NetworkNow(key: 'wifi:home', known: true));
      final speed = NetSpeed(_prefs(), null, () => now, on);
      speed.saw(5e6);
      now = now.subtract(const Duration(days: 1));
      expect(speed.value, 5e6);
    });

    test('kept per network across starts', () {
      final prefs = _prefs();
      final on = ValueNotifier(const NetworkNow(key: 'wifi:a', known: true));
      NetSpeed(prefs, null, null, on).saw(7e6);
      expect(NetSpeed(prefs, null, null, on).value, 7e6);
      on.value = const NetworkNow(key: 'wifi:b', known: true);
      expect(NetSpeed(prefs, null, null, on).value, isNull);
    });
  });

  group('health', () {
    test('a copy opened after one that failed counts its wait from its own opening', () {
      var now = DateTime(2026, 11, 10, 20);
      final h = PlayHealth(clock: () => now);
      // Play: the first copy opens and fails after 8 s.
      now = now.add(const Duration(milliseconds: 200));
      h.opening();
      now = now.add(const Duration(seconds: 8));
      // The next copy opens, and shows a picture 1.5 s later.
      h.opening();
      now = now.add(const Duration(milliseconds: 1500));
      h.pictured();
      expect(h.firstPicture, const Duration(milliseconds: 1500));
      // The first copy's wait still counts from Play.
      final again = PlayHealth(clock: () => now);
      now = now.add(const Duration(milliseconds: 300));
      again.opening();
      now = now.add(const Duration(seconds: 2));
      again.pictured();
      expect(again.firstPicture, const Duration(milliseconds: 2300));
    });

    test('the real wait: from Play, each step, to the first frame', () {
      var now = DateTime(2026, 12, 12, 20);
      final h = PlayHealth(clock: () => now);
      // The page opened a while before Play's own clock starts.
      now = now.add(const Duration(seconds: 3));
      h.begin();
      now = now.add(const Duration(milliseconds: 400));
      h.step('list');
      now = now.add(const Duration(milliseconds: 900));
      h.step('race');
      h.opening();
      now = now.add(const Duration(milliseconds: 300));
      h.step('lane');
      now = now.add(const Duration(milliseconds: 200));
      h.step('mpv');
      // Counted once: a later reading of a step doesn't move it.
      now = now.add(const Duration(milliseconds: 100));
      h.step('lane');
      now = now.add(const Duration(milliseconds: 500));
      h.pictured();
      h.pictured();
      expect(h.firstPicture, const Duration(milliseconds: 2400));
      expect(h.steps, {
        'list': const Duration(milliseconds: 400),
        'race': const Duration(milliseconds: 1300),
        'lane': const Duration(milliseconds: 1600),
        'mpv': const Duration(milliseconds: 1800),
        'frame': const Duration(milliseconds: 2400),
      });
      // Into the host's record, as running averages.
      final hosts = Hosts(null, () => now);
      hosts.played('https://a.example/f', firstPicture: h.firstPicture, steps: h.steps);
      final r = hosts.of('https://a.example/f')!;
      expect(r.steps['frame'], 2400);
      expect(HostRecord.fromJson(r.toJson())?.steps['race'], 1300);
      // A copy opened after that one: its steps from its own opening.
      h.opening();
      now = now.add(const Duration(milliseconds: 700));
      h.step('lane');
      expect(h.steps, {'lane': const Duration(milliseconds: 700)});
    });

    test('first picture, stops and their share, and the light', () {
      var now = DateTime(2026, 11, 10, 20);
      final h = PlayHealth(clock: () => now);
      expect(h.light, isNull);
      now = now.add(const Duration(milliseconds: 1800));
      h.pictured();
      expect(h.firstPicture, const Duration(milliseconds: 1800));
      h.reading(ahead: 30, arriving: 3e6, need: 1e6);
      expect(h.light, Light.green);
      for (var i = 0; i < 60; i++) {
        now = now.add(const Duration(seconds: 1));
        h.tick(playing: true);
      }
      expect(h.watched, const Duration(seconds: 60));
      h.reading(ahead: 20, arriving: 1.2e6, need: 1e6);
      expect(h.light, Light.amber);
      h.waiting(true);
      now = now.add(const Duration(seconds: 15));
      h.tick(playing: true);
      h.waiting(false);
      expect(h.stalls, 1);
      expect(h.stallShare, closeTo(0.2, 0.001));
      h.reading(ahead: 30, arriving: 3e6, need: 1e6);
      expect(h.light, Light.red, reason: 'a stop in the last minute');
      now = now.add(const Duration(minutes: 2));
      h.reading(ahead: 31, arriving: 3e6, need: 1e6);
      expect(h.light, Light.green);
      h.reading(ahead: 31, arriving: 8e5, need: 1e6);
      expect(h.light, Light.red, reason: 'slower than it plays');
      // A short wait is a skip settling.
      h.waiting(true);
      now = now.add(const Duration(milliseconds: 400));
      h.waiting(false);
      expect(h.stalls, 1);
    });

    test('how a film played goes to its host', () {
      final now = DateTime(2026, 11, 10, 20);
      final hosts = Hosts(null, () => now);
      hosts.played(
        'https://a.example/f',
        firstPicture: const Duration(seconds: 2),
        stallShare: 0.1,
      );
      final r = hosts.of('https://a.example/f')!;
      expect(r.startMs, 2000);
      expect(r.stalls, 0.1);
      expect(HostRecord.fromJson(r.toJson())?.stalls, 0.1);
      expect(Hosts.debrid('https://abc.download.real-debrid.com/d/x'), isTrue);
      expect(Hosts.debrid('https://example.com/real-debrid.com'), isFalse);
    });
  });

  group('the player\'s store', () {
    test('sized for the device: generous on a computer, little on a 1 GB box', () {
      expect(Engine.storeFor(android: false, tv: false, low: false), (512, 128));
      expect(Engine.storeFor(android: true, tv: false, low: false), (96, 24));
      expect(Engine.storeFor(android: true, tv: true, low: false), (64, 16));
      expect(Engine.storeFor(android: true, tv: true, low: true), (24, 8));
    });

    test('one store, not two: on disk only for a direct copy that fits', () {
      const gb = 1024 * 1024 * 1024;
      expect(Engine.storeOnDisk(lane: true, live: false, bytes: gb ~/ 4), isFalse);
      expect(Engine.storeOnDisk(lane: false, live: true, bytes: gb ~/ 4), isFalse);
      expect(Engine.storeOnDisk(lane: false, live: false, bytes: null), isFalse);
      expect(Engine.storeOnDisk(lane: false, live: false, bytes: gb ~/ 4), isTrue);
      expect(Engine.storeOnDisk(lane: false, live: false, bytes: 40 * gb), isFalse);
    });
  });
}
