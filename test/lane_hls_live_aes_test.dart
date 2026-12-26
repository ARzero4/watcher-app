// HLS through the fast lane, two kinds the lane once left to the player: live streams, which
// start at their live edge and have only the next segment or two fetched ahead; and segments
// locked with AES-128, which the lane unlocks so it can step between pictures. Against a host on
// this device.
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pointycastle/export.dart';
import 'package:watcher/player/fast_lane.dart';

import 'fake_hosts.dart';
import 'lane_hls_test.dart' show addresses, textOf, uriIn;

// A host for one HLS stream: several pictures and sound tracks, live or with an end, its
// segments plain or locked. Segments are real MPEG-TS starts (tsSegment), sized to each
// picture's bandwidth and a little different from one to the next, so some fill whole blocks
// of 16 and some don't.
class LabHost {
  LabHost._(this.server);

  static Future<LabHost> start({
    List<int> bandwidths = const [800000, 2000000, 5000000, 9000000],
    int sounds = 1,
    int segments = 40,
    double seconds = 2,
    bool live = false,
    int window = 10,
    bool locked = false,
    String extra = '',
    bool ranges = false,
    int? perConnection,
    Duration firstByte = Duration.zero,
  }) async {
    final server = await HttpServer.bind('127.0.0.1', 0);
    final host = LabHost._(server)
      ..bandwidths = bandwidths
      ..sounds = sounds
      ..segments = segments
      ..seconds = seconds
      ..live = live
      ..window = window
      ..locked = locked
      ..extra = extra
      ..ranges = ranges
      ..perConnection = perConnection
      ..firstByte = firstByte;
    server.listen(host._answer);
    return host;
  }

  final HttpServer server;
  List<int> bandwidths = const [];
  int sounds = 1, segments = 40, window = 10;
  double seconds = 2;
  bool live = false, locked = false, ranges = false;
  // Lists answered with 503, as a host in trouble for a moment.
  bool failLists = false;
  String extra = '';
  int? perConnection;
  Duration firstByte = Duration.zero;
  final asked = <String>[];
  final _started = DateTime.now();
  final _locked = <String, Uint8List>{};

  String get url => 'http://127.0.0.1:${server.port}/main.m3u8';
  String at(String path) => 'http://127.0.0.1:${server.port}$path';

  Future<void> close() => server.close(force: true);

  // A live list's newest segment: 100 when the host starts, one more each segment's length.
  int get edge => 100 + DateTime.now().difference(_started).inMilliseconds ~/ (seconds * 1000);

