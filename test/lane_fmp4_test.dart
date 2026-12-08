// Fragmented-MP4 (CMAF) HLS through the fast lane: a segment from a sharper picture is made to
// stand in for one of the picture offered (its track number taken, its own parameter sets put in
// front of its first picture), so such streams change quality as MPEG-TS ones do. Pictures that
// can't stand in for each other (another timescale) aren't stepped between. Nothing here reaches
// the internet.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/fast_lane.dart';

import 'fake_hosts.dart';

// An MP4 box of [type] around [body].
Uint8List box(String type, List<int> body) {
  final out = BytesBuilder(copy: false)
    ..add(_u32(body.length + 8))
    ..add(type.codeUnits)
    ..add(body);
  return out.takeBytes();
}

List<int> _u32(int n) => [n >> 24 & 0xff, n >> 16 & 0xff, n >> 8 & 0xff, n & 0xff];
List<int> _u16(int n) => [n >> 8 & 0xff, n & 0xff];

// A start piece for one H.264 picture track: number [track], [timescale] ticks a second, and
// the parameter sets [sps] and [pps], each NAL unit's length in four bytes.
Uint8List initOf({required int track, int timescale = 90000, required List<int> sps}) {
  const pps = [0x68, 0xce, 0x3c, 0x80];
  final avcC = box('avcC', [
    1, 0x64, 0, 0x1f, 0xff, // version, profile, compatibility, level, lengths of 4 bytes
    0xe1, ..._u16(sps.length), ...sps, // one SPS
    1, ..._u16(pps.length), ...pps, // one PPS
  ]);
  final avc1 = box('avc1', [...List.filled(78, 0), ...avcC]);
  final stsd = box('stsd', [0, 0, 0, 0, ..._u32(1), ...avc1]);
  final stbl = box('stbl', stsd);
  final minf = box('minf', stbl);
  final hdlr = box('hdlr', [0, 0, 0, 0, 0, 0, 0, 0, ...'vide'.codeUnits, ...List.filled(13, 0)]);
  final mdhd = box('mdhd', [
    0,
    0,
    0,
    0,
    ..._u32(0),
    ..._u32(0),
    ..._u32(timescale),
    ..._u32(0),
    0,
    0,
    0,
    0,
  ]);
  final mdia = box('mdia', [...mdhd, ...hdlr, ...minf]);
  final tkhd = box('tkhd', [
    0,
    0,
    0,
    3,
    ..._u32(0),
    ..._u32(0),
    ..._u32(track),
    ...List.filled(72, 0),
  ]);
  final trak = box('trak', [...tkhd, ...mdia]);
  final moov = box('moov', [...box('mvhd', List.filled(100, 0)), ...trak]);
  return Uint8List.fromList([
    ...box('ftyp', [...'isom'.codeUnits, 0, 0, 0, 0]),
    ...moov,
  ]);
}

// A segment of track [track]: [samples] pictures of [size] bytes each (one NAL unit each, its
// length in four bytes), filled from [seed].
Uint8List segmentOf({required int track, required int seed, int samples = 4, int size = 4000}) {
  final pictures = [
    for (var i = 0; i < samples; i++)
      [..._u32(size - 4), for (var j = 0; j < size - 4; j++) (seed * 31 + i * 7 + j) & 0xff],
  ];
  List<int> moofWith(int offset) {
    final tfhd = box('tfhd', [0, 0x02, 0, 0, ..._u32(track)]);
    final tfdt = box('tfdt', [1, 0, 0, 0, ..._u32(0), ..._u32(seed * 360000)]);
    final trun = box('trun', [
      0, 0, 0x03, 0x01, // data offset, durations and sizes given
      ..._u32(samples),
      ..._u32(offset),
      for (final p in pictures) ...[..._u32(3000), ..._u32(p.length)],
    ]);
    return box('moof', [
      ...box('mfhd', [0, 0, 0, 0, ..._u32(seed)]),
      ...box('traf', [...tfhd, ...tfdt, ...trun]),
    ]);
  }

  final size0 = moofWith(0).length;
  final mdat = box('mdat', [for (final p in pictures) ...p]);
  return Uint8List.fromList([
    ...box('styp', [...'msdh'.codeUnits, 0, 0, 0, 0]),
    ...moofWith(size0 + 8),
    ...mdat,
  ]);
}

