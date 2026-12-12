// Hosts on this device for the fast lane's tests: nothing in them reaches the internet. Each can
// cap every connection, or the whole host, to a speed, and counts what it was asked for. Some
// behave as awkward real hosts do: slow to send the first byte, sending every part through a
// redirect, compressing a range when asked, going quiet in the middle of one, or refusing more
// than a few connections at once.
import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:watcher/player/fast_lane.dart';
import 'package:watcher/player/lane_worker.dart';

// The address to play for a copy, as the tests ask for it: the lane's own when it takes the
// copy, the copy's when it can't help (FastLane.open's, without what the host said).
extension LaneAddress on FastLane {
  Future<String> wrap(
    String url,
    Map<String, String> headers, {
    List<({String url, Map<String, String> headers})> mirrors = const [],
    ({int total, String? type})? known,
    double? resume,
  }) async => (await open(url, headers, mirrors: mirrors, known: known, resume: resume)).address;
}

// As [LaneAddress], through the lane's own thread (Lane.open).
extension ThreadAddress on Lane {
  Future<String> wrap(
    String url,
    Map<String, String> headers, {
    List<({String url, Map<String, String> headers})> mirrors = const [],
    ({int total, String? type})? known,
    double? resume,
  }) async => (await open(url, headers, mirrors: mirrors, known: known, resume: resume)).address;
}

// The byte at [i] of a made-up film, so a long one needn't be held in memory.
int filmByte(int i) => (i * 31 + 7) % 251;

// The film repeats every 251 bytes, so any stretch is a view of this, made once.
final _pattern = Uint8List.fromList([for (var i = 0; i < 251 + 256 * 1024; i++) filmByte(i)]);

Uint8List filmBytes(int from, int to) {
  if (to - from <= 256 * 1024) {
    return Uint8List.sublistView(_pattern, from % 251, from % 251 + to - from);
  }
  return Uint8List.fromList([for (var i = from; i < to; i++) filmByte(i)]);
}

// The start of an MKV whose table (SeekHead) says its index (Cues) is [cues] bytes into the
// file, then the first cluster of pictures. [id] names what the table points to.
Uint8List mkvStart(int cues, {int id = 0x1C53BB6B}) {
  List<int> four(int n) => [n >> 24 & 0xff, n >> 16 & 0xff, n >> 8 & 0xff, n & 0xff];
  final header = [0x1A, 0x45, 0xDF, 0xA3, 0x84, 0x42, 0x86, 0x81, 0x01];
  final segment = [0x18, 0x53, 0x80, 0x67, 0x01, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF];
  final start = header.length + segment.length;
  // Seek: the name of what it points to (SeekID) and its place in the Segment (SeekPosition).
  final entry = [0x53, 0xAB, 0x84, ...four(id), 0x53, 0xAC, 0x84, ...four(cues - start)];
  final seek = [0x4D, 0xBB, 0x80 | entry.length, ...entry];
  final table = [0x11, 0x4D, 0x9B, 0x74, 0x80 | seek.length, ...seek];
  final cluster = [0x1F, 0x43, 0xB6, 0x75, 0x84, 0, 0, 0, 0];
  return Uint8List.fromList([...header, ...segment, ...table, ...cluster]);
}

class FakeHost {
  FakeHost._(this.server, this.length, this.bytes);

  // [perConnection] and [perHost] are bytes a second; null for as fast as it goes. [bytes] is the
  // file's own content; without it, [filmByte] for [length] bytes.
  static Future<FakeHost> start({
    Uint8List? bytes,
    int? length,
    int? perConnection,
    int? perHost,
    String type = 'video/mp4',
    Duration firstByte = Duration.zero,
    bool redirect = false,
    bool gzip = false,
    int? stallAt,
    Duration stallFor = const Duration(seconds: 20),
    int? limit,
    bool hangUps = true,
  }) async {
    final server = await HttpServer.bind('127.0.0.1', 0);
    final host = FakeHost._(server, bytes?.length ?? length!, bytes)
      ..perConnection = perConnection
      ..perHost = perHost
      ..type = type
      ..firstByte = firstByte
      ..redirect = redirect
      ..gzip = gzip
      ..stallAt = stallAt
      ..stallFor = stallFor
      ..limit = limit
      ..hangUps = hangUps;
    server.autoCompress = false;
    server.listen(host._answer);
    return host;
  }

