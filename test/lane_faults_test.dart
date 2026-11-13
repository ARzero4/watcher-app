// The fast lane against hosts that fail in the ways real ones do: a segment refused (an expired
// token), a picture stepped to whose segments are refused, a 403 in the middle of a film, a host
// slow to send its first byte, and DASH tracks kept as one file with no index. Nothing here
// reaches the internet.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/fast_lane.dart';

import 'fake_hosts.dart';

const _mb = 1024 * 1024;

List<String> addresses(String list) => [
  for (final l in list.split('\n'))
    if (l.trim().isNotEmpty && !l.startsWith('#')) l.trim(),
];

Future<String> textOf(String url) async => String.fromCharCodes(await readAll(url));

// The status the lane answers [url] with, its body read through.
Future<int> statusOf(String url) async {
  final http = HttpClient();
  try {
    final response = await (await http.getUrl(Uri.parse(url))).close();
    await response.drain<void>();
    return response.statusCode;
  } finally {
    http.close(force: true);
  }
}

void main() {
  tearDown(() {
    FastLane.shared.release();
    FastLane.forgetHosts();
  });

  group('HLS', () {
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

  group('DASH', () {
    late StreamHost host;
    setUp(() async {
      host = await StreamHost.start()
        ..addDash();
    });
    tearDown(() => host.close());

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
    test('a 403 isn’t taken as too many connections', () async {
      final host = await FakeHost.start(length: 96 * _mb);
      addTearDown(host.close);
      final opened = await FastLane.shared.open(host.url(), const {});
      FastLane.shared.keepOnly(opened.address);
      await readSome(opened.address, 0, 8 * _mb);
      final before = FastLane.shared.playing!.connections;
      host.forbidNext = 4;
      await readSome(opened.address, 40 * _mb, 8 * _mb);
      expect(host.forbidden, greaterThan(0));
      expect(FastLane.shared.playing!.connections, greaterThanOrEqualTo(before));
    }, timeout: const Timeout(Duration(seconds: 40)));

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
      final received = FastLane.shared.received, used = FastLane.shared.used;
      expect(
        await FastLane.shared.warm(host.url(), const {}, fraction: 0.5, bytesPerSecond: _mb),
        isTrue,
      );
      expect(FastLane.shared.received, received);
      expect(FastLane.shared.used, greaterThan(used + 4 * _mb));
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