const _spsLow = [0x67, 0x64, 0, 0x1e, 1, 2, 3];
const _spsHigh = [0x67, 0x64, 0, 0x28, 9, 8, 7, 6, 5];

// A host for one fragmented-MP4 stream: two pictures (360p and 1080p), each with its own start
// piece, [segments] segments of 2 s. [timescale] is the sharper picture's.
class Fmp4Host {
  Fmp4Host._(this.server, this.segments, this.highTimescale);

  static Future<Fmp4Host> start({int segments = 60, int highTimescale = 90000}) async {
    final server = await HttpServer.bind('127.0.0.1', 0);
    final host = Fmp4Host._(server, segments, highTimescale);
    server.listen(host._answer);
    return host;
  }

  final HttpServer server;
  final int segments, highTimescale;
  final asked = <String>[];

  String get url => 'http://127.0.0.1:${server.port}/main.m3u8';
  Future<void> close() => server.close(force: true);

  Uint8List init(int v) => v == 0
      ? initOf(track: 1, sps: _spsLow)
      : initOf(track: 2, timescale: highTimescale, sps: _spsHigh);

  // The low picture's segments are small, the sharp one's ten times as big.
  Uint8List segment(int v, int i) =>
      segmentOf(track: v + 1, seed: i * 2 + v, size: v == 0 ? 25000 : 250000);

  Future<void> _answer(HttpRequest r) async {
    final path = r.uri.path;
    asked.add(path);
    final res = r.response;
    if (path == '/main.m3u8') {
      res.write(
        '#EXTM3U\n#EXT-X-INDEPENDENT-SEGMENTS\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=500000,RESOLUTION=640x360,CODECS="avc1.64001e"\nv0/list.m3u8\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=5000000,RESOLUTION=1920x1080,CODECS="avc1.640028"\nv1/list.m3u8\n',
      );
      return res.close();
    }
    final m = RegExp(r'^/v(\d)/(list\.m3u8|init\.mp4|s(\d+)\.m4s)$').firstMatch(path);
    if (m == null) {
      res.statusCode = 404;
      return res.close();
    }
    final v = int.parse(m[1]!);
    if (m[2] == 'list.m3u8') {
      final b = StringBuffer(
        '#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:2\n#EXT-X-PLAYLIST-TYPE:VOD\n'
        '#EXT-X-MAP:URI="init.mp4"\n',
      );
      for (var i = 0; i < segments; i++) {
        b.writeln('#EXTINF:2.000,\ns$i.m4s');
      }
      b.writeln('#EXT-X-ENDLIST');
      res.write(b);
      return res.close();
    }
    final bytes = m[2] == 'init.mp4' ? init(v) : segment(v, int.parse(m[3]!));
    res.headers.contentType = ContentType('video', 'mp4');
    res.contentLength = bytes.length;
    res.add(bytes);
    await res.close();
  }
}

List<String> addresses(String list) => [
  for (final l in list.split('\n'))
    if (l.trim().isNotEmpty && !l.startsWith('#')) l.trim(),
];

Future<String> textOf(String url) async => String.fromCharCodes(await readAll(url));