  static final keys = [
    Uint8List.fromList(List.generate(16, (i) => i * 7 + 1)),
    Uint8List.fromList(List.generate(16, (i) => 255 - i * 5)),
  ];
  static final tagIv = Uint8List.fromList(List.generate(16, (i) => i * 17 & 0xff));
  static String hex(Uint8List b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

  static Uint8List sequenceIv(int n) {
    final iv = Uint8List(16);
    for (var i = 15; i >= 8 && n > 0; i--, n >>= 8) {
      iv[i] = n & 0xff;
    }
    return iv;
  }

  // Which key locks segment [n], and its IV; null when it's plain. With an end: the first half
  // with the first key and the IV the list gives, then the second key with the segment's number
  // as the IV, the last two plain. Live: the first key and the number.
  (int, Uint8List)? lockOf(int n) {
    if (!locked) return null;
    if (live) return (0, sequenceIv(n));
    if (n < segments ~/ 2) return (0, tagIv);
    if (n < segments - 2) return (1, sequenceIv(n));
    return null;
  }

  String get main {
    final b = StringBuffer('#EXTM3U\n#EXT-X-INDEPENDENT-SEGMENTS\n');
    for (var a = 0; a < sounds; a++) {
      b.writeln(
        '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",LANGUAGE="${['en', 'hi', 'ta'][a % 3]}",'
        'NAME="Sound $a",DEFAULT=${a == 0 ? 'YES' : 'NO'},AUTOSELECT=YES,URI="a$a/list.m3u8"',
      );
    }
    for (final (v, bw) in bandwidths.indexed) {
      final height = [360, 540, 720, 1080, 1440, 2160][min(v, 5)];
      b.writeln(
        '#EXT-X-STREAM-INF:BANDWIDTH=${bw * 5 ~/ 4},AVERAGE-BANDWIDTH=$bw,'
        'RESOLUTION=${height * 16 ~/ 9}x$height,CODECS="avc1.640028,mp4a.40.2"'
        '${sounds > 0 ? ',AUDIO="aud"' : ''}',
      );
      b.writeln('v$v/list.m3u8');
    }
    return '$b';
  }

  // The segment numbers a list names now.
  (int, int) get named => live ? (edge - window + 1, edge) : (0, segments - 1);

  String list(String folder) {
    final (first, last) = named;
    final b = StringBuffer(
      '#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:${seconds.ceil()}\n'
      '#EXT-X-MEDIA-SEQUENCE:$first\n$extra',
    );
    var key = -1;
    var offset = 0;
    for (var n = first; n <= last; n++) {
      final lock = lockOf(n);
      final k = lock?.$1;
      if ((k ?? -2) != key) {
        b.writeln(
          k == null
              ? '#EXT-X-KEY:METHOD=NONE'
              : '#EXT-X-KEY:METHOD=AES-128,URI="/key$k.bin"'
                    '${k == 0 && !live ? ',IV=0x${hex(tagIv)}' : ''}',
        );
        key = k ?? -2;
      }
      b.writeln('#EXTINF:${seconds.toStringAsFixed(3)},');
      if (ranges) {
        final size = sent(folder, n).length;
        b.writeln('#EXT-X-BYTERANGE:$size@$offset');
        offset += size;
        b.writeln('all.ts');
      } else {
        b.writeln('s$n.ts');
      }
    }
    if (!live) b.writeln('#EXT-X-ENDLIST');
    return '$b';
  }

  // Segment [n] of [folder] ("v0", "a0") as it plays.
  Uint8List clear(String folder, int n) {
    if (folder.startsWith('a')) return tsSegment(16 * 1024, n * 3 + 1, videoPid: 0x101);
    final v = int.parse(folder.substring(1));
    return tsSegment((bandwidths[v] * seconds / 8).round() + (n % 5) * 188, n * 11 + v);
  }

  // As the host sends it: locked, when it is.
  Uint8List sent(String folder, int n) {
    final lock = lockOf(n);
    if (lock == null) return clear(folder, n);
    return _locked['$folder/$n'] ??= lockBytes(clear(folder, n), keys[lock.$1], lock.$2);
  }

  Future<void> _answer(HttpRequest request) async {
    final response = request.response;
    final path = request.uri.path;
    asked.add(path);
    try {
      if (firstByte > Duration.zero) await Future<void>.delayed(firstByte);
      Future<void> text(String body) async {
        if (failLists) {
          response.statusCode = 503;
          return await response.close();
        }
        response.headers.contentType = ContentType('application', 'vnd.apple.mpegurl');
        response.write(body);
        await response.close();
      }

      if (path == '/main.m3u8') return await text(main);
      final key = RegExp(r'^/key(\d)\.bin$').firstMatch(path);
      if (key != null) {
        response.add(keys[int.parse(key[1]!)]);
        return await response.close();
      }
      final m = RegExp(r'^/(\w+)/(list\.m3u8|s(\d+)\.ts)$').firstMatch(path);
      if (m != null && m[2] == 'list.m3u8') return await text(list(m[1]!));
      if (m == null) {
        response.statusCode = 404;
        return await response.close();
      }
      var bytes = sent(m[1]!, int.parse(m[3]!));
      final r = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(request.headers.value('range') ?? '');
      if (r != null) {
        final from = int.parse(r[1]!);
        final to = r[2]!.isEmpty ? bytes.length - 1 : min(int.parse(r[2]!), bytes.length - 1);
        response
          ..statusCode = 206
          ..headers.set('content-range', 'bytes $from-$to/${bytes.length}');
        bytes = Uint8List.sublistView(bytes, from, to + 1);
      }
      response.headers.contentType = ContentType('video', 'mp2t');
      response.contentLength = bytes.length;
      const chunk = 64 * 1024;
      for (var i = 0; i < bytes.length; i += chunk) {
        response.add(Uint8List.sublistView(bytes, i, min(i + chunk, bytes.length)));
        await response.flush();
        if (perConnection case final speed?) {
          await Future<void>.delayed(Duration(microseconds: chunk * 1000000 ~/ speed));
        }
      }
      await response.close();
    } on Object {
      // The reader let go.
    }
  }
}

// AES-128 in CBC with PKCS#7 padding, as a host locks HLS segments.
Uint8List lockBytes(Uint8List clear, Uint8List key, Uint8List iv) {
  final cipher = PaddedBlockCipherImpl(PKCS7Padding(), CBCBlockCipher(AESEngine()))
    ..init(true, PaddedBlockCipherParameters(ParametersWithIV(KeyParameter(key), iv), null));
  return cipher.process(clear);
}

// The segment numbers in a list of the lane's, from their names (".../s123.ts").
List<int> numbers(String list) => [
  for (final a in addresses(list)) int.parse(RegExp(r's(\d+)\.ts$').firstMatch(a)![1]!),
];

int sequenceOf(String list) =>
    int.parse(RegExp(r'#EXT-X-MEDIA-SEQUENCE:(\d+)').firstMatch(list)![1]!);

void main() {
  tearDown(FastLane.shared.release);

  group('live', () {
    test('one picture and one sound, started at the live edge, little fetched ahead', () async {
      final host = await LabHost.start(live: true, sounds: 3);
      addTearDown(host.close);
      final lane = await FastLane.shared.wrapHls(
        host.url,
        const {},
        hint: const StreamHint(bitsPerSecond: 6000000, start: Duration(minutes: 20)),
      );
      expect(lane, isNot(host.url));
      FastLane.shared.keepOnly(lane);
      await Future<void>.delayed(const Duration(milliseconds: 600));

      final main = await textOf(lane);
      expect(addresses(main), hasLength(1));
      expect(RegExp('#EXT-X-MEDIA:').allMatches(main), hasLength(1));
      // Live can't step, so the picture taking no more than half the speed.
      expect(main, contains('AVERAGE-BANDWIDTH=2000000'));
      final picture = await textOf(addresses(main).single);
      expect(picture, isNot(contains('#EXT-X-ENDLIST')));
      final named = numbers(picture);
      expect(named, hasLength(10));
      // The player starts three from the end: those were fetched before it asked, the next two
      // of each list and no more; nothing from the start of the list, nor from the time the
      // film was last left at.
      final edge = named[7];
      expect(host.asked, containsAll(['/v1/s$edge.ts', '/v1/s${edge + 1}.ts']));
      expect(host.asked, containsAll(['/a0/s$edge.ts', '/a0/s${edge + 1}.ts']));
      expect(host.asked.where((a) => a.endsWith('.ts')), hasLength(4));
      // Its segments as they play.
      for (final (i, s) in addresses(picture).indexed.skip(7)) {
        expect(await readAll(s), host.clear('v1', named[i]), reason: '${named[i]}');
      }
      // Only the pictures read to choose one, and the sound played: no other sound's list.
      expect(host.asked, isNot(contains('/a1/list.m3u8')));
      expect(host.asked.where((a) => a.startsWith('/v0/') || a.startsWith('/v3/')), isEmpty);
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('follows the list as it moves, fetching only the next segment or two', () async {
      final host = await LabHost.start(live: true, seconds: 1, sounds: 0);
      addTearDown(host.close);
      final lane = await FastLane.shared.wrapHls(host.url, const {});
      FastLane.shared.keepOnly(lane);
      final list = addresses(await textOf(lane)).single;
      final first = await textOf(list);
      await Future<void>.delayed(const Duration(milliseconds: 2500));
      // Read fresh: it has moved on, and its newest segments come through the lane.
      final second = await textOf(list);
      expect(sequenceOf(second), greaterThan(sequenceOf(first)));
      final now = numbers(second);
      expect(now.last, greaterThan(numbers(first).last));
      expect(await readAll(addresses(second).last), host.clear('v3', now.last));
      // Reading an older one: the next two are fetched, not the third.
      final at = now[0];
      expect(host.asked, isNot(contains('/v3/s${at + 3}.ts')));
      expect(await readAll(addresses(second)[0]), host.clear('v3', at));
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(host.asked, containsAll(['/v3/s${at + 1}.ts', '/v3/s${at + 2}.ts']));
      expect(host.asked, isNot(contains('/v3/s${at + 3}.ts')));
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('starts where the list marks (EXT-X-START), then hands over the whole list', () async {
      final host = await LabHost.start(
        live: true,
        sounds: 0,
        extra: '#EXT-X-START:TIME-OFFSET=-12.0\n',
        bandwidths: const [2000000],
      );
      addTearDown(host.close);
      final lane = await FastLane.shared.wrapHls(host.url, const {});
      FastLane.shared.keepOnly(lane);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      final address = addresses(await textOf(lane)).single;
      final cut = await textOf(address);
      // 12 seconds from the end of 10 segments of 2: the fifth. Cut to three from there, so a
      // player that starts three from the end starts there; where to start isn't said again.
      final start = numbers(cut).first;
      expect(numbers(cut), [start, start + 1, start + 2]);
      expect(sequenceOf(cut), start);
      expect(cut, isNot(contains('#EXT-X-START')));
      expect(cut, contains('#EXT-X-TARGETDURATION:2'));
      expect(host.asked, containsAll(['/v0/s$start.ts', '/v0/s${start + 1}.ts']));
      expect(host.asked, isNot(contains('/v0/s${start + 5}.ts')));
      expect(await readAll(addresses(cut).first), host.clear('v0', start));
      // Once the player reads from it, the list as the host has it.
      final whole = await textOf(address);
      expect(numbers(whole).length, 10);
      expect(numbers(whole).last, greaterThanOrEqualTo(start + 5));
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('a host in trouble for a moment: the last list again, not an error', () async {
      final host = await LabHost.start(live: true, sounds: 0, bandwidths: const [2000000]);
      addTearDown(host.close);
      final lane = await FastLane.shared.wrapHls(host.url, const {});
      FastLane.shared.keepOnly(lane);
      final address = addresses(await textOf(lane)).single;
      final before = await textOf(address);
      host.failLists = true;
      final http = HttpClient();
      addTearDown(() => http.close(force: true));
      final response = await (await http.getUrl(Uri.parse(address))).close();
      expect(response.statusCode, 200);
      expect(numbers(await response.transform(utf8.decoder).join()), numbers(before));
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('a live list of byte ranges plays directly', () async {
      final host = await LabHost.start(live: true, sounds: 0, ranges: true);
      addTearDown(host.close);
      expect(await FastLane.shared.wrapHls(host.url, const {}), host.url);
      expect(FastLane.shared.films, 0);
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('locked and live: unlocked, each with its number as the IV', () async {
      final host = await LabHost.start(live: true, sounds: 0, locked: true);
      addTearDown(host.close);
      final lane = await FastLane.shared.wrapHls(host.url, const {});
      FastLane.shared.keepOnly(lane);
      final picture = await textOf(addresses(await textOf(lane)).single);
      expect(picture, isNot(contains('#EXT-X-KEY')));
      final named = numbers(picture);
      for (final i in [7, 8, 9]) {
        expect(await readAll(addresses(picture)[i]), host.clear('v3', named[i]));
      }
      expect(host.asked.where((a) => a == '/key0.bin'), hasLength(1));
    }, timeout: const Timeout(Duration(seconds: 30)));
  });

  group('locked with AES-128', () {
    test('handed over unlocked, byte for byte, the key fetched once', () async {
      final host = await LabHost.start(
        locked: true,
        sounds: 1,
        segments: 12,
        seconds: 4,
        bandwidths: const [400000, 1000000],
      );
      addTearDown(host.close);
      final lane = await FastLane.shared.wrapHls(host.url, const {});
      FastLane.shared.keepOnly(lane);
      final main = await textOf(lane);
      final picture = await textOf(addresses(main).single);
      // No key for the player: the lane unlocks.
      expect(picture, isNot(contains('#EXT-X-KEY')));
      expect(picture, isNot(contains('/key')));
      final segments = addresses(picture);
      expect(segments, hasLength(12));
      // The first half with the IV the list gives, the next with each segment's number, the
      // last two plain; some whole blocks of 16, some not.
      var sizes = <int>{};
      for (final (i, s) in segments.indexed) {
        final clear = host.clear('v1', i);
        sizes.add(clear.length % 16);
        expect(await readAll(s), clear, reason: 'segment $i');
        if (i < 10) expect(host.sent('v1', i), isNot(clear), reason: 'segment $i sent locked');
      }
      expect(sizes, contains(0));
      expect(sizes.length, greaterThan(1));
      // The sound track's too, and part of a segment when that's what's asked.
      final sound = addresses(await textOf(uriIn(main, '#EXT-X-MEDIA:')!));
      expect(await readAll(sound[8]), host.clear('a0', 8));
      expect(await readAll(segments[3], range: 'bytes=1000-'), host.clear('v1', 3).sublist(1000));
      // Each key once, however many segments it locks.
      expect(host.asked.where((a) => a == '/key0.bin'), hasLength(1));
      expect(host.asked.where((a) => a == '/key1.bin'), hasLength(1));
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('starts as boldly as a plain stream, and steps to a sharper picture', () async {
      // Each connection 8 Mbps; leave enough segments for adaptive parallel fetching to step up.
      final host = await LabHost.start(
        locked: true,
        sounds: 0,
        segments: 1200,
        bandwidths: const [400000, 800000, 1600000, 3000000],
        perConnection: 1024 * 1024,
      );
      addTearDown(host.close);
      // At 3 Mbps, the picture taking no more than 0.7 of it, as for a plain stream that can
      // be stepped from.
      var main = await textOf(
        await FastLane.shared.wrapHls(
          host.url,
          const {},
          hint: const StreamHint(bitsPerSecond: 3000000),
        ),
      );
      expect(main, contains('AVERAGE-BANDWIDTH=1600000'));
      FastLane.shared.release();
      final lane = await FastLane.shared.wrapHls(
        host.url,
        const {},
        hint: const StreamHint(bitsPerSecond: 1000000),
      );
      FastLane.shared.keepOnly(lane);
      main = await textOf(lane);
      final list = addresses(await textOf(addresses(main).single));
      final clock = Stopwatch()..start();
      var i = 0;
      while (clock.elapsed < const Duration(seconds: 15) &&
          FastLane.shared.pictures.single.$2 == 400000) {
        expect(await readAll(list[i]), host.clear('v0', i), reason: '$i');
        i++;
      }
      expect(FastLane.shared.pictures.single.$2, greaterThan(400000));
      // Past what was fetched before the step: a sharper picture's segment, unlocked, in the
      // same list.
      final far = i + 40;
      final got = await readAll(list[far]);
      final sharper = [for (var v = 1; v < 4; v++) host.clear('v$v', far)];
      expect(sharper.any((s) => '$s' == '$got'), isTrue, reason: '$far');
      // ignore: avoid_print
      print('Measured AES stream stepped up after ${clock.elapsedMilliseconds} ms');
    }, timeout: const Timeout(Duration(seconds: 60)));

    test('SAMPLE-AES, or a key in another format, plays directly', () async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => server.close(force: true));
      var key = '';
      server.listen((request) async {
        request.response.write(
          '#EXTM3U\n#EXT-X-TARGETDURATION:4\n$key\n#EXTINF:4,\ns0.ts\n#EXT-X-ENDLIST\n',
        );
        await request.response.close();
      });
      final url = 'http://127.0.0.1:${server.port}/list.m3u8';
      for (final k in [
        '#EXT-X-KEY:METHOD=SAMPLE-AES,URI="key.bin"',
        '#EXT-X-KEY:METHOD=AES-128,URI="skd://x",KEYFORMAT="com.apple.streamingkeydelivery"',
        '#EXT-X-KEY:METHOD=AES-128,URI="key.bin",KEYFORMAT="urn:uuid:x"',
      ]) {
        key = k;
        expect(await FastLane.shared.wrapHls(url, const {}), url, reason: k);
      }
      key = '#EXT-X-KEY:METHOD=AES-128,URI="key.bin",KEYFORMAT="identity"';
      expect(await FastLane.shared.wrapHls(url, const {}), isNot(url));
    }, timeout: const Timeout(Duration(seconds: 30)));
  });

  group('measured', () {
    // As the player's HLS reader opens a live stream: the main list, every list it names one
    // after another, then the segment three from the end of each and the one after, to learn
    // what they hold. How long until those are all in.
    Future<Duration> open(String main) async {
      final clock = Stopwatch()..start();
      final text = await textOf(main);
      final lists = [
        ...addresses(text),
        for (final l in const LineSplitter().convert(text))
          if (l.startsWith('#EXT-X-MEDIA:') && l.contains('URI='))
            RegExp(r'URI="([^"]*)"').firstMatch(l)![1]!,
      ].map((l) => Uri.parse(main).resolve(l));
      final read = {for (final l in lists) l: await textOf('$l')};
      for (final MapEntry(key: l, value: t) in read.entries) {
        final segs = addresses(t);
        for (final s in segs.skip(segs.length - 3).take(2)) {
          await readAll('${l.resolve(s)}');
        }
      }
      return clock.elapsed;
    }

    for (final pictures in [3, 5]) {
      test('a live stream with $pictures pictures opens sooner through the lane', () async {
        final host = await LabHost.start(
          live: true,
          bandwidths: [for (var v = 0; v < pictures; v++) 800000 + v * 1500000],
          perConnection: 4 * 1024 * 1024,
          firstByte: const Duration(milliseconds: 80),
        );
        addTearDown(host.close);
        final direct = await open(host.url);
        final clock = Stopwatch()..start();
        final lane = await FastLane.shared.wrapHls(host.url, const {});
        FastLane.shared.keepOnly(lane);
        final through = clock.elapsed + await open(lane);
        // ignore: avoid_print
        print(
          'Measured live HLS, $pictures pictures and a sound: directly '
          '${direct.inMilliseconds} ms, through the lane ${through.inMilliseconds} ms',
        );
        expect(through, lessThan(direct));
      }, timeout: const Timeout(Duration(seconds: 60)));
    }
  });
}