  final HttpServer server;
  final int length;
  final Uint8List? bytes;
  int? perConnection, perHost;
  String type = 'video/mp4';
  // Waited before every answer, as a far host or one slow to find the file does.
  Duration firstByte = Duration.zero;
  // Every address is sent on to another (/r/...), as debrid hosts do for every part.
  bool redirect = false;
  // The addresses sent on to have expired: they answer 403 until the host's own is asked again.
  bool expired = false;
  int forbidden = 0;
  // The next this many ranges asked for are answered 403, as a host does whose link expired, with
  // [forbidBody] when that's set (pixeldrain says why in JSON: a captcha, a limit reached).
  int forbidNext = 0;
  String? forbidBody;
  // A range asked for with "Accept-Encoding: gzip" comes compressed, as some hosts do.
  bool gzip = false;
  // The first answer that reaches this byte goes quiet there for [stallFor].
  int? stallAt;
  Duration stallFor = const Duration(seconds: 20);
  // More answers at once than this are refused with [limitStatus] (503, or 429 as some hosts
  // say it, or 403 as pixeldrain does), with [retryAfter] when that's set, and [limitBody].
  int? limit;
  int limitStatus = 503;
  String? limitBody;
  // The next this many ranges asked for are answered 429 (too many), saying to wait
  // [retryAfter] seconds when that's set.
  int tooManyNext = 0;
  int? retryAfter;
  // Stops sending when the reader hangs up, as a real host does. dart:io's server doesn't hear
  // that on its own, and would go on "sending" to no one, so the answer's body goes straight
  // onto the connection, which then isn't kept for the next request.
  bool hangUps = true;
  // Requests at once now and at most, requests in all, bytes sent, connections seen (by the
  // port they came from), and the start of every range asked for.
  int open = 0, most = 0, requests = 0, sent = 0;
  // Redirects sent, answers compressed, answers that went quiet, answers refused.
  int redirects = 0, gzipped = 0, stalls = 0, refused = 0;
  final ports = <int>{};
  final starts = <int>[];
  // Bytes sent, with when, so a test can tell what was sent after a moment.
  final log = <(DateTime, int, int)>[];
  DateTime _next = DateTime.now();

  String url([String name = 'film.mp4']) => 'http://127.0.0.1:${server.port}/$name';

  Future<void> close() => server.close(force: true);

  Uint8List slice(int from, int to) =>
      bytes != null ? Uint8List.sublistView(bytes!, from, to) : filmBytes(from, to);

  // Bytes of the film sent since [when] from ranges starting before [below].
  int sentSince(DateTime when, {int below = 1 << 62}) =>
      log.where((e) => e.$1.isAfter(when) && e.$2 < below).fold(0, (n, e) => n + e.$3);

