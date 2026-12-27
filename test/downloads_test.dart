// Downloads against a local host: a plain file in parts, encrypted HLS with its own sound, and
// DASH from a template. Nothing here reaches the internet.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pointycastle/export.dart';
import 'package:watcher/app.dart' show fetchAloneAllowed;
import 'package:watcher/data/save_later.dart';
import 'package:watcher/downloads/downloads.dart';
import 'package:watcher/downloads/playlists.dart';
import 'package:watcher/player/streams.dart' as s;

Uint8List encrypt(Uint8List data, Uint8List key, Uint8List iv) {
  final cipher = PaddedBlockCipherImpl(PKCS7Padding(), CBCBlockCipher(AESEngine()))
    ..init(true, PaddedBlockCipherParameters(ParametersWithIV(KeyParameter(key), iv), null));
  return cipher.process(data);
}

Uint8List filled(int length, int seed) =>
    Uint8List.fromList(List.generate(length, (i) => (i * 31 + seed) & 0xff));

void main() {
  late HttpServer server;
  late Directory folder;
  late String base;
  final film = filled(9 * 1024 * 1024 + 123, 7);
  final key = filled(16, 3);
  final pieces = [for (var i = 0; i < 4; i++) filled(5000 + i, i)];
  final sound = [for (var i = 0; i < 4; i++) filled(700 + i, 50 + i)];
  final long = filled(24 * 1024 * 1024 + 77, 11);
  final requests = <String>[];
  // How many times the key is refused before it's given.
  var keyRefusals = 0;
  // How many parts of /film.mkv end at half what they say before the rest is sent whole.
  var shortParts = 0;
  // The connections (by the port they came from) that asked for HLS, and what each request
  // asked to be compressed with.
  final hlsPorts = <int>{};
  final encodings = <String>{};
  // The first connection to ask /slow.mkv for a part, which sends it at 512 KB a second.
  int? slowPort;
  // How many times /resolve.mkv was asked, sending each request on to /land/<that many>.mkv, and
  // how many parts /land/1.mkv sends before its address expires.
  var resolves = 0;
  var landLasts = 1 << 30;
  // Part requests (not the size check) under way now, the most at once, and how many were
  // turned away as busy.
  var underway = 0, mostUnderway = 0, turnedAway = 0;
  // /badpart.mkv: the first part asked for that doesn't start the film, which fails this many
  // more times.
  int? badStart;
  var badFails = 0;
  // /tagged.mkv's ETag now, whether it changes once the size is asked, and what each part
  // request carried in If-Range.
  var tagNow = '"v1"';
  var tagChanges = false;
  final ifRanges = <String>[];
  // How many times /tok/list.m3u8 was asked, and what its last two pieces wait for.
  var tokens = 0;
  var held = Completer<void>();
  // How many times /busylist/list.m3u8 is turned away (busy, then failing) before it's given.
  var listRefusals = 0;

  // [bytes], or the part of them the request asks for, [wait] apart for every 64 KB.
  Future<void> send(HttpRequest request, Uint8List bytes, {Duration? wait}) async {
    final r = request.response;
    final range = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(request.headers.value('range') ?? '');
    var from = 0, to = bytes.length - 1;
    if (range != null) {
      from = int.parse(range[1]!);
      if (range[2]!.isNotEmpty) to = min(int.parse(range[2]!), bytes.length - 1);
      r.statusCode = 206;
      r.headers.set('content-range', 'bytes $from-$to/${bytes.length}');
    }
    r.contentLength = to - from + 1;
    try {
      for (var at = from; at <= to; at += 64 * 1024) {
        if (wait != null) await Future<void>.delayed(wait);
        r.add(Uint8List.sublistView(bytes, at, min(at + 64 * 1024, to + 1)));
        await r.flush();
      }
      await r.close();
    } on Object {
      // The download let go of the part.
    }
  }

  setUp(() async {
    requests.clear();
    keyRefusals = 0;
    shortParts = 0;
    hlsPorts.clear();
    encodings.clear();
    slowPort = null;
    resolves = 0;
    landLasts = 1 << 30;
    underway = mostUnderway = turnedAway = 0;
    badStart = null;
    badFails = 0;
    tagNow = '"v1"';
    tagChanges = false;
    ifRanges.clear();
    tokens = 0;
    held = Completer<void>();
    listRefusals = 0;
    Downloads.retryUnit = const Duration(seconds: 1);
    Downloads.syncEvery = const Duration(seconds: 10);
    Downloads.retryDelays = const [
      Duration(minutes: 1),
      Duration(minutes: 5),
      Duration(minutes: 15),
    ];
    Downloads.isDebrid = (_) => false;
    folder = await Directory.systemTemp.createTemp('watcher-downloads-');
    server = await HttpServer.bind('127.0.0.1', 0);
    base = 'http://127.0.0.1:${server.port}';
    server.listen((request) async {
      final r = request.response;
      final path = request.uri.path;
      requests.add('$path ${request.headers.value('range') ?? ''}');
      final port = request.connectionInfo!.remotePort;
      if (path.startsWith('/hls/')) hlsPorts.add(port);
      encodings.add(request.headers.value('accept-encoding') ?? '');
      if (request.headers.value('x-needed') != 'yes') {
        r.statusCode = 403;
        return r.close();
      }
      if (path == '/slow.mkv') {
        if (request.headers.value('range') != 'bytes=0-0') slowPort ??= port;
        final wait = port == slowPort ? const Duration(milliseconds: 125) : null;
        return send(request, long, wait: wait);
      }
      final sizeCheck = request.headers.value('range') == 'bytes=0-0';
      // A part request counted while it's under way.
      Future<void> counted(Future<void> Function() answer) async {
        mostUnderway = max(mostUnderway, ++underway);
        try {
          await answer();
        } finally {
          underway--;
        }
      }

      if (path == '/resolve.mkv') {
        // An add-on's link, which finds the film anew each time it's asked.
        resolves++;
        r.statusCode = 302;
        r.headers.set('location', '/land/$resolves.mkv');
        return r.close();
      }
      if (path.startsWith('/land/')) {
        if (path == '/land/1.mkv' && !sizeCheck && landLasts-- <= 0) {
          r.statusCode = 403;
          return r.close();
        }
        return send(request, long);
      }
      if (path == '/capped.mkv') {
        if (sizeCheck) return send(request, long);
        return counted(() => send(request, long, wait: const Duration(milliseconds: 5)));
      }
      if (path == '/busy.mkv') {
        // Takes two connections at once, and turns any more away for a second.
        if (sizeCheck) return send(request, long);
        if (underway >= 2) {
          turnedAway++;
          r.statusCode = 429;
          r.headers.set('retry-after', '1');
          return r.close();
        }
        return counted(() => send(request, long, wait: const Duration(milliseconds: 2)));
      }
      if (path == '/once-busy.mkv') {
        // The first part asked for is told to come back in a second.
        if (!sizeCheck && turnedAway == 0) {
          turnedAway++;
          r.statusCode = 503;
          r.headers.set('retry-after', '1');
          return r.close();
        }
        return send(request, film);
      }
      if (path == '/badpart.mkv') {
        final from = int.parse(
          RegExp(r'bytes=(\d+)-').firstMatch(request.headers.value('range') ?? 'bytes=0-')![1]!,
        );
        if (from > 0) badStart ??= from;
        if (from == badStart && badFails > 0) {
          badFails--;
          r.statusCode = 500;
          return r.close();
        }
        return send(request, long, wait: const Duration(milliseconds: 2));
      }
      if (path == '/broken.mkv') {
        if (sizeCheck) return send(request, film);
        r.statusCode = 500;
        return r.close();
      }
      if (path == '/grows.mkv') {
        // Says one size, then sends parts of a film a byte longer.
        if (sizeCheck) return send(request, film);
        return send(request, Uint8List.fromList([...film, 0]));
      }
      if (path == '/tagged.mkv') {
        r.headers.set('etag', tagNow);
        if (sizeCheck) {
          await send(request, film);
          if (tagChanges) tagNow = '"v2"';
          return;
        }
        final asked = request.headers.value('if-range');
        if (asked != null) ifRanges.add(asked);
        if (asked != null && asked != tagNow) {
          // Another film now: sent whole, as If-Range says.
          r.contentLength = film.length;
          r.add(film);
          return r.close();
        }
        return send(request, film);
      }
      if (path == '/balanced.mkv' || path == '/rebuilt.mkv') {
        // Several servers behind one name: the size comes from one, the parts from another with
        // an ETag of its own. /balanced.mkv's servers agree on when the film last changed;
        // /rebuilt.mkv's film was changed on the second since.
        r.headers.set('etag', sizeCheck ? '"a"' : '"b"');
        r.headers.set(
          'last-modified',
          !sizeCheck && path == '/rebuilt.mkv'
              ? 'Tue, 10 Nov 2026 10:00:00 GMT'
              : 'Mon, 09 Nov 2026 10:00:00 GMT',
        );
        final asked = request.headers.value('if-range');
        if (asked != null) ifRanges.add(asked);
        if (!sizeCheck && asked != null && asked != '"b"') {
          r.contentLength = film.length;
          r.add(film);
          return r.close();
        }
        return send(request, film);
      }
      if (path.startsWith('/busylist/')) {
        if (path == '/busylist/list.m3u8') {
          if (listRefusals > 0) {
            r.statusCode = listRefusals-- == 2 ? 503 : 500;
            return r.close();
          }
          r.write(
            '#EXTM3U\n${[for (var i = 0; i < 4; i++) '#EXTINF:4,\np$i.ts\n'].join()}'
            '#EXT-X-ENDLIST\n',
          );
          return r.close();
        }
        return send(request, pieces[int.parse(RegExp(r'p(\d)').firstMatch(path)![1]!)]);
      }
      if (path.startsWith('/fit/')) {
        // Four plain pieces, from a host that answers a range past a piece's end with 416.
        if (path == '/fit/list.m3u8') {
          r.write(
            '#EXTM3U\n${[for (var i = 0; i < 4; i++) '#EXTINF:4,\np$i.ts\n'].join()}'
            '#EXT-X-ENDLIST\n',
          );
          return r.close();
        }
        final bytes = pieces[int.parse(RegExp(r'p(\d)').firstMatch(path)![1]!)];
        final from = int.tryParse(
          RegExp(r'bytes=(\d+)-').firstMatch(request.headers.value('range') ?? '')?[1] ?? '',
        );
        if (from != null && from >= bytes.length) {
          r.statusCode = 416;
          r.headers.set('content-range', 'bytes */${bytes.length}');
          return r.close();
        }
        return send(request, bytes);
      }
      if (path.startsWith('/tok/')) {
        // A host that puts a fresh token in the pieces' folder each time the list is asked. The
        // last two pieces wait until they're let go.
        if (path == '/tok/list.m3u8') {
          tokens++;
          r.write(
            '#EXTM3U\n${[for (var i = 0; i < 4; i++) '#EXTINF:4,\nT$tokens/p$i.ts\n'].join()}'
            '#EXT-X-ENDLIST\n',
          );
          return r.close();
        }
        final i = int.parse(RegExp(r'p(\d)\.ts$').firstMatch(path)![1]!);
        if (i >= 2) await held.future;
        try {
          r.add(pieces[i]);
          await r.close();
        } on Object {
          // The download let go of it meanwhile.
        }
        return;
      }
      if (path.startsWith('/many/')) {
        // Many small pieces, each slow to start.
        if (path == '/many/list.m3u8') {
          r.write(
            '#EXTM3U\n${[for (var i = 0; i < 24; i++) '#EXTINF:4,\np$i.ts\n'].join()}'
            '#EXT-X-ENDLIST\n',
          );
          return r.close();
        }
        return counted(() async {
          await Future<void>.delayed(const Duration(milliseconds: 150));
          r.add(pieces[0]);
          await r.close();
        });
      }
      if (path == '/expires.mkv') {
        // Answers the size check, then the link expires.
        if (request.headers.value('range') == 'bytes=0-0') return send(request, film);
        r.statusCode = 410;
        return r.close();
      }
      if (path == '/paced.mkv') {
        // The film at 512 KB a second a connection, as a download takes it on a slow line.
        return send(request, film, wait: const Duration(milliseconds: 125));
      }
      if (path == '/limited.mkv') {
        // The whole film, slowly enough to be paused part way.
        return send(request, film, wait: const Duration(milliseconds: 20));
      }
      if (path == '/film.mkv') {
        final range = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(request.headers.value('range') ?? '');
        if (range == null) {
          r.add(film);
        } else {
          final from = int.parse(range[1]!);
          final to = range[2]!.isEmpty ? film.length - 1 : int.parse(range[2]!);
          r.statusCode = 206;
          r.headers.set('content-range', 'bytes $from-$to/${film.length}');
          if (shortParts > 0 && to > from) {
            // Closes cleanly at half, as a host that gives up does.
            shortParts--;
            r.add(film.sublist(from, from + (to - from + 1) ~/ 2));
          } else {
            r.add(film.sublist(from, to + 1));
          }
        }
      } else if (path == '/moved/list.m3u8') {
        // The list's real home is elsewhere: its pieces are found from there.
        r.statusCode = 302;
        r.headers.set('location', '/hls/high.m3u8');
      } else if (path == '/html/list.m3u8') {
        r.write('#EXTM3U\n#EXTINF:4,\n/page.mkv\n#EXT-X-ENDLIST\n');
      } else if (path == '/single-slow.mpd') {
        // A DASH track that's one whole file, slowly enough to be paused part way.
        r.write('''<?xml version="1.0"?>
<MPD type="static" mediaPresentationDuration="PT16S"><Period>
 <AdaptationSet contentType="video" mimeType="video/mp4">
  <Representation id="v" bandwidth="1"><BaseURL>limited.mkv</BaseURL></Representation>
 </AdaptationSet>
</Period></MPD>''');
      } else if (path == '/single.mpd') {
        // A DASH track that's one whole file.
        r.write('''<?xml version="1.0"?>
<MPD type="static" mediaPresentationDuration="PT16S"><Period>
 <AdaptationSet contentType="video" mimeType="video/mp4">
  <Representation id="v" bandwidth="1"><BaseURL>film.mkv</BaseURL></Representation>
 </AdaptationSet>
</Period></MPD>''');
      } else if (path == '/hls/master.m3u8') {
        r.write(
          '#EXTM3U\n'
          '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",LANGUAGE="eng",NAME="English",URI="sound-en.m3u8"\n'
          '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",LANGUAGE="hin",NAME="Hindi",URI="sound.m3u8"\n'
          '#EXT-X-STREAM-INF:BANDWIDTH=100000,AUDIO="a"\nlow.m3u8\n'
          '#EXT-X-STREAM-INF:BANDWIDTH=900000,AUDIO="a"\nhigh.m3u8\n',
        );
      } else if (path == '/hls/high.m3u8') {
        r.write(
          '#EXTM3U\n#EXT-X-MEDIA-SEQUENCE:5\n'
          '#EXT-X-KEY:METHOD=AES-128,URI="key.bin"\n'
          '${[for (var i = 0; i < 4; i++) '#EXTINF:4,\np$i.ts\n'].join()}#EXT-X-ENDLIST\n',
        );
      } else if (path == '/hls/sound.m3u8') {
        r.write(
          '#EXTM3U\n${[for (var i = 0; i < 4; i++) '#EXTINF:4,\ns$i.ts\n'].join()}#EXT-X-ENDLIST\n',
        );
      } else if (path == '/hls/key.bin') {
        if (keyRefusals > 0) {
          keyRefusals--;
          r.statusCode = 503;
        } else {
          r.add(key);
        }
      } else if (RegExp(r'^/hls/p(\d)\.ts$').hasMatch(path)) {
        final i = int.parse(RegExp(r'p(\d)').firstMatch(path)![1]!);
        final iv = Uint8List(16)..[15] = 5 + i;
        r.add(encrypt(pieces[i], key, iv));
      } else if (RegExp(r'^/hls/s(\d)\.ts$').hasMatch(path)) {
        r.add(sound[int.parse(RegExp(r's(\d)').firstMatch(path)![1]!)]);
      } else if (path == '/dash/film.mpd') {
        r.write('''<?xml version="1.0"?>
<MPD type="static" mediaPresentationDuration="PT16S">
 <Period>
  <AdaptationSet contentType="video" mimeType="video/mp4">
   <SegmentTemplate timescale="1000" duration="4000" startNumber="1"
     initialization="v-\$RepresentationID\$-init.mp4" media="v-\$RepresentationID\$-\$Number%03d\$.m4s"/>
   <Representation id="low" bandwidth="100"/>
   <Representation id="hd" bandwidth="900"/>
  </AdaptationSet>
  <AdaptationSet contentType="audio" mimeType="audio/mp4" lang="hi">
   <SegmentTemplate timescale="1"><SegmentTimeline><S t="0" d="8" r="1"/></SegmentTimeline></SegmentTemplate>
   <Representation id="a" bandwidth="64"><SegmentTemplate media="a-\$Time\$.m4s"><SegmentTimeline><S t="0" d="8" r="1"/></SegmentTimeline></SegmentTemplate></Representation>
  </AdaptationSet>
 </Period>
</MPD>''');
      } else if (path.startsWith('/dash/')) {
        r.write(path.substring(6));
      } else if (path == '/whole.mkv') {
        // A host that ignores ranges and always sends everything.
        r.add(film);
      } else if (path == '/nototal.mkv') {
        // Parts, but no total: "bytes 0-0/*".
        if (request.headers.value('range') != null) {
          r.statusCode = 206;
          r.headers.set('content-range', 'bytes 0-0/*');
          r.add(film.sublist(0, 1));
        } else {
          r.add(film);
        }
      } else if (path == '/page.mkv') {
        r.headers.contentType = ContentType.html;
        r.write('<html>Sign in to continue</html>');
      } else {
        r.statusCode = 404;
      }
      await r.close();
    });
  });

  tearDown(() async {
    await server.close(force: true);
    await folder.delete(recursive: true);
  });

  Future<Download> save(Downloads d, String url, String kind) async {
    await d.add(
      slug: 'film',
      title: 'A Film',
      stream: s.Stream({
        'url': url,
        'kind': kind,
        'name': kind,
        'addon': 'Test',
        'headers': {'x-needed': 'yes'},
      }),
      year: 1940,
    );
    final item = d.items.last;
    for (var i = 0; i < 300 && item.state != DownloadState.done; i++) {
      if (item.state == DownloadState.failed) fail(item.error);
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(item.state, DownloadState.done);
    return item;
  }

  s.Stream stream(String url, String kind) => s.Stream({
    'url': url,
    'kind': kind,
    'name': kind,
    'addon': 'Test',
    'headers': {'x-needed': 'yes'},
  });

  Future<Download> settle(Download item) async {
    for (
      var i = 0;
      i < 300 && item.state != DownloadState.done && item.state != DownloadState.failed;
      i++
    ) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    return item;
  }

  test('a host that ignores ranges, or gives no total, sends the film whole', () async {
    final d = Downloads(File('${folder.path}/list.json'))
      ..boost = 4
      ..setSettings(folder: folder.path);
    for (final name in ['whole', 'nototal']) {
      final item = await save(d, '$base/$name.mkv', 'file');
      expect(await File(item.file).readAsBytes(), film, reason: name);
      expect(item.ranges, isFalse, reason: name);
      expect(item.parts.length, 1, reason: name);
    }
  });

  test('a web page in place of the film fails with a reason instead of being saved', () async {
    final d = Downloads(File('${folder.path}/list.json'))..setSettings(folder: folder.path);
    final stream = s.Stream({
      'url': '$base/page.mkv',
      'kind': 'file',
      'name': 'page',
      'addon': 'Test',
      'headers': {'x-needed': 'yes'},
    });
    // Two quick taps add it once.
    await Future.wait([
      d.add(slug: 'film', title: 'A Film', stream: stream),
      d.add(slug: 'film', title: 'A Film', stream: stream),
    ]);
    expect(d.items.length, 1);
    final item = d.items.single;
    for (var i = 0; i < 100 && item.state != DownloadState.failed; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(item.state, DownloadState.failed);
    expect(item.error, contains('web page'));
  });

  test('a plain file arrives in parts at once, with the headers it needs', () async {
    final d = Downloads(File('${folder.path}/list.json'))
      ..boost = 2
      ..setSettings(folder: folder.path);
    final item = await save(d, '$base/film.mkv', 'file');
    expect(await File(item.file).readAsBytes(), film);
    expect(item.file, endsWith('A Film (1940).mkv'));
    // Two parts, joined in the list once both are whole.
    expect(item.parts, [
      [0, film.length - 1, film.length],
    ]);
    expect(requests.where((r) => r.startsWith('/film.mkv bytes=')).length, greaterThanOrEqualTo(3));
    // Nothing compressed is asked for: a part's bytes must be the film's own.
    expect(encodings.difference({'gzip'}), {'identity'});
    d.dispose();
  });

  test(
    'a slow connection doesn’t hold up the end: the others take what’s left of its part',
    () async {
      final d = Downloads(File('${folder.path}/list.json'))
        ..boost = 4
        ..setSettings(folder: folder.path);
      final clock = Stopwatch()..start();
      final item = await save(d, '$base/slow.mkv', 'file');
      // All of its 6 MB part at 512 KB a second would take 12 s.
      expect(clock.elapsed, lessThan(const Duration(seconds: 10)));
      expect(await File(item.file).readAsBytes(), long);
      final asked = requests.where(
        (r) => r.startsWith('/slow.mkv bytes=') && r != '/slow.mkv bytes=0-0',
      );
      expect(asked.length, greaterThan(4), reason: 'the slow part was split');
      d.dispose();
    },
  );

  test('HLS pieces come over a few kept-open connections, not one each', () async {
    final d = Downloads(File('${folder.path}/list.json'))
      ..soundFor = ((_) => 'hin')
      ..boost = 1
      ..setSettings(folder: folder.path);
    await save(d, '$base/hls/master.m3u8', 'hls');
    // Three lists, a key and eight pieces, over the job's six connections (pieces are asked for
    // at least six at once, even at boost 1), and at most one more where a kept-open one had
    // closed.
    expect(requests.where((r) => r.startsWith('/hls/')).length, 12);
    expect(hlsPorts.length, inInclusiveRange(2, 7));
    d.dispose();
  });

  test('a link that expires part way fails with the reason, without trying again', () async {
    final d = Downloads(File('${folder.path}/list.json'))
      ..boost = 3
      ..setSettings(folder: folder.path);
    await d.add(slug: 'film', title: 'A Film', stream: stream('$base/expires.mkv', 'file'));
    final item = await settle(d.items.single);
    expect(item.state, DownloadState.failed);
    expect(item.error, contains('stopped working'));
    expect(requests.where((r) => r.startsWith('/expires.mkv')).length, lessThanOrEqualTo(4));
    d.dispose();
  });

  test('a buffering player defers resumable downloads until every player recovers', () async {
    final d = Downloads(File('${folder.path}/list.json'))
      ..boost = 2
      ..setSettings(folder: folder.path);
    addTearDown(d.dispose);
    await d.add(slug: 'film', title: 'A Film', stream: stream('$base/limited.mkv', 'file'));
    final item = d.items.single;
    for (var i = 0; i < 200 && item.received < 3 * 1024 * 1024; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(item.ranges, isTrue);
    final a = Object(), b = Object();
    d.setPlaybackPressure(a, true);
    d.setPlaybackPressure(b, true);
    expect(item.state, DownloadState.queued);
    d.setPlaybackPressure(a, false);
    expect(d.playbackPriority, isTrue);
    expect(item.state, DownloadState.queued);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(item.received, greaterThan(0));
    d.setPlaybackPressure(b, false);
    await settle(item);
    expect(item.state, DownloadState.done, reason: item.error);
    expect(await File(item.file).readAsBytes(), film);
  });

  test('paused part way, a download carries on from what it has', () async {
    final d = Downloads(File('${folder.path}/list.json'))
      ..boost = 2
      ..setSettings(folder: folder.path);
    await d.add(slug: 'film', title: 'A Film', stream: stream('$base/limited.mkv', 'file'));
    final item = d.items.single;
    for (var i = 0; i < 200 && item.received < 3 * 1024 * 1024; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    d.pause(item);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final had = item.parts.fold(0, (n, p) => n + p[2]);
    expect(had, greaterThan(0));
    expect(item.received, had, reason: 'only what was written counts');
    requests.clear();
    d.resume(item);
    await settle(item);
    expect(item.state, DownloadState.done, reason: item.error);
    expect(await File(item.file).readAsBytes(), film);
    // Nothing already written was asked for again.
    final starts = [
      for (final r in requests)
        if (RegExp(r'bytes=(\d+)-').firstMatch(r) case final m?) int.parse(m[1]!),
    ];
    expect(starts.where((s) => s == 0), isEmpty);
    d.dispose();
  });

  test(
    'a film part way in a list saved by an earlier version carries on after a restart',
    () async {
      // Two parts of half the film each, the way they used to be planned, each partly written.
      final path = '${folder.path}/A Film (1940).mkv';
      final half = film.length ~/ 2;
      final had = Uint8List(film.length)
        ..setRange(0, 1000000, film)
        ..setRange(half, half + 2000000, film, half);
      File('$path.part').writeAsBytesSync(had);
      final list = File('${folder.path}/list.json')
        ..writeAsStringSync(
          jsonEncode({
            'items': [
              {
                'id': '1',
                'slug': 'film',
                'title': 'A Film',
                'label': 'file',
                'url': '$base/film.mkv',
                'kind': 'file',
                'file': path,
                'headers': {'x-needed': 'yes'},
                'total': film.length,
                'received': 3000000,
                'ranges': true,
                'state': 'queued',
                'error': '',
                'parts': [
                  [0, half - 1, 1000000],
                  [half, film.length - 1, 2000000],
                ],
              },
            ],
            'settings': {'boost': 4, 'atOnce': 3, 'limit': 0, 'folder': folder.path},
          }),
        );
      final d = Downloads(list);
      final item = await settle(d.items.single);
      expect(item.state, DownloadState.done, reason: item.error);
      expect(await File(path).readAsBytes(), film);
      // Each part carries on from what it had, and nothing written is asked for again (nor the
      // size, which is known).
      final starts = [
        for (final r in requests)
          if (RegExp(r'bytes=(\d+)-').firstMatch(r) case final m?) int.parse(m[1]!),
      ];
      expect(starts, containsAll([1000000, half + 2000000]));
      expect(starts.where((s) => s < 1000000 || (s >= half && s < half + 2000000)), isEmpty);
      // Saved the same way, so an earlier version can read it too.
      final saved = jsonDecode(list.readAsStringSync()) as Map<String, dynamic>;
      expect((saved['items'] as List).single['parts'], [
        [0, film.length - 1, film.length],
      ]);
      d.dispose();
    },
  );

  test('encrypted HLS is decrypted, joined in order, and keeps the chosen sound', () async {
    final d = Downloads(File('${folder.path}/list.json'))
      ..soundFor = ((_) => 'hin')
      ..boost = 3
      ..setSettings(folder: folder.path);
    final item = await save(d, '$base/hls/master.m3u8', 'hls');
    expect(item.file, endsWith('.ts'));
    expect(await File(item.file).readAsBytes(), [for (final p in pieces) ...p]);
    expect(await File(item.audio!).readAsBytes(), [for (final p in sound) ...p]);
    expect(requests.any((r) => r.startsWith('/hls/low')), isFalse, reason: 'the best picture');
    expect(Directory('${folder.path}/A Film (1940).pieces').existsSync(), isFalse);
    d.dispose();
  });

  test('a key that fails once is fetched again, not given up on for every piece', () async {
    keyRefusals = 1;
    final d = Downloads(File('${folder.path}/list.json'))
      ..soundFor = ((_) => 'hin')
      ..boost = 1
      ..setSettings(folder: folder.path);
    final item = await save(d, '$base/hls/master.m3u8', 'hls');
    expect(await File(item.file).readAsBytes(), [for (final p in pieces) ...p]);
    expect(requests.where((r) => r.startsWith('/hls/key.bin')).length, 2);
    d.dispose();
  });

  test('DASH from a template and a timeline', () async {
    final d = Downloads(File('${folder.path}/list.json'))..setSettings(folder: folder.path);
    final item = await save(d, '$base/dash/film.mpd', 'dash');
    expect(
      await File(item.file).readAsString(),
      'v-hd-init.mp4v-hd-001.m4sv-hd-002.m4sv-hd-003.m4sv-hd-004.m4s',
    );
    expect(await File(item.audio!).readAsString(), 'a-0.m4sa-8.m4s');
    d.dispose();
  });

  test('DASH timeline entries repeated "until the next" get every piece', () async {
    Future<Fetched> text(String url) async => (
      url: url,
      text: '''<?xml version="1.0"?>
<MPD type="static" mediaPresentationDuration="PT20S">
 <Period>
  <AdaptationSet contentType="video" mimeType="video/mp4">
   <SegmentTemplate timescale="1" media="v-\$Time\$.m4s">
    <SegmentTimeline><S t="0" d="4" r="-1"/><S t="12" d="2"/><S d="3" r="-1"/></SegmentTimeline>
   </SegmentTemplate>
   <Representation id="v" bandwidth="1"/>
  </AdaptationSet>
 </Period>
</MPD>''',
    );
    final plan = await planDash('http://x/a.mpd', text);
    // 0, 4, 8 up to the next start at 12; then 12; then every 3 until the end at 20.
    expect(plan.video.pieces.map((p) => p.url.split('/').last), [
      'v-0.m4s',
      'v-4.m4s',
      'v-8.m4s',
      'v-12.m4s',
      'v-14.m4s',
      'v-17.m4s',
    ]);
  });

  test('each episode of a season pack is its own download, by its file in the torrent', () async {
    // Off Wi-Fi nothing starts, so no torrent is ever opened here.
    final d = Downloads(File('${folder.path}/list.json'))
      ..setSettings(folder: folder.path, mobileData: MobileData.wifi)
      ..setNetwork(false);
    s.Stream pack(int file) => s.Stream({
      'url': 'magnet:?xt=urn:btih:abc',
      'kind': 'torrent',
      'name': 'pack',
      'addon': 'Test',
      'fileIdx': file,
    });
    await d.add(slug: 'show', title: 'The Show', stream: pack(0), ep: '1:1');
    expect(d.has(pack(0), ep: '1:1'), isTrue);
    expect(d.has(pack(1), ep: '1:2'), isFalse);
    await d.add(slug: 'show', title: 'The Show', stream: pack(1), ep: '1:2');
    await d.add(slug: 'show', title: 'The Show', stream: pack(1), ep: '1:2');
    expect(d.items.every((i) => i.state == DownloadState.queued), isTrue);
    expect(d.items.map((i) => (i.fileIdx, i.ep)), [(0, '1:1'), (1, '1:2')]);
    d.dispose();
  });

  test('a film or an episode is downloaded once, whatever copy is chosen', () async {
    final d = Downloads(File('${folder.path}/list.json'))
      ..setSettings(folder: folder.path, mobileData: MobileData.wifi)
      ..setNetwork(false);
    s.Stream copy(String quality) =>
        s.Stream({'url': '$base/$quality.mkv', 'kind': 'file', 'name': quality, 'addon': 'Test'});
    // Two qualities tapped at once, then another later: one download.
    final first = await Future.wait([
      d.add(slug: 'film', title: 'A Film', stream: copy('1080p')),
      d.add(slug: 'film', title: 'A Film', stream: copy('720p')),
    ]);
    expect(first.where((added) => added).length, 1);
    expect(await d.add(slug: 'film', title: 'A Film', stream: copy('4k')), isFalse);
    expect(d.items.length, 1);
    expect(d.entryFor('film'), isNotNull);
    // Each episode is its own, once.
    expect(await d.add(slug: 'show', title: 'Show', stream: copy('1080p'), ep: '1:1'), isTrue);
    expect(await d.add(slug: 'show', title: 'Show', stream: copy('720p'), ep: '1:1'), isFalse);
    expect(await d.add(slug: 'show', title: 'Show', stream: copy('720p'), ep: '1:2'), isTrue);
    expect(d.items.length, 3);
    // A failed one makes way for another copy.
    d.items.first.state = DownloadState.failed;
    expect(await d.add(slug: 'film', title: 'A Film', stream: copy('4k')), isTrue);
    expect(d.items.where((i) => i.slug == 'film').single.url, endsWith('4k.mkv'));
    d.dispose();
  });

  test('HLS saved under a name a kept file already has takes another', () async {
    File('${folder.path}/A Film (1940).ts').writeAsStringSync('kept');
    final d = Downloads(File('${folder.path}/list.json'))
      ..soundFor = ((_) => 'hin')
      ..boost = 2
      ..setSettings(folder: folder.path);
    final item = await save(d, '$base/hls/master.m3u8', 'hls');
    expect(item.file, endsWith('A Film (1940) (2).ts'));
    expect(item.audio, endsWith('A Film (1940) (2).sound.ts'));
    expect(item.language, 'hin');
    expect(File('${folder.path}/A Film (1940).ts').readAsStringSync(), 'kept');
    d.dispose();
  });

  test('removing a running download waits for it to let go, then deletes its parts', () async {
    final d = Downloads(File('${folder.path}/list.json'))
      ..boost = 2
      ..setSettings(folder: folder.path);
    await d.add(
      slug: 'film',
      title: 'A Film',
      stream: s.Stream({
        'url': '$base/paced.mkv',
        'kind': 'file',
        'name': 'file',
        'addon': 'Test',
        'headers': {'x-needed': 'yes'},
      }),
      year: 1940,
    );
    final item = d.items.single;
    for (var i = 0; i < 100 && item.received == 0; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    await d.remove(item);
    expect(File('${item.file}.part').existsSync(), isFalse);
    d.dispose();
  });

  test('live and protected streams say why they can’t be saved', () async {
    Future<Fetched> text(String body) async => (text: body, url: 'http://x/a.m3u8');
    await expectLater(
      planHls('http://x/live.m3u8', (_) => text('#EXTM3U\n#EXTINF:4,\na.ts\n')),
      throwsA(isA<PlaylistError>()),
    );
    await expectLater(
      planHls(
        'http://x/drm.m3u8',
        (_) => text(
          '#EXTM3U\n#EXT-X-KEY:METHOD=SAMPLE-AES,URI="k"\n#EXTINF:4,\na.ts\n#EXT-X-ENDLIST\n',
        ),
      ),
      throwsA(isA<PlaylistError>()),
    );
    expect(jsonEncode(bytes(1536)), '"1.5 KB"');
  });

  test(
    'a series keeps its episodes in a folder, with one for each season when there are more',
    () async {
      final d = Downloads(File('${folder.path}/list.json'))..setSettings(folder: folder.path);
      Future<String> place(String ep, int seasons, String url) async {
        await d.add(
          slug: 'show',
          title: 'The Show',
          stream: s.Stream({'url': url, 'kind': 'file', 'name': 'x', 'addon': 'Test'}),
          ep: ep,
          seasons: seasons,
        );
        d.pauseAll();
        return d.items.last.file
            .substring(folder.path.length + 1)
            .split(Platform.pathSeparator)
            .join('/');
      }

      expect(await place('2:5', 3, 'http://a/1.mkv'), 'The Show/Season 2/The Show S02E05.mkv');
      expect(await place('1:1', 1, 'http://a/2.mkv'), 'The Show/The Show S01E01.mkv');
      await d.add(
        slug: 'film',
        title: 'A Film',
        stream: s.Stream({'url': 'http://a/3.mkv', 'kind': 'file', 'name': 'x', 'addon': 'Test'}),
        year: 1940,
      );
      d.pauseAll();
      expect(
        File(d.items.last.file).parent.path,
        folder.path,
        reason: 'films stay where they were',
      );
      // The season and show folders go with their last episode, and only when empty.
      final episode = d.items.first;
      File(episode.file).writeAsStringSync('x');
      File(d.items[1].file).writeAsStringSync('x');
      await Downloads.deleteFiles(episode);
      expect(Directory('${folder.path}/The Show/Season 2').existsSync(), isFalse);
      expect(
        Directory('${folder.path}/The Show').existsSync(),
        isTrue,
        reason: 'season 1 is still in it',
      );
      await Downloads.deleteFiles(d.items[1]);
      expect(Directory('${folder.path}/The Show').existsSync(), isFalse);
    },
  );

  test('removing a download deletes everything it put on disk, and nothing else', () async {
    final dir = await Directory.systemTemp.createTemp('watcher-remove-');
    final film = '${dir.path}/Film (2001).mp4';
    final kept = File('${dir.path}/Someone else.mp4')..writeAsStringSync('mine');
    for (final path in [film, '$film.part', '${dir.path}/Film (2001).sound.m4a']) {
      File(path).writeAsStringSync('x');
    }
    // An HLS or DASH download's pieces, in the folder of its own the download names.
    Directory('${dir.path}/Film (2001).1.pieces').createSync();
    File('${dir.path}/Film (2001).1.pieces/v-0').writeAsStringSync('x');
    final d = Download(
      id: '1',
      slug: 'film-2001',
      title: 'Film',
      label: 'Film (2001)',
      url: 'http://x/film.mp4',
      kind: 'file',
      file: film,
    )..audio = '${dir.path}/Film (2001).sound.m4a';
    await Downloads.deleteFiles(d);
    expect(dir.listSync().map((e) => e.uri.pathSegments.where((s) => s.isNotEmpty).last), [
      'Someone else.mp4',
    ]);
    expect(kept.readAsStringSync(), 'mine');
    await dir.delete(recursive: true);
  });

  test(
    'a part the host ends short carries on from where it stopped, never left with zeros',
    () async {
      shortParts = 2;
      final d = Downloads(File('${folder.path}/list.json'))
        ..boost = 2
        ..setSettings(folder: folder.path);
      final item = await save(d, '$base/film.mkv', 'file');
      expect(await File(item.file).readAsBytes(), film);
      expect(item.parts.every((p) => p[2] == p[1] - p[0] + 1), isTrue);
      d.dispose();
    },
  );

  test('HLS pieces are found from where a redirect led, not the address first asked', () async {
    final d = Downloads(File('${folder.path}/list.json'))..setSettings(folder: folder.path);
    final item = await save(d, '$base/moved/list.m3u8', 'hls');
    expect(await File(item.file).readAsBytes(), [for (final p in pieces) ...p]);
    expect(requests.any((r) => r.startsWith('/moved/p')), isFalse);
    d.dispose();
  });

  test('a web page in place of an HLS piece fails with a reason', () async {
    final d = Downloads(File('${folder.path}/list.json'))..setSettings(folder: folder.path);
    await d.add(slug: 'film', title: 'A Film', stream: stream('$base/html/list.m3u8', 'hls'));
    final item = await settle(d.items.single);
    expect(item.state, DownloadState.failed);
    expect(item.error, contains('web page'));
    expect(requests.where((r) => r.startsWith('/page.mkv')).length, 1, reason: 'not tried again');
    // Added again, it takes the failed one's place.
    await d.add(slug: 'film', title: 'A Film', stream: stream('$base/html/list.m3u8', 'hls'));
    expect(d.items.length, 1);
    expect(d.items.single, isNot(same(item)));
    await settle(d.items.single);
    d.dispose();
  });

  test('a DASH track that is one whole file goes straight to disk', () async {
    final d = Downloads(File('${folder.path}/list.json'))..setSettings(folder: folder.path);
    final item = await save(d, '$base/single.mpd', 'dash');
    expect(item.file, endsWith('.mp4'));
    expect(await File(item.file).readAsBytes(), film);
    d.dispose();
  });

  test('pieces left from a different plan are thrown away, not joined', () async {
    final d = Downloads(File('${folder.path}/list.json'))
      ..soundFor = ((_) => 'hin')
      ..setSettings(folder: folder.path, mobileData: MobileData.wifi)
      ..setNetwork(false);
    await d.add(
      slug: 'film',
      title: 'A Film',
      stream: stream('$base/hls/master.m3u8', 'hls'),
      year: 1940,
    );
    final item = d.items.single;
    // A piece of something else, from before plans were noted.
    Directory(item.piecesFolder).createSync(recursive: true);
    File('${item.piecesFolder}/v-0').writeAsStringSync('another film');
    d.setNetwork(true);
    await settle(item);
    expect(item.state, DownloadState.done, reason: item.error);
    expect(await File(item.file).readAsBytes(), [for (final p in pieces) ...p]);
    d.dispose();
  });

  test(
    'a folder that can’t be written to says so at once, without asking the host again',
    () async {
      final blocked = File('${folder.path}/not a folder')..writeAsStringSync('x');
      final d = Downloads(File('${folder.path}/list.json'))..setSettings(folder: blocked.path);
      await d.add(slug: 'film', title: 'A Film', stream: stream('$base/film.mkv', 'file'));
      final item = await settle(d.items.single);
      expect(item.state, DownloadState.failed);
      expect(item.error, contains('folder'));
      // An episode's folder is made when it's added: that fails with the reason too.
      await expectLater(
        d.add(slug: 'show', title: 'Show', stream: stream('$base/film.mkv', 'file'), ep: '1:1'),
        throwsA(isA<DownloadProblem>()),
      );
      d.dispose();
    },
  );

  test('a damaged item in the saved list is skipped, and the rest kept', () {
    final list = File('${folder.path}/list.json')
      ..writeAsStringSync(
        jsonEncode({
          'items': [
            {
              'id': '1',
              'slug': 'a',
              'title': 'A',
              'url': 'http://x/a.mkv',
              'file': 'a.mkv',
              'state': 'paused',
            },
            {'id': 2, 'slug': null},
            'nonsense',
          ],
          'settings': {'boost': 'many', 'atOnce': 2},
        }),
      );
    final d = Downloads(list);
    expect(d.items.map((i) => i.id), ['1']);
    // Boost and "Downloads at once" are no longer choices: saved values give way to the defaults.
    expect(d.atOnce, 3);
    expect(d.boost, 4);
  });

  test('an older list’s settings: boost and at-once dropped, Only on Wi-Fi as Mobile data', () {
    final folder = Directory.systemTemp.createTempSync('watcher-mobile-');
    addTearDown(() => folder.deleteSync(recursive: true));
    MobileData read(Map<String, Object?> settings) {
      final list = File('${folder.path}/list.json')
        ..writeAsStringSync(jsonEncode({'items': [], 'settings': settings}));
      final d = Downloads(list);
      addTearDown(d.dispose);
      return d.mobileData;
    }

    expect(read({}), MobileData.wifi);
    expect(read({'wifiOnly': true}), MobileData.wifi);
    expect(read({'wifiOnly': false}), MobileData.save);
    expect(read({'wifiOnly': true, 'mobileData': 'free'}), MobileData.free);
    final list = File('${folder.path}/saved.json')
      ..writeAsStringSync(
        jsonEncode({
          'items': [],
          'settings': {'boost': 8, 'atOnce': 6, 'wifiOnly': false, 'limit': 1024, 'smart': true},
        }),
      );
    final d = Downloads(list)..setSettings(folder: '');
    addTearDown(d.dispose);
    final saved = (jsonDecode(list.readAsStringSync()) as Map)['settings'] as Map;
    expect(saved.containsKey('boost'), isFalse);
    expect(saved.containsKey('atOnce'), isFalse);
    expect(saved.containsKey('wifiOnly'), isFalse);
    expect(saved['mobileData'], 'save');
    // The speed limit and smart downloads are gone too.
    expect(saved.containsKey('limit'), isFalse);
    expect(saved.containsKey('smart'), isFalse);
  });

  test('Watcher fetches by itself on a phone only on Wi-Fi, or with Use freely, never under '
      'Data Saver', () {
    bool may({
      bool android = true,
      bool wifi = false,
      MobileData m = MobileData.wifi,
      bool saver = false,
    }) => fetchAloneAllowed(android: android, onWifi: wifi, mobileData: m, dataSaver: saver);
    expect(may(android: false), isTrue);
    expect(may(wifi: true), isTrue);
    expect(may(), isFalse);
    expect(may(m: MobileData.save), isFalse);
    expect(may(m: MobileData.free), isTrue);
    expect(may(m: MobileData.free, saver: true), isFalse);
    expect(may(wifi: true, saver: true), isFalse);
  });

  test('names every system takes', () {
    expect(safeName('..'), 'Untitled');
    expect(safeName('Se7en...'), 'Se7en');
    expect(safeName('CON'), '_CON');
    expect(safeName('com1.part'), '_com1.part');
    expect(safeName('Console'), 'Console');
    expect(safeName('What? Why: Now '), 'What Why Now');
  });

  test('downloads added at once each get their own id', () async {
    final d = Downloads(File('${folder.path}/list.json'))
      ..setSettings(folder: folder.path, mobileData: MobileData.wifi)
      ..setNetwork(false);
    await Future.wait([
      for (var i = 0; i < 5; i++)
        d.add(slug: 'show', title: 'Show', stream: stream('http://a/$i.mkv', 'file'), ep: '1:$i'),
    ]);
    expect(d.items.map((i) => i.id).toSet().length, 5);
    d.dispose();
  });

  Future<Download> start(Downloads d, String url, String kind, {String slug = 'film'}) async {
    await d.add(slug: slug, title: 'A Film $slug', stream: stream(url, kind), year: 1940);
    return d.items.last;
  }

  test('a link that sends each part on to its file is asked once, not for every part', () async {
    final d = Downloads(File('${folder.path}/list.json'))
      ..boost = 4
      ..setSettings(folder: folder.path);
    final item = await save(d, '$base/resolve.mkv', 'file');
    expect(await File(item.file).readAsBytes(), long);
    expect(requests.where((r) => r.startsWith('/land/1.mkv bytes=')).length, greaterThan(3));
    expect(resolves, 1, reason: 'later parts go straight to where the link led');
    d.dispose();
  });

  test('where a link led is asked of the link again once it stops working', () async {
    landLasts = 2;
    final d = Downloads(File('${folder.path}/list.json'))
      ..boost = 2
      ..setSettings(folder: folder.path);
    final item = await save(d, '$base/resolve.mkv', 'file');
    expect(await File(item.file).readAsBytes(), long);
    expect(resolves, inInclusiveRange(2, 3));
    expect(requests.where((r) => r.startsWith('/land/2.mkv bytes=')), isNotEmpty);
    d.dispose();
  });

  test('downloads together open no more connections to a debrid host than the lane', () async {
    Downloads.isDebrid = (_) => true;
    final d = Downloads(File('${folder.path}/list.json'))
      ..boost = 8
      ..setSettings(folder: folder.path);
    final one = await start(d, '$base/capped.mkv?a', 'file');
    final two = await start(d, '$base/capped.mkv?b', 'file', slug: 'two');
    await settle(one);
    await settle(two);
    expect(one.state, DownloadState.done, reason: one.error);
    expect(two.state, DownloadState.done, reason: two.error);
    expect(await File(two.file).readAsBytes(), long);
    expect(mostUnderway, inInclusiveRange(2, 3));
    d.dispose();
  });

  test('a host that turns connections away as busy keeps the ones it takes', () async {
    final d = Downloads(File('${folder.path}/list.json'))
      ..boost = 4
      ..setSettings(folder: folder.path);
    final clock = Stopwatch()..start();
    final item = await save(d, '$base/busy.mkv', 'file');
    expect(await File(item.file).readAsBytes(), long);
    // The two it turned away came back only when it said, a second later: never failed.
    expect(turnedAway, inInclusiveRange(2, 2 * (clock.elapsed.inSeconds + 2)));
    expect(mostUnderway, 2);
    d.dispose();
  });

  test(
    'the last connection waits as long as a busy host asks, not counting a failed try',
    () async {
      // Waiting its own way would take a few milliseconds here.
      Downloads.retryUnit = const Duration(milliseconds: 1);
      final d = Downloads(File('${folder.path}/list.json'))
        ..boost = 1
        ..setSettings(folder: folder.path);
      final clock = Stopwatch()..start();
      final item = await save(d, '$base/once-busy.mkv', 'file');
      expect(clock.elapsed, greaterThanOrEqualTo(const Duration(milliseconds: 900)));
      expect(await File(item.file).readAsBytes(), film);
      expect(Downloads.retryAfter('120'), const Duration(minutes: 2));
      expect(Downloads.retryAfter('86400'), const Duration(minutes: 5));
      final past = HttpDate.format(DateTime.now().subtract(const Duration(hours: 1)));
      expect(Downloads.retryAfter(past), Duration.zero);
      expect(Downloads.retryAfter('soon'), isNull);
      d.dispose();
    },
  );

  test('a part one connection can’t get is handed to another before anything fails', () async {
    Downloads.retryUnit = const Duration(milliseconds: 1);
    badFails = 5;
    final d = Downloads(File('${folder.path}/list.json'))
      ..boost = 2
      ..setSettings(folder: folder.path);
    final item = await save(d, '$base/badpart.mkv', 'file');
    expect(await File(item.file).readAsBytes(), long);
    expect(badFails, 0, reason: 'one connection gave up on it after five tries');
    d.dispose();
  });

  test('a download failed by its host is tried again by itself, a few times', () async {
    Downloads.retryUnit = const Duration(milliseconds: 1);
    Downloads.retryDelays = const [
      Duration(milliseconds: 200),
      Duration(milliseconds: 200),
      Duration(milliseconds: 200),
    ];
    final d = Downloads(File('${folder.path}/list.json'))
      ..boost = 2
      ..setSettings(folder: folder.path);
    final item = await start(d, '$base/broken.mkv', 'file');
    var runs = 0;
    var was = item.state;
    d.addListener(() {
      if (item.state == DownloadState.downloading && was != DownloadState.downloading) runs++;
      was = item.state;
    });
    for (var i = 0; i < 300 && !item.error.endsWith('Try again later.'); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(item.state, DownloadState.failed);
    expect(item.error, 'The host stopped answering. Try again later.');
    expect(runs, 3, reason: 'three more tries after the first');
    d.dispose();
  });

  test('a link that stopped working isn’t tried again by itself', () async {
    Downloads.retryDelays = const [Duration(milliseconds: 50)];
    final d = Downloads(File('${folder.path}/list.json'))
      ..boost = 3
      ..setSettings(folder: folder.path);
    final item = await settle(await start(d, '$base/expires.mkv', 'file'));
    expect(item.state, DownloadState.failed);
    expect(item.cause, 'link');
    final asked = requests.length;
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(item.state, DownloadState.failed);
    expect(requests.length, asked);
    d.dispose();
  });

  test('parts of a film of another size are never stitched in', () async {
    final d = Downloads(File('${folder.path}/list.json'))
      ..boost = 2
      ..setSettings(folder: folder.path);
    final item = await settle(await start(d, '$base/grows.mkv', 'file'));
    expect(item.state, DownloadState.failed);
    expect(item.cause, 'changed');
    expect(item.error, contains('changed'));
    // Resumed, it starts again from the beginning.
    expect(item.parts, isEmpty);
    d.dispose();
  });

  test('parts are asked for only if the film is still the one first planned', () async {
    final d = Downloads(File('${folder.path}/list.json'))
      ..boost = 2
      ..setSettings(folder: folder.path);
    final item = await save(d, '$base/tagged.mkv', 'file');
    expect(await File(item.file).readAsBytes(), film);
    expect(ifRanges, isNotEmpty);
    expect(ifRanges.toSet(), {'"v1"'});
    // A film that changed on the host comes whole, and isn't stitched into the old one.
    tagChanges = true;
    final again = await settle(await start(d, '$base/tagged.mkv?2', 'file', slug: 'two'));
    expect(again.state, DownloadState.failed);
    expect(again.cause, 'changed');
    d.dispose();
  });

  test('the list is saved with the progress only when it changed', () async {
    final list = File('${folder.path}/list.json');
    final d = Downloads(list)..setSettings(folder: folder.path);
    final first = list.readAsStringSync();
    list.deleteSync();
    // Nothing changed since it was saved: the progress save every few seconds leaves it be.
    for (var i = 0; i < 10; i++) {
      d.tick();
    }
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(list.existsSync(), isFalse);
    // A change is saved at once, as before.
    d.setSettings(mobileData: MobileData.free);
    expect(jsonDecode(list.readAsStringSync())['settings']['mobileData'], 'free');
    expect(list.readAsStringSync(), isNot(first));
    d.dispose();
  });

  test(
    'a change to the list is written a moment later, away from the screen, or at close',
    () async {
      SaveLater.later = true;
      addTearDown(() => SaveLater.later = false);
      final list = File('${folder.path}/list.json');
      final d = Downloads(list)..setSettings(folder: folder.path);
      expect(list.existsSync(), isFalse, reason: 'not written on the screen’s thread at once');
      await d.flushListSoon();
      expect(jsonDecode(list.readAsStringSync())['settings']['folder'], folder.path);
      // Many changes, one write; the app closing writes what's waiting at once.
      for (final m in [MobileData.wifi, MobileData.save, MobileData.free]) {
        d.setSettings(mobileData: m);
      }
      expect(jsonDecode(list.readAsStringSync())['settings']['mobileData'], isNot('free'));
      d.flushList();
      expect(jsonDecode(list.readAsStringSync())['settings']['mobileData'], 'free');
      d.dispose();
    },
  );

  test('the saved list claims only what is on disk', () async {
    final list = File('${folder.path}/list.json');
    // Slow enough for the list to be saved a few times on the way, and what's written made sure
    // of on disk more often than a download does.
    Downloads.syncEvery = const Duration(seconds: 2);
    final d = Downloads(list)
      ..boost = 2
      ..setSettings(folder: folder.path);
    final item = await start(d, '$base/paced.mkv', 'file');
    var looked = 0;
    while (item.state != DownloadState.done && item.state != DownloadState.failed) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
      final part = File('${item.file}.part');
      if (!part.existsSync()) continue;
      final saved = (jsonDecode(list.readAsStringSync())['items'] as List).single as Map;
      final had = part.readAsBytesSync();
      for (final p in (saved['parts'] as List).cast<List<dynamic>>()) {
        final [from, _, done] = p.cast<int>();
        if (done == 0) continue;
        looked++;
        expect(had.sublist(from, from + done), film.sublist(from, from + done));
      }
    }
    expect(item.state, DownloadState.done, reason: item.error);
    expect(looked, greaterThan(0));
    d.dispose();
  });

  test(
    'HLS pieces are asked for six or more at once, but no more than a debrid host takes',
    () async {
      for (final debrid in [false, true]) {
        Downloads.isDebrid = (_) => debrid;
        mostUnderway = 0;
        final d = Downloads(File('${folder.path}/list.json'))
          ..boost = 1
          ..setSettings(folder: folder.path);
        final item = await settle(
          await start(d, '$base/many/list.m3u8?$debrid', 'hls', slug: 'many$debrid'),
        );
        expect(item.state, DownloadState.done, reason: item.error);
        expect(mostUnderway, debrid ? 3 : 6);
        d.dispose();
      }
    },
  );

  test(
    'a DASH track that is one whole file comes in parts at once, and carries on when paused',
    () async {
      final d = Downloads(File('${folder.path}/list.json'))
        ..boost = 2
        ..setSettings(folder: folder.path);
      final item = await start(d, '$base/single-slow.mpd', 'dash');
      for (var i = 0; i < 300 && item.received < 3 * 1024 * 1024; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      final parts = requests.where(
        (r) => r.startsWith('/limited.mkv bytes=') && r != '/limited.mkv bytes=0-0',
      );
      expect(parts.length, greaterThanOrEqualTo(2), reason: 'more than one connection');
      // Its progress moves as the track comes, not only once it's all here.
      expect(item.progress, greaterThan(0));
      d.pause(item);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(File('${item.piecesFolder}/v-0.tmp.parts').existsSync(), isTrue);
      requests.clear();
      d.resume(item);
      await settle(item);
      expect(item.state, DownloadState.done, reason: item.error);
      expect(await File(item.file).readAsBytes(), film);
      // Carried on from its note: neither the size nor the start asked for again.
      expect(requests.where((r) => r.startsWith('/limited.mkv bytes=0-')), isEmpty);
      d.dispose();
    },
  );

  test('a retry waiting when the app closes is still tried once it opens again', () async {
    Downloads.retryUnit = const Duration(milliseconds: 1);
    Downloads.retryDelays = const [Duration(milliseconds: 1500)];
    final list = File('${folder.path}/list.json');
    final d = Downloads(list)
      ..boost = 2
      ..setSettings(folder: folder.path);
    final item = await start(d, '$base/broken.mkv', 'file');
    for (var i = 0; i < 300 && !item.error.contains('Trying again'); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(item.error, 'The host stopped answering. Trying again soon.');
    expect(d.retrying, [item]);
    d.dispose();
    final asked = requests.where((r) => r.startsWith('/broken.mkv')).length;
    final again = Downloads(list);
    final back = again.items.single;
    expect(back.state, DownloadState.failed);
    expect(again.retrying, [back], reason: 'still waiting after the restart');
    for (var i = 0; i < 300 && !back.error.endsWith('Try again later.'); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(requests.where((r) => r.startsWith('/broken.mkv')).length, greaterThan(asked));
    // Its one try was used: it isn't tried again by itself after that.
    expect(back.error, 'The host stopped answering. Try again later.');
    expect(again.retrying, isEmpty);
    again.dispose();
  });

  test('held downloads stay held, retries too, and the reason is kept', () async {
    Downloads.retryUnit = const Duration(milliseconds: 1);
    Downloads.retryDelays = const [Duration(milliseconds: 300)];
    final list = File('${folder.path}/list.json');
    final d = Downloads(list)
      ..boost = 2
      ..setSettings(folder: folder.path);
    final item = await start(d, '$base/broken.mkv', 'file');
    for (var i = 0; i < 300 && !item.error.contains('Trying again'); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    d.holdFor('Android stopped downloads.');
    expect(item.state, DownloadState.paused);
    expect(d.retrying, isEmpty);
    final asked = requests.length;
    await Future<void>.delayed(const Duration(milliseconds: 700));
    expect(item.state, DownloadState.paused, reason: 'the retry didn’t start it again');
    expect(requests.length, asked);
    d.dispose();
    final again = Downloads(list);
    expect(again.held, 'Android stopped downloads.');
    expect(again.items.single.state, DownloadState.paused);
    again.resumeAll();
    expect(again.held, isEmpty);
    await settle(again.items.single);
    again.dispose();
  });

  test('the speed never goes below nothing when what’s counted goes down', () async {
    final d = Downloads(File('${folder.path}/list.json'));
    await Future<void>.delayed(Duration.zero);
    final item = Download(
      id: '1',
      slug: 'film',
      title: 'A Film',
      label: '',
      url: '$base/film.mkv',
      kind: 'file',
      file: '${folder.path}/A Film.mkv',
    );
    d.items.add(
      item
        ..state = DownloadState.downloading
        ..received = 5 * 1024 * 1024,
    );
    d.tick();
    // A part fetched again from its start.
    item.received = 0;
    d.tick();
    expect(item.speed, greaterThanOrEqualTo(0));
    d.items.clear();
    d.dispose();
  });

  test('a host of several servers with their own ETags still sends its parts', () async {
    final d = Downloads(File('${folder.path}/list.json'))
      ..boost = 2
      ..setSettings(folder: folder.path);
    final item = await save(d, '$base/balanced.mkv', 'file');
    expect(await File(item.file).readAsBytes(), film);
    // Once another server's answer showed the film was the same, parts went without the tag.
    expect(ifRanges.where((t) => t == '"a"').length, lessThanOrEqualTo(2));
    expect(item.tag, isNull);
    // One whose film did change on the other server is still caught.
    final changed = await settle(await start(d, '$base/rebuilt.mkv', 'file', slug: 'two'));
    expect(changed.state, DownloadState.failed);
    expect(changed.cause, 'changed');
    d.dispose();
  });

  test('a piece that was all here when the app stopped isn’t asked for past its end', () async {
    final d = Downloads(File('${folder.path}/list.json'))
      ..boost = 1
      ..setSettings(folder: folder.path);
    final item = await start(d, '$base/fit/list.m3u8', 'hls');
    // Stopped before it began, then given what an earlier run left: the plan's note, and the
    // third piece whole but not yet put in place.
    d.pause(item);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    final pieces0 = Directory(item.piecesFolder)..createSync(recursive: true);
    File('${pieces0.path}/plan').writeAsStringSync('v  p0.ts 4 false');
    File('${pieces0.path}/v-2.tmp').writeAsBytesSync(pieces[2]);
    requests.clear();
    d.resume(item);
    await settle(item);
    expect(item.state, DownloadState.done, reason: item.error);
    expect(await File(item.file).readAsBytes(), [for (final p in pieces) ...p]);
    expect(requests.where((r) => r.startsWith('/fit/p2.ts')), hasLength(1));
    d.dispose();
  });

  test('pieces carry on after a pause though the host’s addresses carry a new token', () async {
    final d = Downloads(File('${folder.path}/list.json'))
      ..boost = 1
      ..setSettings(folder: folder.path);
    final item = await start(d, '$base/tok/list.m3u8', 'hls');
    for (var i = 0; i < 300 && item.piecesDone < 2; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(item.piecesDone, 2);
    d.pause(item);
    held.complete();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    requests.clear();
    d.resume(item);
    await settle(item);
    expect(item.state, DownloadState.done, reason: item.error);
    expect(tokens, 2);
    expect(await File(item.file).readAsBytes(), [for (final p in pieces) ...p]);
    // The two that came before the pause weren't fetched again.
    final fetched = requests.where((r) => r.startsWith('/tok/T2/')).map((r) => r.split(' ').first);
    expect(fetched.toSet(), {'/tok/T2/p2.ts', '/tok/T2/p3.ts'});
    d.dispose();
  });

  test(
    'without a connection, nothing uses up a try, and it starts again once one is back',
    () async {
      Downloads.retryUnit = const Duration(milliseconds: 1);
      Downloads.retryDelays = const [Duration(minutes: 10)];
      final d = Downloads(File('${folder.path}/list.json'))
        ..boost = 2
        ..setSettings(folder: folder.path);
      final item = await start(d, '$base/broken.mkv', 'file');
      for (var i = 0; i < 300 && !item.error.contains('Trying again'); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(d.retrying, [item]);
      // The connection goes just after it failed: it waits for one, with its try given back.
      d.setConnection('none');
      expect(d.online, isFalse);
      expect(item.state, DownloadState.queued);
      expect(d.retrying, isEmpty);
      final asked = requests.length;
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(item.state, DownloadState.queued, reason: 'nothing starts without a connection');
      expect(requests.length, asked);
      // Back: it starts at once, and fails as before, with its one wait still to come.
      d.setConnection('wifi:1');
      await settle(item);
      expect(requests.length, greaterThan(asked));
      expect(item.state, DownloadState.failed);
      expect(item.error, 'The host stopped answering. Trying again in 10 min.');
      d.dispose();
    },
  );

  test('a film whose name is held by a file it can’t see is saved under the next name', () async {
    final d = Downloads(File('${folder.path}/list.json'))
      ..boost = 2
      ..setSettings(folder: folder.path);
    // A folder of the film's name stands for a file left by Watcher before it was installed
    // again: not seen as a file, and nothing can be put in its place.
    final named = '${folder.path}${Platform.pathSeparator}A Film (1940).mkv';
    await Directory(named).create();
    final item = await save(d, '$base/film.mkv', 'file');
    expect(item.file, '${folder.path}${Platform.pathSeparator}A Film (1940) (2).mkv');
    expect(await File(item.file).readAsBytes(), film);
    d.dispose();
  });

  test('a film that clearly won’t fit isn’t started, and says how much it needs', () async {
    final was = Downloads.freeSpace;
    Downloads.freeSpace = (_) async => 1000;
    addTearDown(() => Downloads.freeSpace = was);
    final d = Downloads(File('${folder.path}/list.json'))
      ..boost = 2
      ..setSettings(folder: folder.path);
    final item = await settle(await start(d, '$base/film.mkv', 'file'));
    expect(item.state, DownloadState.failed);
    expect(item.cause, 'disk');
    expect(item.error, startsWith('Needs about '));
    expect(item.error, contains(', 1000 B free.'));
    expect(File('${item.file}.part').existsSync(), isFalse);
    d.dispose();
  });

  group('a whole series queued at once', () {
    final eps = [
      for (var season = 1; season <= 10; season++)
        for (var n = 1; n <= 20; n++) '$season:$n',
    ];

    test('every episode is listed at once, and copies are looked up only as each starts', () async {
      final d = Downloads(File('${folder.path}/list.json'))
        ..boost = 2
        ..atOnce = 3
        ..setSettings(folder: folder.path);
      addTearDown(d.dispose);
      final looked = <String>[];
      final wait = Completer<s.Stream?>();
      d.copyFinder = (item, like) {
        looked.add(item.ep!);
        return wait.future;
      };
      final asked = requests.length;
      final clock = Stopwatch()..start();
      final added = await d.addEpisodes(
        slug: 'show',
        title: 'A Show',
        like: stream('$base/film.mkv', 'file'),
        eps: eps,
        seasons: 10,
      );
      expect(added, 200);
      expect(d.items, hasLength(200));
      expect(clock.elapsed, lessThan(const Duration(seconds: 2)));
      expect(d.items.every((x) => x.url.isEmpty), isTrue, reason: 'no copy chosen yet');
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(looked, ['1:1', '1:2', '1:3'], reason: 'only those starting now are looked up');
      expect(requests.length, asked, reason: 'nothing asked of any host');
      // Queued again: nothing twice.
      expect(
        await d.addEpisodes(slug: 'show', title: 'A Show', like: stream('x', 'file'), eps: eps),
        0,
      );
    });

    test('Remove all while copies are being looked up leaves nothing behind', () async {
      final d = Downloads(File('${folder.path}/list.json'))
        ..boost = 2
        ..atOnce = 3
        ..setSettings(folder: folder.path);
      addTearDown(d.dispose);
      final wait = Completer<s.Stream?>();
      var looks = 0;
      d.copyFinder = (item, like) {
        looks++;
        return wait.future;
      };
      await d.addEpisodes(
        slug: 'show',
        title: 'A Show',
        like: stream('$base/film.mkv', 'file'),
        eps: eps,
        seasons: 10,
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(looks, 3);
      final removing = d.removeAll(d.items.where((x) => x.slug == 'show').toList());
      // The lookups answer after: nothing is downloaded or added.
      wait.complete(stream('$base/film.mkv', 'file'));
      await removing;
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(d.items, isEmpty);
      expect(looks, 3, reason: 'nothing more looked up');
      expect(requests.where((r) => r.startsWith('/film.mkv')), isEmpty);
      final left = Directory(folder.path)
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => !f.path.endsWith('list.json'));
      expect(left, isEmpty);
    });

    test('a queued episode downloads from the copy found for it', () async {
      final d = Downloads(File('${folder.path}/list.json'))
        ..boost = 2
        ..setSettings(folder: folder.path);
      addTearDown(d.dispose);
      d.copyFinder = (item, like) async => stream('$base/film.mkv', 'file');
      await d.addEpisodes(
        slug: 'show',
        title: 'A Show',
        like: stream('$base/other.mp4', 'file'),
        eps: ['1:1'],
      );
      final item = await settle(d.items.single);
      expect(item.state, DownloadState.done, reason: item.error);
      expect(item.url, '$base/film.mkv');
      expect(item.file, endsWith('A Show S01E01.mkv'));
      expect(await File(item.file).readAsBytes(), film);
    });
  });

  test('finished downloads move with the download folder, and watched ones can go', () async {
    final from = Directory('${folder.path}/old')..createSync();
    final to = '${folder.path}${Platform.pathSeparator}new';
    final d = Downloads(File('${folder.path}/list.json'))
      ..boost = 2
      ..setSettings(folder: from.path);
    addTearDown(d.dispose);
    final item = await save(d, '$base/film.mkv', 'file');
    expect(item.file, startsWith(from.path));
    d.setSettings(folder: to);
    expect(await d.moveAll(from.path, to), 1);
    expect(item.file, startsWith(to));
    expect(await File(item.file).readAsBytes(), film);
    expect(from.listSync(), isEmpty);
    expect(d.watched((key) => key == 'film'), [item]);
    expect(d.watched((key) => false), isEmpty);
  });

  test('a download with nothing saved comes back with Undo, where it was', () async {
    final d = Downloads(File('${folder.path}/list.json'))
      ..setSettings(folder: folder.path)
      ..setNetwork(false)
      ..wifiOnly = true;
    addTearDown(d.dispose);
    await d.add(slug: 'a', title: 'A', stream: stream('$base/film.mkv', 'file'), year: 1);
    await d.add(slug: 'b', title: 'B', stream: stream('$base/film.mkv?b', 'file'), year: 1);
    final first = d.items.first;
    expect(Downloads.nothingSaved(first), isTrue);
    await d.remove(first);
    expect(d.items.map((x) => x.slug), ['b']);
    d.putBack(first, 0);
    expect(d.items.map((x) => x.slug), ['a', 'b']);
  });

  test('a list the host is busy or failing for is asked again, not refused', () async {
    Downloads.retryUnit = const Duration(milliseconds: 1);
    listRefusals = 2;
    final d = Downloads(File('${folder.path}/list.json'))..setSettings(folder: folder.path);
    addTearDown(d.dispose);
    final item = await save(d, '$base/busylist/list.m3u8', 'hls');
    expect(await File(item.file).readAsBytes(), [for (final p in pieces) ...p]);
    expect(requests.where((r) => r.startsWith('/busylist/list.m3u8')).length, 3);
  });

  test('removing a download waiting to try a part again doesn’t wait the wait out', () async {
    // Four seconds before the first try again.
    final d = Downloads(File('${folder.path}/list.json'))
      ..boost = 1
      ..setSettings(folder: folder.path);
    addTearDown(d.dispose);
    final item = await start(d, '$base/broken.mkv', 'file');
    bool asked() => requests.any((r) => r.startsWith('/broken.mkv bytes=0-') && !r.endsWith('-0'));
    for (var i = 0; i < 100 && !asked(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    await Future<void>.delayed(const Duration(milliseconds: 200));
    final clock = Stopwatch()..start();
    await d.remove(item);
    expect(clock.elapsed, lessThan(const Duration(seconds: 3)));
    expect(File('${item.file}.part').existsSync(), isFalse);
  });

  test('downloads not started go to a new download folder; started ones stay', () async {
    final from = Directory('${folder.path}/old')..createSync();
    final to = '${folder.path}${Platform.pathSeparator}new';
    final d = Downloads(File('${folder.path}/list.json'))
      ..setSettings(folder: from.path)
      ..setNetwork(false);
    addTearDown(d.dispose);
    await start(d, '$base/film.mkv', 'file');
    await d.add(slug: 'show', title: 'Show', stream: stream('$base/film.mkv?1', 'file'), ep: '1:1');
    final [queued, episode] = d.items;
    // One that has begun keeps its place.
    final begun = await start(d, '$base/film.mkv?2', 'file', slug: 'begun');
    File('${begun.file}.part').writeAsStringSync('x');
    d.setSettings(folder: to);
    for (var i = 0; i < 50 && !queued.file.startsWith(to); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    String inside(Download x, String root) =>
        x.file.substring(root.length + 1).split(Platform.pathSeparator).join('/');
    expect(inside(queued, to), 'A Film film (1940).mkv');
    expect(inside(episode, to), 'Show/Show S01E01.mkv');
    expect(begun.file, startsWith(from.path));
    expect(Directory('${from.path}/Show').existsSync(), isFalse, reason: 'left empty');
  });

  test('a host without parts counts a restarted film from nothing', () async {
    final list = File('${folder.path}/list.json');
    final file = '${folder.path}${Platform.pathSeparator}Whole.mkv';
    File('$file.part').writeAsBytesSync(film.sublist(0, 3000));
    list.writeAsStringSync(
      jsonEncode({
        'items': [
          {
            'id': '1',
            'slug': 'whole',
            'title': 'Whole',
            'url': '$base/whole.mkv',
            'kind': 'file',
            'file': file,
            'headers': {'x-needed': 'yes'},
            'received': 5000,
            'total': 0,
            'ranges': false,
            'parts': [
              [0, -1, 3000],
            ],
          },
        ],
        'settings': {'folder': folder.path, 'mobileData': 'free'},
      }),
    );
    final d = Downloads(list);
    addTearDown(d.dispose);
    final item = await settle(d.items.single);
    expect(item.state, DownloadState.done, reason: item.error);
    expect(item.total, film.length);
    expect(item.received, film.length);
    expect(await File(item.file).readAsBytes(), film);
  });

  test('a finished film never replaces a file that came under its name meanwhile', () async {
    final d = Downloads(File('${folder.path}/list.json'))
      ..setSettings(folder: folder.path)
      ..setNetwork(false);
    addTearDown(d.dispose);
    final item = await start(d, '$base/film.mkv', 'file');
    final named = item.file;
    File(named).writeAsStringSync('someone else’s');
    d.setNetwork(true);
    await settle(item);
    expect(item.state, DownloadState.done, reason: item.error);
    expect(item.file, endsWith('A Film film (1940) (2).mkv'));
    expect(File(named).readAsStringSync(), 'someone else’s');
    expect(await File(item.file).readAsBytes(), film);
  });

  test('a list that can’t be read isn’t saved over, and is read again', () async {
    final list = File('${folder.path}/list.json')
      ..writeAsStringSync(
        jsonEncode({
          'items': [
            {
              'id': '1',
              'slug': 'kept',
              'title': 'Kept',
              'url': 'http://x/a.mkv',
              'file': 'a.mkv',
              'state': 'paused',
            },
          ],
        }),
      );
    final before = list.readAsStringSync();
    final reading = Downloads.readList;
    addTearDown(() => Downloads.readList = reading);
    var locked = true;
    Downloads.readList = (file) =>
        locked ? throw FileSystemException('Held by another program', file.path) : reading(file);
    final d = Downloads(list)
      ..setSettings(folder: folder.path)
      ..setNetwork(false);
    addTearDown(d.dispose);
    expect(d.items, isEmpty);
    await start(d, '$base/film.mkv', 'file');
    expect(list.readAsStringSync(), before, reason: 'nothing written over what couldn’t be read');
    d.readAgain();
    expect(d.items, hasLength(1), reason: 'still held');
    locked = false;
    d.readAgain();
    expect(d.items.map((x) => x.slug), ['kept', 'film']);
    final saved = (jsonDecode(list.readAsStringSync()) as Map)['items'] as List;
    expect(saved.map((x) => (x as Map)['slug']), ['kept', 'film']);
    // One that reads but is damaged is kept beside it.
    final damaged = File('${folder.path}/damaged.json')..writeAsStringSync('{"items": [');
    addTearDown(Downloads(damaged).dispose);
    expect(File('${damaged.path}.bad').readAsStringSync(), '{"items": [');
  });

  test('pieces are found where they were put, after the film moves to another name', () {
    final d = Download(
      id: '7',
      slug: 'film',
      title: 'Film',
      label: '',
      url: 'http://x/a.m3u8',
      kind: 'hls',
      file: '/films/Film.mp4',
    )..piecesAt = '/films/Film.7.pieces';
    d.file = '/films/Film (2).mp4';
    expect(d.piecesFolder, '/films/Film.7.pieces');
    expect(Download.fromJson(jsonDecode(jsonEncode(d.toJson()))).piecesFolder, d.piecesFolder);
  });

  test('a failed episode added again is gone, files and all, before its place is taken', () async {
    final d = Downloads(File('${folder.path}/list.json'))
      ..setSettings(folder: folder.path)
      ..setNetwork(false);
    addTearDown(d.dispose);
    final like = stream('$base/film.mkv', 'file');
    await d.addEpisodes(slug: 'show', title: 'Show', like: like, eps: ['1:1']);
    final old = d.items.single..state = DownloadState.failed;
    File('${old.file}.part')
      ..createSync(recursive: true)
      ..writeAsStringSync('old');
    expect(await d.addEpisodes(slug: 'show', title: 'Show', like: like, eps: ['1:1']), 1);
    final now = d.items.single;
    expect(now, isNot(same(old)));
    expect(now.file, old.file, reason: 'the same name, as nothing of the old one is left');
    expect(File('${old.file}.part').existsSync(), isFalse);
  });

  test('names are cut short before they’re too long for a disk', () async {
    final long = 'A very long title ' * 20;
    expect(safeName(long).length, lessThanOrEqualTo(120));
    expect(utf8.encode(safeName('字' * 200)).length, lessThanOrEqualTo(180));
    final d = Downloads(File('${folder.path}/list.json'))
      ..setSettings(folder: folder.path)
      ..setNetwork(false);
    addTearDown(d.dispose);
    await d.add(slug: 'long', title: long, stream: stream('$base/film.mkv', 'file'), year: 1999);
    final name = d.items.single.file.split(Platform.pathSeparator).last;
    expect(name, endsWith(' (1999).mkv'), reason: 'the year stays');
    expect(name.length, lessThan(120));
  });
}