void main() {
  // Off in the app until tried in the player; on here.
  setUp(() => FastLane.fmp4Steps = true);
  tearDown(() {
    FastLane.shared.release();
    FastLane.forgetHosts();
    FastLane.fmp4Steps = false;
  });

  group('a segment made to stand in for another picture\'s', () {
    final low = initOf(track: 1, sps: _spsLow);
    final high = initOf(track: 2, sps: _spsHigh);
    final segment = segmentOf(track: 2, seed: 5);

    test('takes the offered track\'s number and carries its own parameter sets', () {
      final made = restyleSegment(segment, high, low)!;
      const pps = [0x68, 0xce, 0x3c, 0x80];
      final sets = [..._u32(_spsHigh.length), ..._spsHigh, ..._u32(pps.length), ...pps];
      expect(made.length, segment.length + sets.length);
      final d = ByteData.sublistView(made);
      // styp (16), moof header (8), mfhd (16), traf header (8), tfhd: its track at +12.
      const tfhd = 16 + 8 + 16 + 8;
      expect(d.getUint32(tfhd + 12), 1);
      // The first picture's size, grown by the parameter sets.
      const trun = tfhd + 16 + 20;
      expect(d.getUint32(trun + 20 + 4), 4000 + sets.length);
      expect(d.getUint32(trun + 20 + 12), 4000, reason: 'the second picture as it was');
      // The parameter sets in front of the first picture, the pictures after them as they were.
      final dataOffset = d.getInt32(trun + 16);
      const moof = 16;
      expect(made.sublist(moof + dataOffset, moof + dataOffset + sets.length), sets);
      expect(made.sublist(moof + dataOffset + sets.length), segment.sublist(moof + dataOffset));
      // The media box grown to match.
      expect(
        d.getUint32(moof + dataOffset - 8),
        ByteData.sublistView(segment).getUint32(moof + dataOffset - 8) + sets.length,
      );
    });

    test('not when the pictures\' times are counted differently, or the start piece is odd', () {
      final other = initOf(track: 2, timescale: 24000, sps: _spsHigh);
      expect(restyleSegment(segment, other, low), isNull);
      expect(restyleSegment(segment, Uint8List(64), low), isNull);
      // Not an MP4 fragment at all.
      expect(restyleSegment(Uint8List(5000), high, low), isNull);
    });
  });

  test('fragmented MP4 steps to a sharper picture when the speed allows', () async {
    final host = await Fmp4Host.start();
    addTearDown(host.close);
    final lane = await FastLane.shared.wrapHls(
      host.url,
      const {},
      hint: const StreamHint(bitsPerSecond: 1000000),
    );
    expect(lane, isNot(host.url));
    FastLane.shared.keepOnly(lane);
    final list = await textOf(addresses(await textOf(lane)).single);
    final segments = addresses(list);
    // The player keeps the softer picture's start piece.
    final map = RegExp(r'#EXT-X-MAP:URI="([^"]+)"').firstMatch(list)![1]!;
    expect(await readAll(map), host.init(0));
    expect(await readAll(segments[0]), host.segment(0, 0));
    await Future<void>.delayed(const Duration(seconds: 10));
    expect(FastLane.shared.pictures.single, (500000, 5000000));
    // Past what was fetched before the step: the sharper picture's segment, made to fit.
    final got = await readAll(segments[50]);
    expect(got, restyleSegment(host.segment(1, 50), host.init(1), host.init(0)));
  }, timeout: const Timeout(Duration(seconds: 40)));

  test('pictures that can\'t stand in for each other aren\'t stepped between', () async {
    final host = await Fmp4Host.start(highTimescale: 24000);
    addTearDown(host.close);
    final lane = await FastLane.shared.wrapHls(
      host.url,
      const {},
      hint: const StreamHint(bitsPerSecond: 1000000),
    );
    FastLane.shared.keepOnly(lane);
    final segments = addresses(await textOf(addresses(await textOf(lane)).single));
    expect(await readAll(segments[0]), host.segment(0, 0));
    await Future<void>.delayed(const Duration(seconds: 10));
    expect(FastLane.shared.pictures.single, (500000, 500000));
    expect(await readAll(segments[50]), host.segment(0, 50));
  }, timeout: const Timeout(Duration(seconds: 40)));
}
