// The fast lane against hosts that fail in the ways real ones do: a segment refused (an expired
// token), a picture stepped to whose segments are refused, a 403 in the middle of a film, a host
// slow to send its first byte, and DASH tracks kept as one file with no index. Nothing here
// reaches the internet.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/fast_lane.dart';
import 'package:watcher/player/probe.dart';
import 'package:watcher/player/tester.dart';
import 'package:watcher/player/streams.dart';

import 'fake_hosts.dart';

const _mb = 1024 * 1024;

List<String> addresses(String list) => [
  for (final l in list.split('\n'))
    if (l.trim().isNotEmpty && !l.startsWith('#')) l.trim(),
];

Future<String> textOf(String url) async => String.fromCharCodes(await readAll(url));

// The status the lane answers [url] with (from byte [from], when given), its body read through.
Future<int> statusOf(String url, {int? from}) async {
  final http = HttpClient();
  try {
    final request = await http.getUrl(Uri.parse(url));
    if (from != null) request.headers.set('range', 'bytes=$from-');
    final response = await request.close();
    await response.drain<void>().catchError((Object _) {});
    return response.statusCode;
  } finally {
    http.close(force: true);
  }
}

const _tooMany =
    '{"success":false,"value":"max_concurrent_downloads",'
    '"message":"You have too many downloads running at once from this address."}';
const _captcha =
    '{"success":false,"value":"file_rate_limited_captcha_required",'
    '"message":"This file is downloaded a lot, complete a captcha to continue."}';

