// HLS through the fast lane, against a host on this device: the lane's own lists point back to
// it, segments arrive several at once and a few ahead, and keys, byte ranges, breaks, other
// sound tracks, live lists, the host's headers and cookies all work as they did directly.
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pointycastle/export.dart';
import 'package:watcher/player/fast_lane.dart';
import 'package:watcher/player/lane_worker.dart';

import 'fake_hosts.dart';

const segment = 512 * 1024;
const count = 32;

// A host for one HLS stream. It wants the Referer it was given and the cookie it hands out with
// the main list, and sends each connection at [perConnection] bytes a second.
class HlsHost {
  HlsHost._(this.server);

  static Future<HlsHost> start({
    int perConnection = 4 * 1024 * 1024,
    String key = 'AES-128',
  }) async {
    final server = await HttpServer.bind('127.0.0.1', 0);
    final host = HlsHost._(server)
      ..perConnection = perConnection
      ..method = key;
    server.listen(host._answer);
    return host;
  }

  final HttpServer server;
  int perConnection = 0;
  String method = 'AES-128';
  int open = 0, most = 0, live = 0;
  final asked = <String>[];
  static final keyBytes = Uint8List.fromList(List.generate(16, (i) => i * 7));
  static final _segments = <String, Uint8List>{};
  static final _locked = <String, Uint8List>{};

  // AES-128 in CBC with PKCS#7 padding, from the IV the list gives (0x0123).
  static Uint8List locked(String path, Uint8List clear) => _locked[path] ??= () {
    final iv = Uint8List(16)
      ..[14] = 0x01
      ..[15] = 0x23;
    final cipher = PaddedBlockCipherImpl(PKCS7Padding(), CBCBlockCipher(AESEngine()))
      ..init(true, PaddedBlockCipherParameters(ParametersWithIV(KeyParameter(keyBytes), iv), null));
    return cipher.process(clear);
  }();

  String get url => 'http://127.0.0.1:${server.port}/main.m3u8';
  String get liveUrl => 'http://127.0.0.1:${server.port}/live.m3u8';

  Future<void> close() => server.close(force: true);

  // A segment's bytes, different for each.
  static Uint8List seg(String name) => _segments.putIfAbsent(name, () {
    final seed = name.codeUnits.fold(7, (n, c) => n * 31 + c) & 0xff;
    return Uint8List.fromList([for (var i = 0; i < segment; i++) (i * 13 + seed) % 251]);
  });

  // One file the low picture's segments are byte ranges of.
  static final low = Uint8List.fromList(List.generate(201000, (i) => (i * 11 + 3) % 253));

  static String main(String method) => '''
#EXTM3U
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",LANGUAGE="hi",NAME="Hindi",DEFAULT=YES,URI="audio/hin.m3u8"
#EXT-X-STREAM-INF:BANDWIDTH=5000000,AUDIO="aud"
hi/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=800000,AUDIO="aud"
low.m3u8
#EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=100000,URI="frames.m3u8"
''';

  String get high {
    final b = StringBuffer('#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXT-X-MEDIA-SEQUENCE:100\n');
    b.writeln('#EXT-X-KEY:METHOD=$method,URI="../key.bin",IV=0x0123');
    for (var i = 0; i < count; i++) {
      if (i == 20) b.writeln('#EXT-X-DISCONTINUITY');
      b.writeln('#EXTINF:6.0,');
      b.writeln(i == 9 ? 'seg${100 + i}.ts?token=abc' : 'seg${100 + i}.ts');
    }
    b.writeln('#EXT-X-ENDLIST');
    return '$b';
  }

  static const lowList = '''
#EXTM3U
#EXT-X-TARGETDURATION:6
#EXT-X-MAP:URI="low.mp4",BYTERANGE="1000@0"
#EXTINF:6,
#EXT-X-BYTERANGE:100000@1000
low.mp4
#EXTINF:6,
#EXT-X-BYTERANGE:100000
low.mp4
#EXT-X-ENDLIST
''';

  static const audio = '''
#EXTM3U
#EXT-X-TARGETDURATION:6
#EXTINF:6,
a0.aac
#EXTINF:6,
a1.aac
#EXT-X-ENDLIST
''';

