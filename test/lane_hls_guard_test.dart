// HLS and DASH through the fast lane, when a stream or a host misbehaves: addresses that aren't
// on the web, lists that claim millions of segments, a stream table cut short, the player
// asking for what isn't there, a live stream whose start piece changes with every list, a host
// that refuses past a few at once, a seek that lets go of a sharper picture's segments before
// they arrive. Nothing here reaches the internet.
import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/fast_lane.dart';

import 'fake_hosts.dart';

List<String> addresses(String list) => [
  for (final l in list.split('\n'))
    if (l.trim().isNotEmpty && !l.startsWith('#')) l.trim(),
];

String? uriIn(String list, String tag) {
  final line = list.split('\n').where((l) => l.startsWith(tag)).firstOrNull;
  return line == null ? null : RegExp(r'URI="([^"]*)"').firstMatch(line)?[1];
}

Future<String> textOf(String url) async => String.fromCharCodes(await readAll(url));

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

// A host answering each path with what [answer] gives: text (a list), bytes, or a status.
class Host {
  Host._(this.server);

  static Future<Host> start(FutureOr<Object?> Function(HttpRequest r) answer) async {
    final server = await HttpServer.bind('127.0.0.1', 0);
    final host = Host._(server);
    server.listen((r) async {
      host.asked.add(r.uri.toString());
      host.open++;
      host.most = max(host.most, host.open);
      try {
        final got = await answer(r);
        if (got is int) {
          r.response.statusCode = got;
        } else if (got is String) {
          r.response.write(got);
        } else if (got is Uint8List) {
          r.response
            ..contentLength = got.length
            ..add(got);
        } else {
          r.response.statusCode = 404;
        }
        await r.response.close();
      } on Object {
        // The reader let go.
      } finally {
        host.open--;
      }
    });
    return host;
  }

  final HttpServer server;
  final asked = <String>[];
  int open = 0, most = 0;

  String at(String path) => 'http://127.0.0.1:${server.port}/$path';
  Future<void> close() => server.close(force: true);
}

String vod(int count, {String head = '', String Function(int i)? name}) {
  final b = StringBuffer('#EXTM3U\n#EXT-X-TARGETDURATION:2\n$head');
  for (var i = 0; i < count; i++) {
    b.writeln('#EXTINF:2.0,\n${name?.call(i) ?? 's$i.ts'}');
  }
  b.writeln('#EXT-X-ENDLIST');
  return '$b';
}