  Future<void> _answer(HttpRequest request) async {
    requests++;
    ports.add(request.connectionInfo?.remotePort ?? 0);
    final response = request.response;
    if (firstByte > Duration.zero) await Future<void>.delayed(firstByte);
    if (redirect && request.uri.path.startsWith('/r/') && expired) {
      forbidden++;
      response.statusCode = 403;
      await response.close();
      return;
    }
    if (forbidNext > 0 && request.headers.value('range') != null) {
      forbidNext--;
      forbidden++;
      response.statusCode = 403;
      if (forbidBody case final body?) {
        response.headers.contentType = ContentType.json;
        response.write(body);
      }
      await response.close();
      return;
    }
    if (tooManyNext > 0 && request.headers.value('range') != null) {
      tooManyNext--;
      refused++;
      response.statusCode = 429;
      if (retryAfter != null) response.headers.set('retry-after', '$retryAfter');
      await response.close();
      return;
    }
    if (redirect && !request.uri.path.startsWith('/r/')) {
      redirects++;
      expired = false;
      response
        ..statusCode = 302
        ..headers.set('location', '/r${request.uri.path}');
      await response.close();
      return;
    }
    if (limit != null && open >= limit!) {
      refused++;
      response.statusCode = limitStatus;
      if (retryAfter != null) response.headers.set('retry-after', '$retryAfter');
      if (limitBody case final body?) {
        response.headers.contentType = ContentType.json;
        response.write(body);
      }
      await response.close();
      return;
    }
    var from = 0, to = length - 1;
    final m = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(request.headers.value('range') ?? '');
    if (m != null) {
      from = int.parse(m[1]!);
      if (m[2]!.isNotEmpty) to = min(int.parse(m[2]!), length - 1);
      response
        ..statusCode = 206
        ..headers.set('content-range', 'bytes $from-$to/$length');
    }
    starts.add(from);
    response.headers.contentType = ContentType.parse(type);
    open++;
    most = max(most, open);
    try {
      final encoding = request.headers.value('accept-encoding') ?? '';
      if (gzip && encoding.contains('gzip')) {
        // The whole range compressed at once: the length said is the compressed one.
        gzipped++;
        final packed = GZipCodec(level: 1).encode(slice(from, to + 1));
        response.headers.set('content-encoding', 'gzip');
        response.contentLength = packed.length;
        await _wait(packed.length);
        response.add(packed);
        sent += to - from + 1;
        await response.close();
        return;
      }
      response.contentLength = to - from + 1;
      IOSink out = response;
      var gone = false;
      if (hangUps) {
        response.persistentConnection = false;
        final socket = await response.detachSocket();
        void left([Object? _]) => gone = true;
        unawaited(socket.done.then(left, onError: left));
        socket.listen(null, onDone: left, onError: left, cancelOnError: true);
        out = socket;
      }
      const chunk = 64 * 1024;
      final stall = stallAt;
      for (var at = from; at <= to && !gone; at += chunk) {
        var end = min(at + chunk, to + 1);
        if (stall != null && at <= stall && stall < end) {
          end = max(at + 1, stall);
          stallAt = null;
          stalls++;
          out.add(slice(at, end));
          sent += end - at;
          await out.flush();
          await Future<void>.delayed(stallFor);
          at = end - chunk;
          continue;
        }
        await _wait(end - at);
        if (gone) break;
        out.add(slice(at, end));
        sent += end - at;
        log.add((DateTime.now(), from, end - at));
        await out.flush();
      }
      await out.close();
      if (out is Socket) out.destroy();
    } on Object {
      // The reader let go.
    } finally {
      open--;
    }
  }

  // Holds a chunk back as long as the caps say.
  Future<void> _wait(int n) async {
    var wait = Duration.zero;
    if (perConnection case final speed?) {
      wait = Duration(microseconds: n * 1000000 ~/ speed);
    }
    if (perHost case final speed?) {
      final now = DateTime.now();
      final slot = _next.isAfter(now) ? _next : now;
      _next = slot.add(Duration(microseconds: n * 1000000 ~/ speed));
      final until = _next.difference(now);
      if (until > wait) wait = until;
    }
    if (wait > Duration.zero) await Future<void>.delayed(wait);
  }
}

// Reads [url] whole, or the range asked for.
Future<Uint8List> readAll(
  String url, {
  String? range,
  Map<String, String> headers = const {},
}) async {
  final http = HttpClient();
  try {
    final request = await http.getUrl(Uri.parse(url));
    headers.forEach(request.headers.set);
    if (range != null) request.headers.set('range', range);
    final response = await request.close();
    final bytes = BytesBuilder(copy: false);
    await response.forEach(bytes.add);
    return bytes.takeBytes();
  } finally {
    http.close(force: true);
  }
}