  Future<void> _answer(HttpRequest request) async {
    final response = request.response;
    final path = request.uri.path;
    asked.add(request.uri.toString());
    open++;
    most = max(most, open);
    try {
      if (request.headers.value('referer') != 'https://watcher.test/') {
        response.statusCode = 403;
        return await response.close();
      }
      final cookie = request.cookies.where((c) => c.name == 'pass').firstOrNull?.value;
      if (path != '/main.m3u8' && path != '/live.m3u8' && cookie != 'yes') {
        response.statusCode = 401;
        return await response.close();
      }
      Future<void> text(String body) async {
        if (path == '/main.m3u8' || path == '/live.m3u8') {
          response.cookies.add(Cookie('pass', 'yes'));
        }
        response.headers.contentType = ContentType('application', 'vnd.apple.mpegurl');
        response.write(body);
        await response.close();
      }

      switch (path) {
        case '/main.m3u8':
          return await text(main(method));
        case '/hi/index.m3u8':
          return await text(high);
        case '/low.m3u8':
          return await text(lowList);
        case '/audio/hin.m3u8':
          return await text(audio);
        case '/live.m3u8':
          live++;
          return await text(
            '#EXTM3U\n#EXT-X-TARGETDURATION:2\n#EXT-X-MEDIA-SEQUENCE:$live\n'
            '#EXTINF:2,\nlive$live.ts\n#EXTINF:2,\nlive${live + 1}.ts\n',
          );
        case '/key.bin':
          response.add(keyBytes);
          return await response.close();
        case '/missing.ts':
          response.statusCode = 404;
          return await response.close();
      }
      var bytes = path == '/low.mp4' ? low : seg(path);
      // The sharpest picture's segments are locked with the key, as its list says.
      if (method == 'AES-128' && path.startsWith('/hi/')) bytes = locked(path, bytes);
      final m = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(request.headers.value('range') ?? '');
      if (m != null) {
        final from = int.parse(m[1]!);
        final to = m[2]!.isEmpty ? bytes.length - 1 : int.parse(m[2]!);
        response
          ..statusCode = 206
          ..headers.set('content-range', 'bytes $from-$to/${bytes.length}');
        bytes = Uint8List.sublistView(bytes, from, to + 1);
      }
      response.headers.contentType = ContentType('video', 'mp2t');
      response.contentLength = bytes.length;
      const chunk = 64 * 1024;
      for (var at = 0; at < bytes.length; at += chunk) {
        response.add(Uint8List.sublistView(bytes, at, min(at + chunk, bytes.length)));
        await response.flush();
        await Future<void>.delayed(Duration(microseconds: chunk * 1000000 ~/ perConnection));
      }
      await response.close();
    } on Object {
      // The reader let go.
    } finally {
      open--;
    }
  }
}

const referer = {'Referer': 'https://watcher.test/'};

Future<String> textOf(String url) async => utf8.decode(await readAll(url));

List<String> addresses(String list) => [
  for (final l in const LineSplitter().convert(list))
    if (l.isNotEmpty && !l.startsWith('#')) l,
];

String? uriIn(String list, String tag) {
  final line = const LineSplitter().convert(list).where((l) => l.startsWith(tag)).firstOrNull;
  return line == null ? null : RegExp(r'URI="([^"]*)"').firstMatch(line)?[1];
}