void main() {
  tearDown(() {
    FastLane.shared.release();
    FastLane.forgetHosts();
  });

  group('HLS', () {
    test('warmed on a title page: a few seconds from where it resumes, taken up at Play', () async {
      final host = await StreamHost.start(segments: 40);
      addTearDown(host.close);
      final received = FastLane.shared.received;
      final ready = await FastLane.shared.warmHls(
        host.url,
        const {},
        hint: const StreamHint(start: Duration(seconds: 80)),
      );
      expect(ready, isTrue);
      await Future<void>.delayed(const Duration(seconds: 2));
      final fetched = host.asked.where((p) => p.startsWith('/v3/s')).toSet();
      // Where it resumes (segment 20), a few seconds on, and the opening two the player reads
      // first; nothing far ahead.
      expect(fetched, contains('/v3/s20.ts'));
      expect(fetched, isNot(contains('/v3/s30.ts')));
      expect(fetched.length, lessThanOrEqualTo(8));
      // Not counted towards how fast a film arrives.
      expect(FastLane.shared.received, received);
      // Play opens it: the same film, its lists not asked for again.
      final lists = host.listsRead;
      final lane = await FastLane.shared.wrapHls(host.url, const {});
      FastLane.shared.keepOnly(lane);
      expect(FastLane.shared.films, 1);
      final list = addresses(await textOf(addresses(await textOf(lane)).single));
      expect(await readAll(list[20]), host.segment('v3', 20));
      expect(host.listsRead, lists);
      expect(host.asked.where((p) => p == '/main.m3u8'), hasLength(1));
    }, timeout: const Timeout(Duration(seconds: 40)));

    test('one warmed that Play didn’t take is let go', () async {
      final host = await StreamHost.start(segments: 20);
      addTearDown(host.close);
      expect(await FastLane.shared.warmHls(host.url, const {}), isTrue);
      expect(FastLane.shared.films, 1);
      FastLane.shared.unwarm(host.url);
      expect(FastLane.shared.films, 0);
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('a main list read a moment ago is handed over, not asked for again', () async {
      final host = await StreamHost.start(segments: 20);
      addTearDown(host.close);
      final copy = Stream({'url': host.url, 'kind': 'hls'});
      final v = await quickRead(copy);
      expect(v.alive, isTrue);
      expect(host.asked.where((p) => p == '/main.m3u8'), hasLength(1));
      final lane = await FastLane.shared.wrapHls(host.url, const {}, list: takeList(host.url));
      expect(lane, isNot(host.url));
      expect(host.asked.where((p) => p == '/main.m3u8'), hasLength(1));
      // Used once: the next open asks.
      expect(takeList(host.url), isNull);
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('a signed segment address that expires is renewed from the list, once', () async {
      final host = await StreamHost.start(segments: 40)
        ..token = 1;
      addTearDown(host.close);
      final lane = await FastLane.shared.wrapHls(host.url, const {});
      FastLane.shared.keepOnly(lane);
      final list = addresses(await textOf(addresses(await textOf(lane)).single));
      expect(await readAll(list[0]), host.segment('v3', 0));
      final read = host.listsRead;
      // The signature expires: every address the lane has is refused, the list names new ones.
      host.token = 2;
      for (final i in [12, 13]) {
        expect(await statusOf(list[i]), 200, reason: 'segment $i');
        expect(await readAll(list[i]), host.segment('v3', i));
      }
      // The picture's list was read again a few times at most, not once a segment.
      expect(host.listsRead - read, inInclusiveRange(1, 3));
      // An address refused even fresh is the player's to hear.
      host.refuse = (path) => path == '/v3/s38.ts';
      expect(await statusOf(list[38]), 403);
    }, timeout: const Timeout(Duration(seconds: 40)));

    test('a refused segment isn’t asked again until the player asks, then backs off', () async {
      final host = await StreamHost.start(segments: 20)
        ..refuse = (path) => path == '/v3/s3.ts';
      addTearDown(host.close);
      final lane = await FastLane.shared.wrapHls(host.url, const {});
      FastLane.shared.keepOnly(lane);
      final list = addresses(await textOf(addresses(await textOf(lane)).single));
      int asks() => host.asked.where((p) => p == '/v3/s3.ts').length;
      expect(await readAll(list[0]), host.segment('v3', 0));
      // Fetched ahead once, refused, and left: not asked again and again.
      await Future<void>.delayed(const Duration(seconds: 3));
      expect(asks(), 1);
      // The player asking hears the refusal; asking again at once doesn't reach the host.
      expect(await statusOf(list[3]), 403);
      expect(await statusOf(list[3]), 403);
      expect(asks(), lessThanOrEqualTo(2));
      final now = asks();
      await Future<void>.delayed(const Duration(seconds: 5));
      expect(asks(), now, reason: 'nothing fetched it ahead meanwhile');
      // A while later the player's ask is put to the host again.
      expect(await statusOf(list[3]), 403);
      expect(asks(), now + 1);
      // The segments around it came as usual.
      expect(await readAll(list[4]), host.segment('v3', 4));
    }, timeout: const Timeout(Duration(seconds: 40)));

    test('a picture stepped to whose segments are refused: the picture offered instead', () async {
      final host = await StreamHost.start(seconds: 2, segments: 60)
        ..refuse = (path) => path.startsWith('/v3/s');
      addTearDown(host.close);
      final lane = await FastLane.shared.wrapHls(
        host.url,
        const {},
        hint: const StreamHint(bitsPerSecond: 1000000),
      );
      FastLane.shared.keepOnly(lane);
      final list = addresses(await textOf(addresses(await textOf(lane)).single));
      expect(await readAll(list[0]), host.segment('v0', 0));
      // The lane steps up to the sharpest, whose segments the host refuses.
      await Future<void>.delayed(const Duration(seconds: 10));
      expect(FastLane.shared.pictures.single.$2, 9000000);
      // Past what was fetched before the step: the player still gets each segment, from a
      // picture the host gives, and the refused one isn't stepped to again.
      for (final i in [44, 45, 46]) {
        expect(await statusOf(list[i]), 200, reason: 'segment $i');
        final got = await readAll(list[i]);
        final from = [for (var v = 0; v < 3; v++) host.segment('v$v', i)];
        expect(from.any((s) => '$s' == '$got'), isTrue, reason: 'segment $i');
      }
      expect(host.asked.where((p) => p.startsWith('/v3/s')), isNotEmpty);
      expect(FastLane.shared.pictures.single.$2, isNot(9000000));
    }, timeout: const Timeout(Duration(seconds: 40)));
  });

  group('what the lane learns of hosts, kept on this device', () {
    late Directory dir;
    final folder = FastLane.diskFolder;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('lane-memory');
      FastLane.diskFolder = () async => dir;
      FastLane.forgetHosts();
      forgetLandings();
    });
    tearDown(() async {
      FastLane.diskFolder = folder;
      FastLane.forgetHosts();
      forgetLandings();
      FastLane.shared.release();
      // The store's files close a moment after their films.
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await dir.delete(recursive: true).catchError((Object _) => dir);
    });

    Map<String, Object?> kept() =>
        jsonDecode(File('${dir.path}/hosts.json').readAsStringSync()) as Map<String, Object?>;

    test('is written for the network it was learned on, and taken up after a restart', () async {
      final host = await FakeHost.start(length: 64 * _mb, perConnection: 2 * _mb);
      addTearDown(host.close);
      await FastLane.setNetwork('home');
      final address = await FastLane.shared.wrap(host.url(), const {});
      FastLane.shared.keepOnly(address);
      await readSome(address, 0, 24 * _mb);
      final learned = FastLane.shared.playing!.connections;
      // A host that caps each connection: more were worth having.
      expect(learned, greaterThan(FastLane.atOnce));
      noteLanding(Uri.parse('https://resolver.example/a'), Uri.parse('https://x.rdeb.io/d'));
      FastLane.shared.release();
      await FastLane.saveHosts();
      final origin = 'http://127.0.0.1:${host.server.port}';
      final networks = kept()['networks']! as Map;
      expect(((networks['home'] as Map)[origin] as Map)['a'], learned);
      // A restart: nothing in memory, then the network is named and the memory taken up.
      FastLane.forgetHosts();
      forgetLandings();
      await FastLane.setNetwork('home');
      final again = await FastLane.shared.wrap(host.url(), const {});
      expect(FastLane.shared.films, 1);
      FastLane.shared.keepOnly(again);
      expect(FastLane.shared.playing!.connections, learned);
      expect(accountOf(Uri.parse('https://resolver.example/b')), 'realdebrid');
      FastLane.shared.release();
      // Another network starts afresh.
      FastLane.forgetHosts();
      await FastLane.setNetwork('cafe');
      final elsewhere = await FastLane.shared.wrap(host.url(), const {});
      FastLane.shared.keepOnly(elsewhere);
      expect(FastLane.shared.playing!.connections, FastLane.atOnce);
    }, timeout: const Timeout(Duration(seconds: 60)));

    test('the landings read alone first don\'t make a write drop other networks', () async {
      int ago(int days) => DateTime.now().subtract(Duration(days: days)).millisecondsSinceEpoch;
      File('${dir.path}/hosts.json').writeAsStringSync(
        jsonEncode({
          'networks': {
            'home': {
              'https://a.example': {'a': 5, 'at': ago(1)},
            },
            'cafe': {
              'https://b.example': {'a': 6, 'at': ago(1)},
            },
          },
          'landings': <String, Object?>{},
        }),
      );
      // As on the player's thread when the lane has no thread of its own: the landings first.
      await FastLane.loadLandings();
      await FastLane.setNetwork('home');
      await FastLane.saveHosts();
      final networks = kept()['networks']! as Map;
      expect(networks.keys, containsAll(['home', 'cafe']));
      expect(((networks['cafe'] as Map)['https://b.example'] as Map)['a'], 6);
    });

    test('nothing older than a week is taken up', () async {
      final host = await FakeHost.start(length: 64 * _mb);
      addTearDown(host.close);
      final origin = 'http://127.0.0.1:${host.server.port}';
      int ago(int days) => DateTime.now().subtract(Duration(days: days)).millisecondsSinceEpoch;
      File('${dir.path}/hosts.json').writeAsStringSync(
        jsonEncode({
          'networks': {
            'old': {
              origin: {'a': 7, 'at': ago(8)},
            },
            'new': {
              origin: {'a': 7, 'at': ago(2)},
            },
          },
          'landings': {
            'https://gone.example:443': ['realdebrid', ago(9)],
          },
        }),
      );
      await FastLane.setNetwork('old');
      FastLane.shared.keepOnly(await FastLane.shared.wrap(host.url(), const {}));
      expect(FastLane.shared.playing!.connections, FastLane.atOnce);
      expect(accountOf(Uri.parse('https://gone.example/x')), isNull);
      FastLane.shared.release();
      await FastLane.setNetwork('new');
      FastLane.shared.keepOnly(await FastLane.shared.wrap(host.url(), const {}));
      expect(FastLane.shared.playing!.connections, 7);
    }, timeout: const Timeout(Duration(seconds: 30)));
  });

  group('the store on this device', () {
    final free = FastLane.freeSpace;
    tearDown(() {
      FastLane.freeSpace = free;
      FastLane.breakStore = false;
      FastLane.storeShrunk = false;
    });

    test('the room left on this disk can be told', () async {
      expect(await free(Directory.systemTemp), greaterThan(0));
    });

    test('takes no more than half the room left past what\'s kept spare', () async {
      // Room for 10 parts.
      FastLane.freeSpace = (_) async => FastLane.spare + 2 * 10 * FastLane.part;
      final host = await FakeHost.start(length: 160 * _mb);
      addTearDown(host.close);
      final address = await FastLane.shared.wrap(host.url(), const {});
      FastLane.shared.keepOnly(address);
      final (_, got) = await readSome(address, 0, 120 * _mb);
      expect(got, filmBytes(0, 120 * _mb));
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(FastLane.shared.onDisk.single, inInclusiveRange(1, 10));
      FastLane.shared.release();
      // Room for too few to be worth it: none kept.
      FastLane.freeSpace = (_) async => FastLane.spare + 2 * 5 * FastLane.part;
      final small = await FastLane.shared.wrap(host.url(), const {});
      FastLane.shared.keepOnly(small);
      await readSome(small, 0, 40 * _mb);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(FastLane.shared.onDisk.single, 0);
    }, timeout: const Timeout(Duration(seconds: 60)));

    test('a write that fails shrinks the store, and the ones after it', () async {
      FastLane.breakStore = true;
      final host = await FakeHost.start(length: 64 * _mb);
      addTearDown(host.close);
      final address = await FastLane.shared.wrap(host.url(), const {});
      FastLane.shared.keepOnly(address);
      final (_, got) = await readSome(address, 0, 40 * _mb);
      // The film still plays, from memory and the host.
      expect(got, filmBytes(0, 40 * _mb));
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(FastLane.storeShrunk, isTrue);
      expect(FastLane.shared.onDisk.single, 0);
    }, timeout: const Timeout(Duration(seconds: 60)));
  });

  test('DASH lengths written with years and months are read', () {
    expect(isoSecondsOf('PT16S'), 16);
    expect(isoSecondsOf('P0Y0M0DT1H2M3.5S'), 3723.5);
    expect(isoSecondsOf('P0Y0M1DT0H0M1S'), 86401);
    expect(isoSecondsOf('PT1H'), 3600);
    expect(isoSecondsOf('P1W'), 7 * 86400);
    expect(isoSecondsOf('1H'), isNull);
    expect(isoSecondsOf(null), isNull);
  });

  test('an HLS stream whose list trickles plays directly after a while', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    // The list's first line, then nothing.
    server.listen((r) async {
      r.response.write('#EXTM3U\n');
      await r.response.flush();
    });
    final deadline = FastLane.hlsDeadline;
    FastLane.hlsDeadline = const Duration(seconds: 1);
    addTearDown(() => FastLane.hlsDeadline = deadline);
    final url = 'http://127.0.0.1:${server.port}/main.m3u8';
    final clock = Stopwatch()..start();
    expect(await FastLane.shared.wrapHls(url, const {}), url);
    expect(clock.elapsed, lessThan(const Duration(seconds: 4)));
  }, timeout: const Timeout(Duration(seconds: 30)));

  group('DASH', () {
    late StreamHost host;
    setUp(() async {
      host = await StreamHost.start()
        ..addDash();
    });
    tearDown(() => host.close());

    test('a list whose lengths say years and months still plays through the lane', () async {
      // Segments counted from each Period's length: one not read would have none.
      final periods = host.dash['periods.mpd']! as String;
      host.dash['ym.mpd'] = periods
          .replaceFirst('duration="PT8S"', 'duration="P0Y0M0DT0H0M8S"')
          .replaceFirst('duration="PT12S"', 'duration="P0Y0M0DT0H0M12.000S"')
          .replaceFirst(
            'mediaPresentationDuration="PT20S"',
            'mediaPresentationDuration="P0Y0M0DT20S"',
          );
      final lane = await FastLane.shared.wrapHls(host.mpd('ym'), const {});
      expect(lane, isNot(host.mpd('ym')));
      final pictures = addresses(await textOf(lane));
      expect(addresses(await textOf(pictures.first)), hasLength(5));
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('a track kept as one file with no index plays directly', () async {
      // As the player reads it, not as one segment the size of the film held in memory.
      host.dash['whole.mpd'] = '''<?xml version="1.0"?>
<MPD xmlns="urn:mpeg:dash:schema:mpd:2011" type="static" mediaPresentationDuration="PT16S">
  <Period>
    <AdaptationSet mimeType="video/mp4">
      <Representation id="w" bandwidth="60000" height="480"><BaseURL>single/film.mp4</BaseURL></Representation>
    </AdaptationSet>
  </Period>
</MPD>''';
      expect(await FastLane.shared.wrapHls(host.mpd('whole'), const {}), host.mpd('whole'));
      expect(FastLane.shared.films, 0);
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('one whose index doesn’t read plays directly', () async {
      final single = host.dash['single.mpd']! as String;
      host.dash['broken.mpd'] = single.replaceFirst('single/film.mp4', 'single/broken.mp4');
      host.dash['single/broken.mp4'] = Uint8List(4000);
      expect(await FastLane.shared.wrapHls(host.mpd('broken'), const {}), host.mpd('broken'));
      expect(FastLane.shared.films, 0);
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('beside pictures in segments, a picture kept whole is left out', () async {
      final template = host.dash['template.mpd']! as String;
      host.dash['mixed.mpd'] = template.replaceFirst(
        '</AdaptationSet>',
        '</AdaptationSet>\n<AdaptationSet contentType="video" mimeType="video/mp4">'
            '<Representation id="w" bandwidth="9000000" width="3840" height="2160">'
            '<BaseURL>single/film.mp4</BaseURL></Representation></AdaptationSet>',
      );
      final lane = await FastLane.shared.wrapHls(host.mpd('mixed'), const {});
      expect(lane, isNot(host.mpd('mixed')));
      final main = await textOf(lane);
      expect(main, contains('RESOLUTION=1920x1080'));
      expect(main, isNot(contains('3840x2160')));
    }, timeout: const Timeout(Duration(seconds: 30)));
  });

  group('web files', () {
    test('a 403 from the host’s own address fails the film at once, with no retries', () async {
      final host = await FakeHost.start(length: 96 * _mb);
      addTearDown(host.close);
      final opened = await FastLane.shared.open(host.url(), const {});
      FastLane.shared.keepOnly(opened.address);
      await readSome(opened.address, 0, 8 * _mb);
      // The link expires: every range from now on is refused.
      host.forbidNext = 1 << 30;
      final clock = Stopwatch()..start();
      try {
        await readSome(opened.address, 60 * _mb, 8 * _mb);
      } on Object {
        // The connection ends: the part can't be had.
      }
      expect(clock.elapsed, lessThan(const Duration(seconds: 5)));
      // Asked again, the player hears the host's own answer at once, and the host isn't asked.
      // On a busy machine the refusal can land a moment after the read above ends: within a
      // second, then.
      final settle = Stopwatch()..start();
      var first = await statusOf(opened.address, from: 70 * _mb);
      while (first != 403 && settle.elapsed < const Duration(seconds: 1)) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        first = await statusOf(opened.address, from: 70 * _mb);
      }
      expect(first, 403);
      final asked = host.forbidden;
      expect(await statusOf(opened.address, from: 80 * _mb), 403);
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(host.forbidden, asked, reason: 'nothing asked of the host after its final word');
      // Each part under way heard it once, not four times each.
      expect(host.forbidden, lessThan(16));
      // What was here already still plays.
      final (_, start) = await readSome(opened.address, 0, _mb);
      expect(start, filmBytes(0, _mb));
      // Opened again (with a fresh link, as the player asks the add-ons for), it's a new copy.
      host.forbidNext = 0;
      final again = await FastLane.shared.open(host.url(), const {});
      expect(again.address, isNot(opened.address));
      final (_, got) = await readSome(again.address, 60 * _mb, _mb);
      expect(got, filmBytes(60 * _mb, 61 * _mb));
    }, timeout: const Timeout(Duration(seconds: 40)));

    // pixeldrain: a total for the address, shared by every connection, and a 403 that says
    // max_concurrent_downloads past a few at once (here two, one of them another download's).
    test('a host that holds the total and refuses more with pixeldrain\'s 403: the copy stays, '
        'and the first picture\'s bytes come first', () async {
      const total = 96 * _mb, cues = 90 * _mb + 4321;
      final mkv = Uint8List(total)..setAll(0, mkvStart(cues));
      final host =
          await FakeHost.start(
              bytes: mkv,
              perHost: 4 * _mb,
              firstByte: const Duration(milliseconds: 150),
              type: 'video/x-matroska',
              limit: 2,
            )
            ..limitStatus = 403
            ..limitBody = _tooMany;
      addTearDown(host.close);
      // Another download from this address holds one of the two.
      host.open = 1;
      final clock = Stopwatch()..start();
      final opened = await FastLane.shared.open(host.url('film.mkv'), const {}, resume: 0.5);
      expect(opened.heard!.parts, isTrue);
      expect(opened.address, isNot(host.url('film.mkv')));
      FastLane.shared.keepOnly(opened.address);
      // The player: its header, its index, then where it resumes.
      final (_, head) = await readSome(opened.address, 0, 256 * 1024);
      expect(head, Uint8List.sublistView(mkv, 0, 256 * 1024));
      final (_, index) = await readSome(opened.address, cues, 256 * 1024);
      expect(index, Uint8List.sublistView(mkv, cues, cues + 256 * 1024));
      final middle = total ~/ 2;
      final (_, there) = await readSome(opened.address, middle, 2 * _mb);
      expect(there, Uint8List.sublistView(mkv, middle, middle + 2 * _mb));
      final took = clock.elapsed;
      FastLane.shared.pictured(opened.address);
      // At 4 MB a second in all: the header's 1 MB, the index's and the resumed part's 4 MB,
      // with a wait for a first byte each, came in well under what the five parts asked for at
      // once used to take.
      expect(took, lessThan(const Duration(seconds: 4)), reason: '${host.starts}');
      // In that order, and nothing else while the player waited.
      final at = middle ~/ FastLane.part * FastLane.part;
      expect(host.starts.take(3), [0, cues, at]);
      expect(host.starts.where((s) => s != 0 && s != cues && s != at), isEmpty);
      // Refused once or twice as too many, the copy is still good: what wasn't fetched yet comes.
      expect(host.refused, greaterThanOrEqualTo(1));
      host.open = 0;
      expect(await statusOf(opened.address, from: 60 * _mb), 206);
      final (_, later) = await readSome(opened.address, 60 * _mb, 256 * 1024);
      expect(later, Uint8List.sublistView(mkv, 60 * _mb, 60 * _mb + 256 * 1024));
    }, timeout: const Timeout(Duration(seconds: 40)));

    test('a first request refused as too many at once is asked again', () async {
      final host = await FakeHost.start(length: 64 * _mb, limit: 2)
        ..limitStatus = 403
        ..limitBody = _tooMany;
      addTearDown(host.close);
      // Two other downloads from this address, for a second and a bit.
      host.open = 2;
      Timer(const Duration(milliseconds: 1200), () => host.open = 0);
      final opened = await FastLane.shared.open(host.url(), const {});
      expect(host.refused, greaterThanOrEqualTo(1));
      expect(opened.heard!.parts, isTrue);
      expect(opened.heard!.busy, isFalse);
      FastLane.shared.keepOnly(opened.address);
      final (_, got) = await readSome(opened.address, 0, _mb);
      expect(got, filmBytes(0, _mb));
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('a captcha or a limit reached fails the copy at once, saying so', () async {
      final host = await FakeHost.start(length: 64 * _mb, redirect: true)
        ..forbidNext = 1 << 30
        ..forbidBody = _captcha;
      addTearDown(host.close);
      final opened = await FastLane.shared.open(host.url(), const {});
      // Played directly, and the player hears it's used up: on to the next copy, not asking
      // the add-ons for a fresh link.
      expect(opened.address, host.url());
      expect(opened.heard!.status, 403);
      expect(opened.heard!.usedUp, isTrue);
      expect(opened.heard!.gone, isTrue);
      expect((await askHost(Uri.parse(host.url()), const {})).usedUp, isTrue);
      expect((await FastLane.shared.check(host.url(), const {})).heard.usedUp, isTrue);
      // A plain 403 isn't.
      host.forbidBody = null;
      final plain = await askHost(Uri.parse(host.url()), const {});
      expect(plain.status, 403);
      expect(plain.usedUp, isFalse);
      expect(plain.refusal, isNull);
      // Mid-film, from the address the host sent it on to: final there too, without going back
      // to the host's own for a fresh one.
      host.forbidNext = 0;
      final film = await FastLane.shared.open(host.url('b.mp4'), const {});
      FastLane.shared.keepOnly(film.address);
      await readSome(film.address, 0, 4 * _mb);
      final redirects = host.redirects;
      host
        ..forbidNext = 1 << 30
        ..forbidBody = _captcha;
      final clock = Stopwatch()..start();
      try {
        await readSome(film.address, 40 * _mb, _mb);
      } on Object {
        // The connection ends: the part can't be had.
      }
      expect(clock.elapsed, lessThan(const Duration(seconds: 5)));
      var status = await statusOf(film.address, from: 50 * _mb);
      final settle = Stopwatch()..start();
      while (status != 403 && settle.elapsed < const Duration(seconds: 1)) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        status = await statusOf(film.address, from: 50 * _mb);
      }
      expect(status, 403);
      expect(host.redirects, redirects);
    }, timeout: const Timeout(Duration(seconds: 40)));

    test('what a 403\'s body says is read', () {
      String pixeldrain(String value) => '{"success":false,"value":"$value","message":"x"}';
      expect(refusalIn(pixeldrain('max_concurrent_downloads')), Refusal.tooMany);
      for (final value in [
        'ip_download_limited_captcha_required',
        'file_rate_limited_captcha_required',
        'hotlink_detected',
        'transfer_limit_exceeded',
        'download_limit_exceeded',
      ]) {
        expect(refusalIn(pixeldrain(value)), Refusal.usedUp, reason: value);
      }
      expect(
        refusalIn('{"error":{"errors":[{"reason":"downloadQuotaExceeded"}],"code":403}}'),
        Refusal.usedUp,
      );
      expect(
        refusalIn('<html>Too many users have viewed or downloaded this file</html>'),
        Refusal.usedUp,
      );
      expect(refusalIn('Forbidden'), isNull);
      expect(refusalIn(''), isNull);
      expect(const HostAnswer(status: 403, refusal: Refusal.tooMany).busy, isTrue);
      expect(const HostAnswer(status: 403, refusal: Refusal.tooMany).gone, isFalse);
      expect(const HostAnswer(status: 403).gone, isFalse);
    });

    test('a 404 on a copy opened with a size known already fails it at once', () async {
      final host = await FakeHost.start(length: 32 * _mb);
      addTearDown(host.close);
      host.forbidNext = 1 << 30;
      final address = await FastLane.shared.wrap(
        host.url(),
        const {},
        known: (total: 32 * _mb, type: 'video/mp4'),
      );
      FastLane.shared.keepOnly(address);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(await statusOf(address, from: 0), 403);
      // The start, the part after it: each asked once.
      expect(host.forbidden, lessThanOrEqualTo(4));
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('a host that says how long to wait is waited for that long', () async {
      FastLane.loadAhead = false;
      addTearDown(() => FastLane.loadAhead = true);
      final host = await FakeHost.start(length: 96 * _mb);
      addTearDown(host.close);
      final opened = await FastLane.shared.open(host.url(), const {});
      FastLane.shared.keepOnly(opened.address);
      await readSome(opened.address, 0, 4 * _mb);
      // Everything near the start is here; then the host is busy for 2 s.
      await Future<void>.delayed(const Duration(seconds: 2));
      host
        ..tooManyNext = 1
        ..retryAfter = 2;
      final clock = Stopwatch()..start();
      final (_, got) = await readSome(opened.address, 80 * _mb, _mb);
      expect(got, filmBytes(80 * _mb, 81 * _mb));
      expect(host.refused, 1);
      expect(clock.elapsed, greaterThanOrEqualTo(const Duration(milliseconds: 1800)));
      expect(clock.elapsed, lessThan(const Duration(seconds: 10)));
    }, timeout: const Timeout(Duration(seconds: 40)));

    test('Retry-After is read as seconds or a date', () {
      expect(retryAfterOf('2'), const Duration(seconds: 2));
      expect(retryAfterOf(' 30 '), const Duration(seconds: 30));
      final later = HttpDate.format(DateTime.now().toUtc().add(const Duration(seconds: 90)));
      expect(retryAfterOf(later)!.inSeconds, inInclusiveRange(85, 90));
      expect(retryAfterOf(HttpDate.format(DateTime.utc(2000))), Duration.zero);
      expect(retryAfterOf('soon'), isNull);
      expect(retryAfterOf(null), isNull);
    });

    test('a player closing lets go of its own film, not a copy warmed for the next', () async {
      final a = await FakeHost.start(length: 32 * _mb);
      final b = await FakeHost.start(length: 32 * _mb);
      addTearDown(a.close);
      addTearDown(b.close);
      final first = await FastLane.shared.wrap(a.url(), const {});
      FastLane.shared.keepOnly(first);
      await readSome(first, 0, _mb);
      // The next episode warmed while the first plays.
      expect(
        await FastLane.shared.warm(b.url(), const {}, fraction: 0, bytesPerSecond: _mb),
        isTrue,
      );
      expect(FastLane.shared.films, 2);
      FastLane.shared.release([first]);
      expect(FastLane.shared.films, 1);
      // The next player opens the warmed copy, already here.
      int fromStart() => b.starts.where((at) => at == 0).length;
      final asked = fromStart();
      final next = await FastLane.shared.wrap(b.url(), const {});
      FastLane.shared.keepOnly(next);
      final (_, got) = await readSome(next, 0, _mb);
      expect(got, filmBytes(0, _mb));
      expect(fromStart(), asked, reason: 'its start was here already');
      // A player that opened the same film again before the one before it closed keeps it.
      final again = await FastLane.shared.wrap(b.url(), const {});
      expect(again, next);
      FastLane.shared.release([next]);
      expect(FastLane.shared.films, 1);
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('a part isn’t asked again while the host is still finding it', () async {
      // A host that takes 5 s to send its first byte, as some take to find a place far into a
      // film: asking again after 3 s would only start that wait over.
      final host = await FakeHost.start(length: 32 * _mb, firstByte: const Duration(seconds: 5));
      addTearDown(host.close);
      final address = await FastLane.shared.wrap(
        host.url(),
        const {},
        known: (total: 32 * _mb, type: 'video/mp4'),
      );
      FastLane.shared.keepOnly(address);
      final (took, got) = await readSome(address, 0, 64 * 1024);
      expect(got, filmBytes(0, 64 * 1024));
      expect(took, greaterThan(const Duration(seconds: 4)));
      expect(host.starts.where((s) => s == 0), hasLength(1));
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('a copy fetched ahead for a switch doesn’t count towards the speed', () async {
      final host = await FakeHost.start(length: 64 * _mb);
      addTearDown(host.close);
      final received = FastLane.shared.received;
      expect(
        await FastLane.shared.warm(host.url(), const {}, fraction: 0.5, bytesPerSecond: _mb),
        isTrue,
      );
      expect(FastLane.shared.received, received);
    }, timeout: const Timeout(Duration(seconds: 30)));
  });

  test('a debrid service’s hosts count as one account', () {
    String? of(String url) => debridAccount(Uri.parse(url));
    expect(of('https://abc12.download.real-debrid.com/d/x/film.mkv'), 'realdebrid');
    expect(of('https://xyz.rdeb.io/d/x/film.mkv'), 'realdebrid');
    expect(of('https://store-1.tb-cdn.io/x'), 'torbox');
    expect(of('https://cdn.torbox.app/x'), 'torbox');
    expect(of('https://example.com/film.mkv'), isNull);
    expect(debridHost(Uri.parse('https://xyz.rdeb.io/d/x')), isTrue);
  });
}