// Reads [url] from byte [from] until [count] bytes are in, then lets go, as a player does when
// it seeks. How long that took, and the bytes.
Future<(Duration, Uint8List)> readSome(String url, int from, int count) async {
  final http = HttpClient();
  final clock = Stopwatch()..start();
  try {
    final request = await http.getUrl(Uri.parse(url));
    request.headers.set('range', 'bytes=$from-');
    final response = await request.close();
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response) {
      bytes.add(chunk);
      if (bytes.length >= count) break;
    }
    final got = bytes.takeBytes();
    return (clock.elapsed, Uint8List.sublistView(got, 0, min(count, got.length)));
  } finally {
    http.close(force: true);
  }
}

// Bytes a second, from reading [url] whole (or a range of it).
Future<double> speedOf(String url, {String? range}) async {
  final clock = Stopwatch()..start();
  final got = await readAll(url, range: range);
  return got.length / (clock.elapsedMicroseconds / 1e6);
}

String mbps(double bytesPerSecond) => '${(bytesPerSecond * 8 / 1e6).toStringAsFixed(0)} Mbps';

// --- HLS and DASH ---

// MPEG-TS packets as a real segment starts: the programme table (PAT), the stream table (PMT)
// naming a picture on [videoPid] and a sound on 0x101, then the picture's packets, filled with a
// pattern that differs per [seed]. [length] is rounded to whole packets.
Uint8List tsSegment(int length, int seed, {int videoPid = 0x100, int videoType = 0x1b}) {
  final packets = max(3, length ~/ 188);
  final out = Uint8List(packets * 188);
  void header(int at, int pid, {bool start = false}) {
    out[at] = 0x47;
    out[at + 1] = (start ? 0x40 : 0) | (pid >> 8) & 0x1f;
    out[at + 2] = pid & 0xff;
    out[at + 3] = 0x10;
  }

  // PAT: programme 1 at PID 0x1000.
  header(0, 0, start: true);
  out.setAll(4, [0, 0x00, 0xb0, 13, 0, 1, 0xc1, 0, 0, 0, 1, 0xf0, 0x00, 0, 0, 0, 0]);
  for (var i = 21; i < 188; i++) {
    out[i] = 0xff;
  }
  // PMT: the picture and the sound.
  header(188, 0x1000, start: true);
  final pmt = [
    0,
    0x02,
    0xb0,
    23,
    0,
    1,
    0xc1,
    0,
    0,
    0xe0 | (videoPid >> 8),
    videoPid & 0xff,
    0xf0,
    0,
    videoType,
    0xe0 | (videoPid >> 8),
    videoPid & 0xff,
    0xf0,
    0,
    0x0f,
    0xe1,
    0x01,
    0xf0,
    0,
    0,
    0,
    0,
    0,
  ];
  out.setAll(192, pmt);
  for (var i = 192 + pmt.length; i < 376; i++) {
    out[i] = 0xff;
  }
  for (var p = 2; p < packets; p++) {
    final at = p * 188;
    header(at, videoPid);
    for (var i = 4; i < 188; i++) {
      out[at + i] = (p * 7 + i * 13 + seed) & 0xff;
    }
  }
  return out;
}

// A host for HLS with many pictures (variants) and sound tracks, as big services offer, and for
// DASH. Segments are real MPEG-TS starts (tsSegment), sized to each variant's bandwidth.
class StreamHost {
  StreamHost._(this.server);

  static Future<StreamHost> start({
    List<int> bandwidths = const [800000, 2000000, 5000000, 9000000],
    int sounds = 5,
    int segments = 40,
    double seconds = 4,
    int? perConnection,
    Duration firstByte = Duration.zero,
    int failOnce = -1,
    int odd = -1,
  }) async {
    final server = await HttpServer.bind('127.0.0.1', 0);
    final host = StreamHost._(server)
      ..bandwidths = bandwidths
      ..sounds = sounds
      ..segments = segments
      ..seconds = seconds
      ..perConnection = perConnection
      ..firstByte = firstByte
      ..failOnce = failOnce
      ..odd = odd;
    server.listen(host._answer);
    return host;
  }