void main() {
  tearDown(FastLane.shared.release);

  test('an HLS stream comes through the lane, faster, with the same bytes', () async {
    final host = await HlsHost.start();
    addTearDown(host.close);
    final lane = await FastLane.shared.wrapHls(host.url, referer);
    expect(lane, startsWith('http://127.0.0.1:${FastLane.shared.port}/'));
    expect(lane, endsWith('.m3u8'));
    FastLane.shared.keepOnly(lane);

    // The main list: one picture (with nothing known, the sharpest) and its sound track, both
    // pointing to the lane; the previews' list isn't offered.
    final main = await textOf(lane);
    final lists = addresses(main);
    expect(lists, hasLength(1));
    expect(lists.single, startsWith('http://127.0.0.1:${FastLane.shared.port}/'));
    expect(main, contains('BANDWIDTH=5000000'));
    expect(uriIn(main, '#EXT-X-MEDIA:'), startsWith('http://127.0.0.1:'));
    expect(main, isNot(contains('#EXT-X-I-FRAME-STREAM-INF:')));
    expect(main, contains('LANGUAGE="hi"'));

    // The sharpest picture's list: breaks kept, segments pointing here, names kept. Its
    // segments are locked, and the lane unlocks them: no key for the player.
    final high = await textOf(lists.first);
    expect(high, contains('#EXT-X-DISCONTINUITY'));
    expect(high, contains('#EXT-X-MEDIA-SEQUENCE:100'));
    expect(high, isNot(contains('#EXT-X-KEY')));
    final segments = addresses(high);
    expect(segments, hasLength(count));
    expect(segments.first, endsWith('/seg100.ts'));
    expect(segments[9], endsWith('/seg109.ts'));

    // The local host serves prebuilt media; don't time fixture generation or encryption.
    for (var i = 0; i < count; i++) {
      final path = '/hi/seg${100 + i}.ts';
      HlsHost.locked(path, HlsHost.seg(path));
    }

    // Read one after another, as a player does.
    final clock = Stopwatch()..start();
    final got = [for (final s in segments) await readAll(s)];
    final fast = count * segment / (clock.elapsedMicroseconds / 1e6);
    for (final (i, bytes) in got.indexed) {
      expect(bytes, HlsHost.seg('/hi/seg${100 + i}.ts'), reason: 'segment $i');
    }
    expect(host.most, greaterThan(3), reason: 'segments fetched several at once');
    expect(host.most, lessThanOrEqualTo(9), reason: 'up to 8 adaptive slots and a list');
    // Every segment came from the host once, and the key once.
    expect(host.asked.where((a) => a.contains('seg1')).length, count);
    expect(host.asked.where((a) => a.contains('key.bin')).length, 1);

    // The same, directly from the host.
    clock.reset();
    final http = HttpClient();
    addTearDown(() => http.close(force: true));
    for (var i = 0; i < count; i++) {
      final request = await http.getUrl(
        Uri.parse('http://127.0.0.1:${host.server.port}/hi/seg${100 + i}.ts'),
      );
      referer.forEach(request.headers.set);
      request.cookies.add(Cookie('pass', 'yes'));
      await (await request.close()).drain<void>();
    }
    final direct = count * segment / (clock.elapsedMicroseconds / 1e6);
    // ignore: avoid_print
    print(
      'HLS capped at 32 Mbps a connection: directly ${mbps(direct)}, '
      'the lane ${mbps(fast)} with ${host.most} connections',
    );
    // On a shared build machine (CI) the test's own host and the lane share two slow processors:
    // twice as fast still shows the lane fetching several at once.
    expect(fast, greaterThan(direct * (Platform.environment['CI'] == 'true' ? 2 : 2.5)));
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('byte ranges become segments of their own, and a range of one can be asked', () async {
    final host = await HlsHost.start(perConnection: 64 * 1024 * 1024);
    addTearDown(host.close);
    // A slow connection: the softer picture.
    final lane = await FastLane.shared.wrapHls(
      host.url,
      referer,
      hint: const StreamHint(bitsPerSecond: 1000000),
    );
    final low = await textOf(addresses(await textOf(lane)).single);
    expect(low, isNot(contains('BYTERANGE')));
    final start = uriIn(low, '#EXT-X-MAP:')!;
    expect(start, endsWith('/low.mp4'));
    expect(await readAll(start), HlsHost.low.sublist(0, 1000));
    final [one, two] = addresses(low);
    expect(await readAll(one), HlsHost.low.sublist(1000, 101000));
    expect(await readAll(two), HlsHost.low.sublist(101000, 201000));
    expect(await readAll(two, range: 'bytes=500-'), HlsHost.low.sublist(101500, 201000));
    // The sound track's list too.
    final audio = await textOf(uriIn(await textOf(lane), '#EXT-X-MEDIA:')!);
    expect(await readAll(addresses(audio).last), HlsHost.seg('/audio/a1.aac'));
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('a live list is read fresh each time the player asks', () async {
    final host = await HlsHost.start(perConnection: 64 * 1024 * 1024);
    addTearDown(host.close);
    final lane = await FastLane.shared.wrapHls(host.liveUrl, referer);
    expect(lane, isNot(host.liveUrl));
    final first = await textOf(lane);
    final second = await textOf(lane);
    expect(first, isNot(second));
    expect(second, isNot(contains('#EXT-X-ENDLIST')));
    expect(await readAll(addresses(second).last), HlsHost.seg('/live${host.live + 1}.ts'));
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('a stream the lane can’t vouch for plays directly', () async {
    final host = await HlsHost.start(key: 'SAMPLE-AES');
    addTearDown(host.close);
    expect(await FastLane.shared.wrapHls(host.url, referer), host.url);
    // A list that isn't one, and a host that refuses.
    expect(await FastLane.shared.wrapHls(host.url, const {}), host.url);
    expect(FastLane.shared.films, 0);
  }, timeout: const Timeout(Duration(seconds: 30)));

  group('one picture and one sound track', () {
    test('chosen by the screen, the speed and the language wanted', () async {
      final host = await StreamHost.start();
      addTearDown(host.close);
      Future<String> mainWith(StreamHint? hint) async {
        FastLane.shared.release();
        return textOf(await FastLane.shared.wrapHls(host.url, const {}, hint: hint));
      }

      // Nothing known: the sharpest, with the stream's own sound track.
      var main = await mainWith(null);
      expect(addresses(main), hasLength(1));
      expect(main, contains('RESOLUTION=1920x1080'));
      expect(RegExp('#EXT-X-MEDIA:').allMatches(main), hasLength(1));
      expect(main, contains('LANGUAGE="en"'));
      // A 720p screen, and Hindi wanted.
      main = await mainWith(const StreamHint(height: 720, languages: ['hin', 'hi']));
      expect(main, contains('RESOLUTION=1280x720'));
      expect(main, contains('LANGUAGE="hi"'));
      expect(main, contains('DEFAULT=YES'));
      // 3 Mbps: the picture that takes no more than 0.7 of it.
      main = await mainWith(const StreamHint(bitsPerSecond: 3000000));
      expect(main, contains('AVERAGE-BANDWIDTH=2000000'));
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('its first segments are fetched before the player asks, from where it resumes', () async {
      final host = await StreamHost.start();
      addTearDown(host.close);
      await FastLane.shared.wrapHls(
        host.url,
        const {},
        hint: const StreamHint(start: Duration(seconds: 21)),
      );
      await Future<void>.delayed(const Duration(milliseconds: 800));
      // 4-second segments: the sixth plays at 21 s. The player reads the opening two first, to
      // learn what the list holds, so those come too; no more of the opening.
      expect(host.asked, containsAll(['/v3/s5.ts', '/v3/s6.ts', '/a0/s5.ts']));
      expect(host.asked, containsAll(['/v3/s0.ts', '/v3/s1.ts', '/a0/s0.ts', '/a0/s1.ts']));
      expect(host.asked, isNot(contains('/v3/s2.ts')));
      // The other pictures' lists are read, for stepping between them; no other sound's is.
      expect(host.asked, containsAll(['/v0/list.m3u8', '/v1/list.m3u8']));
      expect(host.asked, isNot(contains('/a1/list.m3u8')));
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('a segment that fails is tried again rather than skipped', () async {
      final host = await StreamHost.start(failOnce: 2);
      addTearDown(host.close);
      final lane = await FastLane.shared.wrapHls(host.url, const {});
      FastLane.shared.keepOnly(lane);
      final list = addresses(await textOf(addresses(await textOf(lane)).single));
      for (var i = 0; i < 4; i++) {
        expect(await readAll(list[i]), host.segment('v3', i), reason: '$i');
      }
      expect(host.failOnce, -1, reason: 'the host failed once');
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('steps to a sharper picture when the speed allows', () async {
      final host = await StreamHost.start(seconds: 2, segments: 60);
      addTearDown(host.close);
      final lane = await FastLane.shared.wrapHls(
        host.url,
        const {},
        hint: const StreamHint(bitsPerSecond: 1000000),
      );
      FastLane.shared.keepOnly(lane);
      final list = addresses(await textOf(addresses(await textOf(lane)).single));
      expect(await readAll(list[0]), host.segment('v0', 0));
      // The lane's speed is many times the softest picture's, with plenty loaded.
      await Future<void>.delayed(const Duration(seconds: 10));
      expect(FastLane.shared.pictures.single.$1, 800000);
      expect(FastLane.shared.pictures.single.$2, greaterThan(800000));
      // Past what was fetched before the step: segments of a sharper picture, in the same list.
      final got = await readAll(list[45]);
      final sharper = [for (var v = 1; v < 4; v++) host.segment('v$v', 45)];
      expect(sharper.any((s) => s.length == got.length && '$s' == '$got'), isTrue);
    }, timeout: const Timeout(Duration(seconds: 40)));

    test('steps to a softer picture when the speed falls short', () async {
      final host = await StreamHost.start(seconds: 1, segments: 60, perConnection: 200 * 1024);
      addTearDown(host.close);
      final lane = await FastLane.shared.wrapHls(host.url, const {});
      FastLane.shared.keepOnly(lane);
      final list = addresses(await textOf(addresses(await textOf(lane)).single));
      await readAll(list[0]);
      await Future<void>.delayed(const Duration(seconds: 4));
      final (start, now) = FastLane.shared.pictures.single;
      expect(start, 9000000);
      expect(now, lessThan(start));
    }, timeout: const Timeout(Duration(seconds: 40)));

    test('a picture whose segments carry other streams is never stepped to', () async {
      final host = await StreamHost.start(seconds: 2, segments: 60, odd: 1);
      addTearDown(host.close);
      final lane = await FastLane.shared.wrapHls(
        host.url,
        const {},
        hint: const StreamHint(bitsPerSecond: 1000000),
      );
      FastLane.shared.keepOnly(lane);
      final list = addresses(await textOf(addresses(await textOf(lane)).single));
      await readAll(list[0]);
      await Future<void>.delayed(const Duration(seconds: 10));
      for (final i in [40, 41, 42]) {
        final got = await readAll(list[i]);
        expect('$got', isNot('${host.segment('v1', i)}'), reason: 'segment $i');
        expect(tsStreams(got), tsStreams(host.segment('v0', i)), reason: 'segment $i');
      }
    }, timeout: const Timeout(Duration(seconds: 40)));

    test('the timeline’s stills get only segments the lane has', () async {
      final host = await StreamHost.start(segments: 200, seconds: 2);
      addTearDown(host.close);
      final lane = await FastLane.shared.wrapHls(host.url, const {});
      FastLane.shared.keepOnly(lane);
      final list = addresses(await textOf(addresses(await textOf(lane)).single));
      await readAll(list[0]);
      final still = FastLane.stills(lane);
      final stills = addresses(await textOf(addresses(await textOf(still)).single));
      expect(stills[150], contains('~still/'));
      final asked = host.asked.length;
      final http = HttpClient();
      addTearDown(() => http.close(force: true));
      final far = await (await http.getUrl(Uri.parse(stills[150]))).close();
      expect(far.statusCode, 404);
      await far.drain<void>();
      expect(host.asked.where((a) => a.contains('s150.ts')), isEmpty);
      expect(await readAll(stills[1]), host.segment('v3', 1));
      expect(host.asked.length - asked, lessThan(40));
    }, timeout: const Timeout(Duration(seconds: 30)));
  });

  // As mpv reads through the lane: it opens a stream by reading each list's opening two
  // segments, then jumps to where the film resumes; it reads as fast as segments come until its
  // own store is full; then it stops asking for a while.
  group('as the player reads', () {
    test('steps up when the player asks faster than it plays, to the sharpest that fits', () async {
      // Each connection 8 Mbps, four at once: plenty for the sharpest (9 Mbps).
      final host = await StreamHost.start(
        seconds: 2,
        segments: 400,
        perConnection: 1024 * 1024,
        sounds: 0,
      );
      addTearDown(host.close);
      final lane = await FastLane.shared.wrapHls(
        host.url,
        const {},
        hint: const StreamHint(bitsPerSecond: 1000000),
      );
      FastLane.shared.keepOnly(lane);
      final list = addresses(await textOf(addresses(await textOf(lane)).single));
      // Read as fast as they come, so the lane never holds 10 seconds ahead.
      final clock = Stopwatch()..start();
      var i = 0;
      while (clock.elapsed < const Duration(seconds: 12) &&
          FastLane.shared.pictures.single.$2 == 800000) {
        await readAll(list[i++]);
      }
      expect(FastLane.shared.pictures.single.$2, 9000000, reason: 'straight to the sharpest');
      expect(clock.elapsed, lessThan(const Duration(seconds: 12)));
      // Past what was fetched before the step: the sharpest picture's segment, in the same list.
      final far = i + 60;
      expect('${await readAll(list[far])}', '${host.segment('v3', far)}');
    }, timeout: const Timeout(Duration(seconds: 60)));

    test('resuming part-way, reading the opening segments first costs nothing', () async {
      final host = await StreamHost.start(
        segments: 200,
        perConnection: 600 * 1024,
        firstByte: const Duration(milliseconds: 150),
        sounds: 1,
      );
      addTearDown(host.close);
      final lane = await FastLane.shared.wrapHls(
        host.url,
        const {},
        hint: const StreamHint(bitsPerSecond: 3000000, start: Duration(seconds: 400)),
      );
      FastLane.shared.keepOnly(lane);
      final main = await textOf(lane);
      expect(main, contains('AVERAGE-BANDWIDTH=2000000'));
      final picture = addresses(await textOf(addresses(main).single));
      final sound = addresses(await textOf(uriIn(main, '#EXT-X-MEDIA:')!));
      await Future<void>.delayed(const Duration(milliseconds: 300));
      // The opening two of each, then the jump to 400 s (segment 100).
      for (final l in [picture, sound]) {
        await readAll(l[0]);
        await readAll(l[1]);
      }
      final clock = Stopwatch()..start();
      await Future.wait([readAll(picture[100]), readAll(sound[100])]);
      expect(await readAll(picture[101]), host.segment('v1', 101));
      // ignore: avoid_print
      print('Measured resume at 400 s after the opening segments: ${clock.elapsedMilliseconds} ms');
      // Every one came from the host once: the stretch fetched for the resume wasn't let go
      // while the player read the opening.
      for (final s in ['/v1/s0.ts', '/v1/s1.ts', '/v1/s100.ts', '/v1/s101.ts', '/a0/s100.ts']) {
        expect(host.asked.where((a) => a == s), hasLength(1), reason: s);
      }
    }, timeout: const Timeout(Duration(seconds: 60)));

    test('segments here stay while the player stops asking (paused, or its store full)', () async {
      final host = await StreamHost.start(segments: 100, sounds: 0, bandwidths: const [2000000]);
      addTearDown(host.close);
      final lane = await FastLane.shared.wrapHls(host.url, const {});
      FastLane.shared.keepOnly(lane);
      final list = addresses(await textOf(addresses(await textOf(lane)).single));
      await readAll(list[0]);
      // Longer than a list counts as not read.
      await Future<void>.delayed(const Duration(seconds: 25));
      for (var i = 1; i <= 8; i++) {
        expect(await readAll(list[i]), host.segment('v0', i), reason: '$i');
        expect(host.asked.where((a) => a == '/v0/s$i.ts'), hasLength(1), reason: 'fetched once');
      }
    }, timeout: const Timeout(Duration(seconds: 60)));

    test('opens without waiting for subtitles, and reads the other pictures\u2019 lists after the '
        'first segments', () async {
      final events = <String>[];
      final server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        final path = request.uri.path;
        final r = request.response;
        events.add('asked $path');
        try {
          if (path == '/main.m3u8') {
            r.write(
              '#EXTM3U\n'
              '#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",LANGUAGE="en",NAME="English",'
              'URI="subs.m3u8"\n'
              '#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360,SUBTITLES="subs"\n'
              'low.m3u8\n'
              '#EXT-X-STREAM-INF:BANDWIDTH=4000000,RESOLUTION=1920x1080,SUBTITLES="subs"\n'
              'high.m3u8\n',
            );
          } else if (path == '/subs.m3u8') {
            // A slow host for the subtitles.
            await Future<void>.delayed(const Duration(seconds: 3));
            r.write('#EXTM3U\n#EXT-X-TARGETDURATION:4\n#EXTINF:4,\nsub0.vtt\n#EXT-X-ENDLIST\n');
          } else if (path.endsWith('.m3u8')) {
            final name = path.substring(1, path.length - 5);
            r.write('#EXTM3U\n#EXT-X-TARGETDURATION:4\n');
            for (var i = 0; i < 20; i++) {
              r.write('#EXTINF:4,\n$name$i.ts\n');
            }
            r.write('#EXT-X-ENDLIST\n');
          } else {
            await Future<void>.delayed(const Duration(milliseconds: 300));
            r.add(tsSegment(20000, path.length));
          }
          await r.close();
        } on Object {
          // The reader let go.
        }
        events.add('sent $path');
      });
      final clock = Stopwatch()..start();
      final lane = await FastLane.shared.wrapHls(
        'http://127.0.0.1:${server.port}/main.m3u8',
        const {},
      );
      expect(clock.elapsed, lessThan(const Duration(seconds: 2)), reason: 'not held up');
      FastLane.shared.keepOnly(lane);
      await Future<void>.delayed(const Duration(seconds: 2));
      final other = events.indexOf('asked /low.m3u8');
      expect(other, isNot(-1));
      final done = [
        for (final (i, e) in events.indexed)
          if (e.startsWith('sent /high') && e.endsWith('.ts')) i,
      ];
      expect(done.length, greaterThanOrEqualTo(2));
      expect(other, greaterThan(done[1]), reason: 'after two segments of the picture');
      // The subtitles' list still comes through the lane, pointing here.
      final main = await textOf(lane);
      final subs = await textOf(uriIn(main, '#EXT-X-MEDIA:')!);
      expect(addresses(subs).single, startsWith('http://127.0.0.1:'));
      expect(addresses(subs).single, endsWith('/sub0.vtt'));
    }, timeout: const Timeout(Duration(seconds: 30)));
  });

  test('MPEG-TS streams are read from a segment’s tables', () {
    expect(tsStreams(tsSegment(4000, 1)), '15:257,27:256');
    expect(tsStreams(tsSegment(4000, 1, videoPid: 0x200)), '15:257,27:512');
    expect(tsStreams(Uint8List(4000)), isNull);
  });

  group('DASH', () {
    late StreamHost host;
    setUp(() async {
      host = await StreamHost.start()
        ..addDash();
    });
    tearDown(() => host.close());

    test('is offered as HLS: one picture and its sound, the same segments', () async {
      final lane = await FastLane.shared.wrapHls(
        host.mpd(),
        const {},
        hint: const StreamHint(languages: ['hi']),
      );
      expect(lane, isNot(host.mpd()));
      final main = await textOf(lane);
      expect(addresses(main), hasLength(1));
      expect(main, contains('RESOLUTION=1920x1080'));
      expect(main, contains('LANGUAGE="hi"'));
      final picture = await textOf(addresses(main).single);
      final segments = addresses(picture);
      expect(segments, hasLength(8));
      expect(picture, contains('#EXT-X-ENDLIST'));
      expect(picture, contains('#EXTINF:4.000,'));
      expect(await readAll(uriIn(picture, '#EXT-X-MAP:')!), StreamHost.dashBytes('v2', -1, 700));
      expect(segments.first, endsWith('/001.m4s'));
      expect(await readAll(segments[5]), StreamHost.dashBytes('v2', 5));
      final sound = await textOf(uriIn(main, '#EXT-X-MEDIA:')!);
      expect(await readAll(addresses(sound)[3]), StreamHost.dashBytes('hi', 3));
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('of several Periods plays them all, one after another', () async {
      final main = await textOf(await FastLane.shared.wrapHls(host.mpd('periods'), const {}));
      final picture = await textOf(addresses(main).single);
      final segments = addresses(picture);
      expect(segments, hasLength(5));
      expect(RegExp('#EXT-X-MAP:').allMatches(picture), hasLength(2));
      expect(picture, contains('#EXT-X-DISCONTINUITY'));
      expect(await readAll(segments[1]), StreamHost.dashBytes('a', 1));
      expect(await readAll(segments[4]), StreamHost.dashBytes('b', 2));
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('kept as one file is read in the segments its sidx box lists', () async {
      final main = await textOf(await FastLane.shared.wrapHls(host.mpd('single'), const {}));
      final picture = await textOf(addresses(main).single);
      final segments = addresses(picture);
      expect(segments, hasLength(4));
      final file = host.dash['single/film.mp4']! as Uint8List;
      expect(await readAll(uriIn(picture, '#EXT-X-MAP:')!), file.sublist(0, 800));
      expect(await readAll(segments[2]), StreamHost.dashBytes('s', 2, 29000));
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('kept as one file per picture: only the picture played has its index read', () async {
      final single = host.dash['single.mpd']! as String;
      final rep = RegExp(r'<Representation[\s\S]*</Representation>').firstMatch(single)![0]!;
      final low = rep
          .replaceFirst('id="s" bandwidth="60000" height="480"', 'id="t" bandwidth="30000"')
          .replaceFirst('single/film.mp4', 'single/low.mp4');
      host.dash['two.mpd'] = single.replaceFirst(rep, '$low\n$rep');
      host.dash['single/low.mp4'] = host.dash['single/film.mp4']!;
      final main = await textOf(await FastLane.shared.wrapHls(host.mpd('two'), const {}));
      expect(main, contains('BANDWIDTH=60000'));
      expect(addresses(await textOf(addresses(main).single)), hasLength(4));
      expect(host.asked, contains('/single/film.mp4'));
      expect(host.asked, isNot(contains('/single/low.mp4')));
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('a protected or live one plays directly', () async {
      expect(await FastLane.shared.wrapHls(host.mpd('locked'), const {}), host.mpd('locked'));
      expect(FastLane.shared.films, 0);
    }, timeout: const Timeout(Duration(seconds: 30)));
  });

  group('measured', () {
    void say(String line) {
      // ignore: avoid_print
      print('Measured $line');
    }

    // As the player's HLS reader opens a stream: the main list, then every list it names and the
    // first segment of each, one after another, to learn what they hold; then the segments of
    // the sharpest picture it was told to take, in order. How long until the first of those, and
    // until [count] of them.
    Future<(Duration, Duration)> play(String main, int count) async {
      final clock = Stopwatch()..start();
      final text = await textOf(main);
      final lists = [
        ...addresses(text),
        for (final l in const LineSplitter().convert(text))
          if (l.startsWith('#EXT-X-MEDIA:') && l.contains('URI='))
            RegExp(r'URI="([^"]*)"').firstMatch(l)![1]!,
      ];
      final read = <String, String>{};
      for (final l in lists) {
        read[l] = await textOf(Uri.parse(main).resolve(l).toString());
      }
      for (final l in lists) {
        await readAll(Uri.parse(main).resolve(l).resolve(addresses(read[l]!).first).toString());
      }
      final chosen = Uri.parse(main).resolve(addresses(text).last);
      final segs = addresses(read[addresses(text).last]!);
      Duration? first;
      for (final s in segs.take(count)) {
        await readAll(chosen.resolve(s).toString());
        first ??= clock.elapsed;
      }
      return (first!, clock.elapsed);
    }

    test('an HLS stream with four pictures and five sound tracks', () async {
      final host = await StreamHost.start(
        perConnection: 4 * 1024 * 1024,
        firstByte: const Duration(milliseconds: 60),
      );
      addTearDown(host.close);
      final direct = await play(host.url, 12);
      final directAsked = host.asked.length;
      host.asked.clear();
      final lane = await FastLane.shared.wrapHls(host.url, const {});
      FastLane.shared.keepOnly(lane);
      final through = await play(lane, 12);
      say(
        'HLS directly: first segment of the picture after ${direct.$1.inMilliseconds} ms, '
        '12 after ${direct.$2.inMilliseconds} ms, $directAsked requests',
      );
      say(
        'HLS through the lane: first after ${through.$1.inMilliseconds} ms, '
        '12 after ${through.$2.inMilliseconds} ms, ${host.asked.length} requests',
      );
      expect(through.$1, lessThan(direct.$1));
    }, timeout: const Timeout(Duration(seconds: 120)));

    test('a DASH stream with a picture and a sound track', () async {
      final host = await StreamHost.start(firstByte: const Duration(milliseconds: 60))
        ..addDash();
      addTearDown(host.close);
      final at = 'http://127.0.0.1:${host.server.port}';
      // As the player's DASH reader: a new connection for every segment, one after another.
      final clock = Stopwatch()..start();
      await textOf(host.mpd());
      await readAll('$at/v2/init.mp4');
      await readAll('$at/en/init.mp4');
      for (var i = 0; i < 8; i++) {
        await readAll('$at/v2/${(i + 1).toString().padLeft(3, '0')}.m4s');
        await readAll('$at/en/${i * 4000}.m4s');
      }
      final direct = clock.elapsed;
      clock.reset();
      final lane = await FastLane.shared.wrapHls(host.mpd(), const {});
      FastLane.shared.keepOnly(lane);
      final main = await textOf(lane);
      final picture = await textOf(addresses(main).single);
      final sound = await textOf(uriIn(main, '#EXT-X-MEDIA:')!);
      await readAll(uriIn(picture, '#EXT-X-MAP:')!);
      await readAll(uriIn(sound, '#EXT-X-MAP:')!);
      for (var i = 0; i < 8; i++) {
        expect(await readAll(addresses(picture)[i]), StreamHost.dashBytes('v2', i));
        await readAll(addresses(sound)[i]);
      }
      final through = clock.elapsed;
      say(
        'DASH directly: ${direct.inMilliseconds} ms for 8 segments of picture and sound; '
        'through the lane: ${through.inMilliseconds} ms',
      );
      expect(through, lessThan(direct));
    }, timeout: const Timeout(Duration(seconds: 60)));
  });

  test('the lane on its own thread carries HLS too, and counts what it brought in', () async {
    final host = await HlsHost.start(perConnection: 64 * 1024 * 1024);
    addTearDown(host.close);
    addTearDown(Lane.shared.release);
    final before = Lane.shared.received;
    final lane = await Lane.shared.wrapHls(host.url, referer);
    expect(lane, isNot(host.url));
    Lane.shared.keepOnly(lane);
    final high = await textOf(addresses(await textOf(lane)).first);
    for (final s in addresses(high).take(3)) {
      await readAll(s);
    }
    for (var i = 0; i < 20 && Lane.shared.received - before < 3 * segment; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(Lane.shared.received - before, greaterThanOrEqualTo(3 * segment));
  }, timeout: const Timeout(Duration(seconds: 30)));
}