void main() {
  tearDown(() {
    FastLane.shared.release();
    FastLane.forgetHosts();
  });

  test('a stream table cut short at the end of what came is passed over', () {
    // The programme table, then the stream table's packet with its pointer set so the table's
    // head runs past the packet's end: read as far as the programme info length, it would read
    // past the bytes.
    final b = Uint8List.fromList(tsSegment(4000, 1).sublist(0, 376));
    b[192] = 174;
    b[367] = 0x02;
    expect(() => tsStreams(b), returnsNormally);
    expect(tsStreams(b), isNull);
  });

  group('addresses off the web', () {
    test('a start piece on this device or in a data: address: the stream plays directly', () async {
      for (final map in ['file:///etc/passwd', 'data:video/mp4;base64,AAAA']) {
        final host = await Host.start(
          (r) => r.uri.path == '/list.m3u8' ? vod(4, head: '#EXT-X-MAP:URI="$map"\n') : null,
        );
        addTearDown(host.close);
        final url = host.at('list.m3u8');
        expect(await FastLane.shared.wrapHls(url, const {}), url, reason: map);
      }
      expect(FastLane.shared.films, 0);
    });

    test('a sound track on this device in the main list: the stream plays directly', () async {
      final host = await Host.start(
        (r) => switch (r.uri.path) {
          '/main.m3u8' =>
            '#EXTM3U\n'
                '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="x",DEFAULT=YES,URI="file:///x.m3u8"\n'
                '#EXT-X-STREAM-INF:BANDWIDTH=800000,AUDIO="a"\nv.m3u8\n',
          '/v.m3u8' => vod(4),
          _ => null,
        },
      );
      addTearDown(host.close);
      final url = host.at('main.m3u8');
      expect(await FastLane.shared.wrapHls(url, const {}), url);
    });

    test('an address that doesn\'t read: the stream plays directly', () async {
      final host = await Host.start(
        (r) => r.uri.path == '/list.m3u8'
            ? vod(3, name: (i) => i == 1 ? 'http://[::1' : 's$i.ts')
            : null,
      );
      addTearDown(host.close);
      final url = host.at('list.m3u8');
      expect(await FastLane.shared.wrapHls(url, const {}), url);
    });

    test('a live list that turns to one on this device is refused, not passed on', () async {
      var read = 0;
      final host = await Host.start((r) {
        if (r.uri.path != '/live.m3u8') return Uint8List(1000);
        read++;
        return '#EXTM3U\n#EXT-X-TARGETDURATION:2\n#EXT-X-MEDIA-SEQUENCE:$read\n'
            '#EXTINF:2,\n${read > 1 ? 'file:///x' : 'l$read'}.ts\n#EXTINF:2,\nl${read + 1}.ts\n';
      });
      addTearDown(host.close);
      final lane = await FastLane.shared.wrapHls(host.at('live.m3u8'), const {});
      expect(lane, isNot(host.at('live.m3u8')));
      expect(await textOf(lane), isNot(contains('file:')));
      expect(await statusOf(lane), HttpStatus.badGateway);
    });
  });

  test('the player asking for a list, segment or start piece that isn\'t there hears so', () async {
    final host = await Host.start(
      (r) => r.uri.path == '/list.m3u8'
          ? vod(4, head: '#EXT-X-MAP:URI="init.mp4"\n')
          : Uint8List(2000),
    );
    addTearDown(host.close);
    final lane = await FastLane.shared.wrapHls(host.at('list.m3u8'), const {});
    final list = await textOf(lane);
    final base = lane.substring(0, lane.indexOf('/m/'));
    for (final path in ['l/-1/x.m3u8', 's/-1/0/x.ts', 's/0/-3/x.ts', 'i/0/-1/x.mp4', 'i/0/9/x']) {
      expect(await statusOf('$base/$path'), HttpStatus.notFound, reason: path);
    }
    // What is there still comes.
    expect(await readAll(uriIn(list, '#EXT-X-MAP:')!), Uint8List(2000));
  });

  group('DASH', () {
    late StreamHost host;
    setUp(() async => host = await StreamHost.start());
    tearDown(() => host.close());

    String mpd(String template) =>
        '''<?xml version="1.0"?>
<MPD xmlns="urn:mpeg:dash:schema:mpd:2011" type="static" mediaPresentationDuration="PT100000H">
  <Period><AdaptationSet mimeType="video/mp4">$template
    <Representation id="v" bandwidth="900000"/>
  </AdaptationSet></Period>
</MPD>''';

    test('a list that claims millions of segments plays directly, at once', () async {
      host.dash['repeat.mpd'] = mpd(
        '<SegmentTemplate timescale="1" media="\$Number\$.m4s">'
        '<SegmentTimeline><S t="0" d="4" r="9000000000000000000"/></SegmentTimeline>'
        '</SegmentTemplate>',
      );
      host.dash['tiny.mpd'] = mpd(
        '<SegmentTemplate timescale="1000" duration="1" media="\$Number\$.m4s"/>',
      );
      host.dash['zero.mpd'] = mpd(
        '<SegmentTemplate timescale="1" media="\$Number\$.m4s">'
        '<SegmentTimeline><S t="0" d="0" r="-1"/></SegmentTimeline></SegmentTemplate>',
      );
      final clock = Stopwatch()..start();
      for (final name in ['repeat', 'tiny', 'zero']) {
        expect(await FastLane.shared.wrapHls(host.mpd(name), const {}), host.mpd(name));
      }
      expect(clock.elapsed, lessThan(const Duration(seconds: 5)));
    });

    test('pictures with no start piece aren\'t stepped between: the list isn\'t asked again '
        'as one of theirs', () async {
      host.dash['bare.mpd'] = '''<?xml version="1.0"?>
<MPD xmlns="urn:mpeg:dash:schema:mpd:2011" type="static" mediaPresentationDuration="PT40S">
  <Period><AdaptationSet mimeType="video/mp4">
    <SegmentTemplate timescale="1" duration="4" startNumber="0" media="\$RepresentationID\$-\$Number\$.ts"/>
    <Representation id="a" bandwidth="500000" height="360"/>
    <Representation id="b" bandwidth="900000" height="720"/>
  </AdaptationSet></Period>
</MPD>''';
      for (final rep in ['a', 'b']) {
        for (var i = 0; i < 10; i++) {
          host.dash['$rep-$i.ts'] = tsSegment(20000, i);
        }
      }
      final lane = await FastLane.shared.wrapHls(host.mpd('bare'), const {});
      FastLane.shared.keepOnly(lane);
      final segments = addresses(await textOf(addresses(await textOf(lane)).single));
      expect(await readAll(segments[0]), tsSegment(20000, 0));
      expect(await readAll(segments[1]), tsSegment(20000, 1));
      await Future<void>.delayed(const Duration(seconds: 7));
      expect(host.asked.where((a) => a == '/bare.mpd'), hasLength(1));
    }, timeout: const Timeout(Duration(seconds: 30)));
  });

  test(
    'a live stream whose start piece changes with every list keeps only those in force',
    () async {
      var read = 0;
      final host = await Host.start((r) {
        if (r.uri.path == '/live.m3u8') {
          read++;
          final b = StringBuffer(
            '#EXTM3U\n#EXT-X-TARGETDURATION:2\n#EXT-X-MEDIA-SEQUENCE:$read\n'
            '#EXT-X-MAP:URI="init.mp4?t=$read"\n',
          );
          for (var i = read; i < read + 3; i++) {
            b.write('#EXTINF:2,\nl$i.m4s\n');
          }
          return '$b';
        }
        return Uint8List(r.uri.path == '/init.mp4' ? 700 : 20000);
      });
      addTearDown(host.close);
      final lane = await FastLane.shared.wrapHls(host.at('live.m3u8'), const {});
      final first = await textOf(lane);
      final start = uriIn(first, '#EXT-X-MAP:')!;
      expect(await readAll(start), Uint8List(700));
      // Only the start piece the player starts at was fetched ahead.
      expect(host.asked.where((a) => a.startsWith('/init.mp4')), hasLength(1));
      // Twenty lists later, the first start piece is long out of force and let go.
      for (var i = 0; i < 20; i++) {
        final list = await textOf(lane);
        await readAll(addresses(list).last);
      }
      expect(await statusOf(start), HttpStatus.notFound);
      final now = await textOf(lane);
      expect(await readAll(uriIn(now, '#EXT-X-MAP:')!), Uint8List(700));
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );

  test('a host that refuses past two at once: fewer at once from it, as long as it said to '
      'wait', () async {
    final host = await Host.start((r) async {
      if (r.uri.path == '/list.m3u8') return vod(30);
      // (This request is counted in [open].)
      if (busy(r)) {
        r.response.headers.set('retry-after', '1');
        return 429;
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
      return tsSegment(20000, int.parse(r.uri.path.substring(2).split('.').first));
    });
    addTearDown(host.close);
    hostOpen = () => host.open;
    final lane = await FastLane.shared.wrapHls(host.at('list.m3u8'), const {});
    FastLane.shared.keepOnly(lane);
    final segments = addresses(await textOf(lane));
    for (var i = 0; i < 12; i++) {
      expect(await readAll(segments[i]), tsSegment(20000, i), reason: '$i');
    }
    // Refused once or twice as the lane found the host's most, then not again.
    expect(refused, lessThanOrEqualTo(3));
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('a seek lets go of what was fetched ahead at once, and keeps to the host\'s most', () async {
    final client = SlowClient(vod(100));
    LaneNet.test = (_) => client;
    addTearDown(() => LaneNet.test = null);
    final lane = await FastLane.shared.wrapHls('http://hls.test/list.m3u8', const {});
    FastLane.shared.keepOnly(lane);
    final segments = addresses(await textOf(lane));
    expect(await readAll(segments[0]), SlowClient.bytes(0));
    await Future<void>.delayed(const Duration(milliseconds: 200));
    client.most = client.open;
    // A seek far on, while the next few are on their way: those are let go at once, rather
    // than held until the host answers, beside the ones from where the player is now.
    expect(await readAll(segments[60]), SlowClient.bytes(60));
    expect(client.most, lessThanOrEqualTo(5));
    expect(client.aborted, greaterThan(0));
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('a seek that lets go of a sharper picture\'s segments before any came doesn\'t rule that '
      'picture out', () async {
    var slow = false;
    final host = await Host.start((r) async {
      final path = r.uri.path;
      if (path == '/main.m3u8') {
        return '#EXTM3U\n'
            '#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360\nv0/list.m3u8\n'
            '#EXT-X-STREAM-INF:BANDWIDTH=2000000,RESOLUTION=1280x720\nv1/list.m3u8\n';
      }
      if (path.endsWith('list.m3u8')) return vod(200);
      final m = RegExp(r'^/v(\d)/s(\d+)\.ts$').firstMatch(path);
      if (m == null) return null;
      final v = int.parse(m[1]!), i = int.parse(m[2]!);
      if (slow && v == 1) await Future<void>.delayed(const Duration(milliseconds: 1500));
      return tsSegment(v == 0 ? 200000 : 500000, i * 2 + v);
    });
    addTearDown(host.close);
    final lane = await FastLane.shared.wrapHls(
      host.at('main.m3u8'),
      const {},
      hint: const StreamHint(bitsPerSecond: 1000000),
    );
    FastLane.shared.keepOnly(lane);
    final list = addresses(await textOf(addresses(await textOf(lane)).single));
    await readAll(list[0]);
    await Future<void>.delayed(const Duration(seconds: 10));
    expect(FastLane.shared.pictures.single, (800000, 2000000), reason: 'stepped up');
    // The sharper picture's host slow to answer: the player seeks, and seeks again before any
    // of the segments fetched for the first seek came.
    slow = true;
    unawaited(readAll(list[100]).then<void>((_) {}, onError: (Object _) {}));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    unawaited(readAll(list[150]).then<void>((_) {}, onError: (Object _) {}));
    await Future<void>.delayed(const Duration(seconds: 3));
    slow = false;
    expect(FastLane.shared.pictures.single, (800000, 2000000), reason: 'still the sharper one');
    expect('${await readAll(list[180])}', '${tsSegment(500000, 180 * 2 + 1)}');
  }, timeout: const Timeout(Duration(seconds: 60)));
}

// For the refusing host: how many are open on it now, and how many it refused.
int Function() hostOpen = () => 0;
int refused = 0;

bool busy(HttpRequest r) {
  if (hostOpen() <= 2) return false;
  refused++;
  return true;
}

// A host in memory whose segments each take a second to start coming: counts the requests open
// (until their answer is all here, or they're stopped).
class SlowClient implements LaneClient {
  SlowClient(this.list);

  final String list;
  int open = 0, most = 0, aborted = 0;

  static Uint8List bytes(int i) => tsSegment(20000, i);

  @override
  Future<LaneRequest> getUrl(Uri uri) async => _SlowRequest(this, uri);
}

class _SlowRequest implements LaneRequest {
  _SlowRequest(this.client, this.uri);

  final SlowClient client;
  final Uri uri;
  bool _aborted = false, _counted = false;
  final _stop = Completer<void>();

  void _done() {
    if (!_counted) return;
    _counted = false;
    client.open--;
  }

  @override
  void set(String name, String value) {}

  @override
  void abort([Object? error]) {
    if (_aborted) return;
    _aborted = true;
    client.aborted++;
    _done();
    if (!_stop.isCompleted) _stop.complete();
  }

  @override
  Future<LaneResponse> close() async {
    _counted = true;
    client.open++;
    client.most = max(client.most, client.open);
    final Uint8List body;
    if (uri.path.endsWith('.m3u8')) {
      body = Uint8List.fromList(client.list.codeUnits);
    } else {
      await Future.any([Future<void>.delayed(const Duration(seconds: 1)), _stop.future]);
      body = SlowClient.bytes(int.parse(uri.path.split('/').last.substring(1).split('.').first));
    }
    if (_aborted) throw const HttpException('Aborted');
    final out = StreamController<List<int>>();
    out
      ..onListen = () {
        out.add(body);
        unawaited(out.close());
        _done();
      }
      ..onCancel = _done;
    return _SlowResponse(out.stream, body.length);
  }
}

class _SlowResponse extends LaneResponse {
  _SlowResponse(super.stream, this.contentLength);

  @override
  final int contentLength;
  @override
  int get statusCode => 200;
  @override
  String? header(String name) => null;
  @override
  ContentType? get contentType => null;
  @override
  List<Cookie> get cookies => const [];
  @override
  Uri? get movedTo => null;
  @override
  bool get packed => false;
}