  final HttpServer server;
  // A picture whose segments carry their streams under other numbers, so a segment of it can't
  // stand in for another picture's.
  int odd = -1;
  List<int> bandwidths = const [];
  int sounds = 0, segments = 0;
  double seconds = 4;
  int? perConnection;
  Duration firstByte = Duration.zero;
  // A segment number of the sharpest picture that fails once (500) before it's sent.
  int failOnce = -1;
  // Addresses answered 403 every time, as segments whose token expired are.
  bool Function(String path)? refuse;
  // Signed segment addresses: when set, the lists name each segment with "?t=" this, and a
  // segment asked for with any other is refused (403), as a link whose signature expired.
  int token = 0;
  // Pictures' and sounds' lists read, in all.
  int listsRead = 0;
  int open = 0, most = 0;
  final asked = <String>[];
  // Bytes of segments sent, by variant.
  final sentOf = <int, int>{};

  String get url => 'http://127.0.0.1:${server.port}/main.m3u8';
  String mpd([String name = 'template']) => 'http://127.0.0.1:${server.port}/$name.mpd';

  Future<void> close() => server.close(force: true);

  String get main {
    final b = StringBuffer('#EXTM3U\n#EXT-X-INDEPENDENT-SEGMENTS\n');
    for (var a = 0; a < sounds; a++) {
      b.writeln(
        '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",LANGUAGE="${_langs[a % _langs.length]}",'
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

  static const _langs = ['en', 'hi', 'ta', 'te', 'es', 'fr'];

  String list(String folder) {
    final b = StringBuffer(
      '#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:${seconds.ceil()}\n'
      '#EXT-X-MEDIA-SEQUENCE:0\n#EXT-X-PLAYLIST-TYPE:VOD\n',
    );
    for (var i = 0; i < segments; i++) {
      b.writeln('#EXTINF:${seconds.toStringAsFixed(3)},');
      b.writeln(token > 0 ? 's$i.ts?t=$token' : 's$i.ts');
    }
    b.writeln('#EXT-X-ENDLIST');
    return '$b';
  }

  // A segment's bytes: its variant's bandwidth times its length, in TS packets.
  Uint8List segment(String folder, int i) {
    if (folder.startsWith('a')) return tsSegment(16 * 1024, i * 3 + 1, videoPid: 0x101);
    final v = int.parse(folder.substring(1));
    return tsSegment(
      (bandwidths[v] * seconds / 8).round(),
      i * 11 + v,
      videoPid: v == odd ? 0x200 : 0x100,
    );
  }

  Future<void> _answer(HttpRequest request) async {
    final response = request.response;
    final path = request.uri.path;
    asked.add(path);
    open++;
    most = max(most, open);
    try {
      if (firstByte > Duration.zero) await Future<void>.delayed(firstByte);
      Future<void> text(String body, String type) async {
        response.headers.contentType = ContentType.parse(type);
        response.write(body);
        await response.close();
      }

      if (refuse?.call(path) ?? false) {
        response.statusCode = 403;
        return await response.close();
      }
      if (path == '/main.m3u8') return await text(main, 'application/vnd.apple.mpegurl');
      final m = RegExp(r'^/(\w+)/(list\.m3u8|s(\d+)\.ts)$').firstMatch(path);
      if (m != null && m[2] == 'list.m3u8') {
        listsRead++;
        return await text(list(m[1]!), 'application/vnd.apple.mpegurl');
      }
      if (m != null && token > 0 && request.uri.queryParameters['t'] != '$token') {
        response.statusCode = 403;
        return await response.close();
      }
      Uint8List? bytes;
      if (m != null) {
        final i = int.parse(m[3]!);
        if (m[1] == 'v${bandwidths.length - 1}' && i == failOnce) {
          failOnce = -1;
          response.statusCode = 500;
          return await response.close();
        }
        bytes = segment(m[1]!, i);
        if (m[1]!.startsWith('v')) {
          final v = int.parse(m[1]!.substring(1));
          sentOf[v] = (sentOf[v] ?? 0) + bytes.length;
        }
      } else {
        final d = dash[path.substring(1)];
        if (d is String) return await text(d, 'application/dash+xml');
        if (d is Uint8List) bytes = d;
      }
      if (bytes == null) {
        response.statusCode = 404;
        return await response.close();
      }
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
      for (var at = 0; at < bytes.length; at += chunk) {
        response.add(Uint8List.sublistView(bytes, at, min(at + chunk, bytes.length)));
        await response.flush();
        if (perConnection case final speed?) {
          await Future<void>.delayed(Duration(microseconds: chunk * 1000000 ~/ speed));
        }
      }
      await response.close();
    } on Object {
      // The reader let go.
    } finally {
      open--;
    }
  }

  // DASH files by name: MPDs (text) and media (bytes). Filled by [addDash].
  final dash = <String, Object>{};

  // Bytes for a DASH segment of representation [rep], number [n].
  static Uint8List dashBytes(String rep, int n, [int length = 40000]) {
    final seed = rep.codeUnits.fold(n * 17, (a, c) => a * 31 + c) & 0xff;
    return Uint8List.fromList([for (var i = 0; i < length; i++) (i * 13 + seed) % 251]);
  }

  // Three MPDs: one of numbered segments from a template with a timeline, two periods of
  // template segments counted by duration, and one file per track indexed by its sidx box.
  void addDash() {
    // Numbered, with a timeline: 8 segments of 4 s (one repeat entry), two pictures, two sounds.
    dash['template.mpd'] = '''<?xml version="1.0"?>
<MPD xmlns="urn:mpeg:dash:schema:mpd:2011" type="static" mediaPresentationDuration="PT32S">
  <Period id="1">
    <AdaptationSet contentType="video" mimeType="video/mp4">
      <SegmentTemplate timescale="1000" initialization="\$RepresentationID\$/init.mp4"
          media="\$RepresentationID\$/\$Number%03d\$.m4s" startNumber="1">
        <SegmentTimeline><S t="0" d="4000" r="7"/></SegmentTimeline>
      </SegmentTemplate>
      <Representation id="v1" bandwidth="1000000" width="1280" height="720" codecs="avc1.64001f"/>
      <Representation id="v2" bandwidth="4000000" width="1920" height="1080" codecs="avc1.640028"/>
    </AdaptationSet>
    <AdaptationSet contentType="audio" mimeType="audio/mp4" lang="en">
      <SegmentTemplate timescale="1000" initialization="\$RepresentationID\$/init.mp4"
          media="\$RepresentationID\$/\$Time\$.m4s">
        <SegmentTimeline><S t="0" d="4000" r="7"/></SegmentTimeline>
      </SegmentTemplate>
      <Representation id="en" bandwidth="128000" codecs="mp4a.40.2"/>
    </AdaptationSet>
    <AdaptationSet contentType="audio" mimeType="audio/mp4" lang="hi">
      <SegmentTemplate timescale="1000" initialization="\$RepresentationID\$/init.mp4"
          media="\$RepresentationID\$/\$Time\$.m4s">
        <SegmentTimeline><S t="0" d="4000" r="7"/></SegmentTimeline>
      </SegmentTemplate>
      <Representation id="hi" bandwidth="128000" codecs="mp4a.40.2"/>
    </AdaptationSet>
  </Period>
</MPD>''';
    for (final rep in ['v1', 'v2', 'en', 'hi']) {
      dash['$rep/init.mp4'] = dashBytes(rep, -1, 700);
      for (var i = 0; i < 8; i++) {
        dash[rep.startsWith('v')
            ? '$rep/${(i + 1).toString().padLeft(3, '0')}.m4s'
            : '$rep/${i * 4000}.m4s'] = dashBytes(
          rep,
          i,
        );
      }
    }
    // Two periods, segments counted from a duration.
    dash['periods.mpd'] = '''<?xml version="1.0"?>
<MPD xmlns="urn:mpeg:dash:schema:mpd:2011" type="static" mediaPresentationDuration="PT20S">
  <BaseURL>p/</BaseURL>
  <Period id="a" duration="PT8S">
    <AdaptationSet mimeType="video/mp4">
      <SegmentTemplate timescale="1" duration="4" startNumber="0" initialization="a-init.mp4" media="a-\$Number\$.m4s"/>
      <Representation id="x" bandwidth="900000" height="720"/>
    </AdaptationSet>
  </Period>
  <Period id="b" duration="PT12S">
    <AdaptationSet mimeType="video/mp4">
      <SegmentTemplate timescale="1" duration="4" startNumber="0" initialization="b-init.mp4" media="b-\$Number\$.m4s"/>
      <Representation id="x" bandwidth="900000" height="720"/>
    </AdaptationSet>
  </Period>
</MPD>''';
    dash['p/a-init.mp4'] = dashBytes('a', -1, 500);
    dash['p/b-init.mp4'] = dashBytes('b', -1, 500);
    for (var i = 0; i < 2; i++) {
      dash['p/a-$i.m4s'] = dashBytes('a', i);
    }
    for (var i = 0; i < 3; i++) {
      dash['p/b-$i.m4s'] = dashBytes('b', i);
    }
    // One file per track, its segments found from the sidx box.
    final sizes = [30000, 31000, 29000, 30500];
    final init = dashBytes('s', -1, 800);
    final sidx = sidxBox(sizes, timescale: 1000, duration: 4000);
    final body = BytesBuilder()
      ..add(init)
      ..add(sidx);
    for (final (i, n) in sizes.indexed) {
      body.add(dashBytes('s', i, n));
    }
    dash['single/film.mp4'] = body.takeBytes();
    dash['single.mpd'] =
        '''<?xml version="1.0"?>
<MPD xmlns="urn:mpeg:dash:schema:mpd:2011" type="static" mediaPresentationDuration="PT16S">
  <Period>
    <AdaptationSet mimeType="video/mp4">
      <Representation id="s" bandwidth="60000" height="480">
        <BaseURL>single/film.mp4</BaseURL>
        <SegmentBase indexRange="${init.length}-${init.length + sidx.length - 1}">
          <Initialization range="0-${init.length - 1}"/>
        </SegmentBase>
      </Representation>
    </AdaptationSet>
  </Period>
</MPD>''';
    dash['locked.mpd'] = '''<?xml version="1.0"?>
<MPD xmlns="urn:mpeg:dash:schema:mpd:2011" type="static" mediaPresentationDuration="PT8S">
  <Period><AdaptationSet mimeType="video/mp4">
    <ContentProtection schemeIdUri="urn:uuid:edef8ba9-79d6-4ace-a3c8-27dcd51d21ed"/>
    <SegmentTemplate timescale="1" duration="4" media="x-\$Number\$.m4s"/>
    <Representation id="x" bandwidth="900000"/>
  </AdaptationSet></Period>
</MPD>''';
  }
}

// A version 0 sidx box: one reference per segment, each [duration] long.
Uint8List sidxBox(List<int> sizes, {required int timescale, required int duration}) {
  final b = ByteData(32 + 12 * sizes.length);
  b
    ..setUint32(0, 32 + 12 * sizes.length)
    ..setUint32(4, 0x73696478) // 'sidx'
    ..setUint32(8, 0) // version 0, no flags
    ..setUint32(12, 1) // reference ID
    ..setUint32(16, timescale)
    ..setUint32(20, 0) // earliest presentation time
    ..setUint32(24, 0) // first offset: the segments follow at once
    ..setUint16(28, 0)
    ..setUint16(30, sizes.length);
  for (final (i, n) in sizes.indexed) {
    b
      ..setUint32(32 + i * 12, n & 0x7fffffff)
      ..setUint32(36 + i * 12, duration)
      ..setUint32(40 + i * 12, 0x90000000); // starts with a SAP of type 1
  }
  return b.buffer.asUint8List();
}
