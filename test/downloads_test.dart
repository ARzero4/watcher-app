// Downloads against a local host: a plain file in parts, encrypted HLS with its own sound, and
// DASH from a template. Nothing here reaches the internet.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pointycastle/export.dart';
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
  final requests = <String>[];
  // How many times the key is refused before it's given.
  var keyRefusals = 0;
  // How many parts of /film.mkv end at half what they say before the rest is sent whole.
  var shortParts = 0;

  setUp(() async {
    requests.clear();
    keyRefusals = 0;
    shortParts = 0;
    folder = await Directory.systemTemp.createTemp('watcher-downloads-');
    server = await HttpServer.bind('127.0.0.1', 0);
    base = 'http://127.0.0.1:${server.port}';
    server.listen((request) async {
      final r = request.response;
      final path = request.uri.path;
      requests.add('$path ${request.headers.value('range') ?? ''}');
      if (request.headers.value('x-needed') != 'yes') {
        r.statusCode = 403;
        return r.close();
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

  test('a host that ignores ranges, or gives no total, sends the film whole', () async {
    final d = Downloads(File('${folder.path}/list.json'))
      ..setSettings(boost: 4, folder: folder.path);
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
      ..setSettings(boost: 2, folder: folder.path);
    final item = await save(d, '$base/film.mkv', 'file');
    expect(await File(item.file).readAsBytes(), film);
    expect(item.file, endsWith('A Film (1940).mkv'));
    expect(item.parts.length, 2);
    expect(requests.where((r) => r.startsWith('/film.mkv bytes=')).length, greaterThanOrEqualTo(3));
    d.dispose();
  });

  test('encrypted HLS is decrypted, joined in order, and keeps the chosen sound', () async {
    final d = Downloads(File('${folder.path}/list.json'))
      ..language = 'hin'
      ..setSettings(boost: 3, folder: folder.path);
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
      ..language = 'hin'
      ..setSettings(boost: 1, folder: folder.path);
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
    Future<Fetched> text(String url) async => (url: url, text: '''<?xml version="1.0"?>
<MPD type="static" mediaPresentationDuration="PT20S">
 <Period>
  <AdaptationSet contentType="video" mimeType="video/mp4">
   <SegmentTemplate timescale="1" media="v-\$Time\$.m4s">
    <SegmentTimeline><S t="0" d="4" r="-1"/><S t="12" d="2"/><S d="3" r="-1"/></SegmentTimeline>
   </SegmentTemplate>
   <Representation id="v" bandwidth="1"/>
  </AdaptationSet>
 </Period>
</MPD>''');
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
      ..setSettings(folder: folder.path, wifiOnly: true)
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

  test('HLS saved under a name a kept file already has takes another', () async {
    File('${folder.path}/A Film (1940).ts').writeAsStringSync('kept');
    final d = Downloads(File('${folder.path}/list.json'))
      ..language = 'hin'
      ..setSettings(boost: 2, folder: folder.path);
    final item = await save(d, '$base/hls/master.m3u8', 'hls');
    expect(item.file, endsWith('A Film (1940) (2).ts'));
    expect(item.audio, endsWith('A Film (1940) (2).sound.ts'));
    expect(item.language, 'hin');
    expect(File('${folder.path}/A Film (1940).ts').readAsStringSync(), 'kept');
    d.dispose();
  });

  test('removing a running download waits for it to let go, then deletes its parts', () async {
    final d = Downloads(File('${folder.path}/list.json'))
      ..setSettings(boost: 2, limit: 512 * 1024, folder: folder.path);
    await d.add(
      slug: 'film',
      title: 'A Film',
      stream: s.Stream({
        'url': '$base/film.mkv',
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

  test('a series keeps its episodes in a folder, with one for each season when there are more', () async {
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
      return d.items.last.file.substring(folder.path.length + 1).split(Platform.pathSeparator).join('/');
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
    expect(File(d.items.last.file).parent.path, folder.path, reason: 'films stay where they were');
    // The season and show folders go with their last episode, and only when empty.
    final episode = d.items.first;
    File(episode.file).writeAsStringSync('x');
    File(d.items[1].file).writeAsStringSync('x');
    await Downloads.deleteFiles(episode);
    expect(Directory('${folder.path}/The Show/Season 2').existsSync(), isFalse);
    expect(Directory('${folder.path}/The Show').existsSync(), isTrue, reason: 'season 1 is still in it');
    await Downloads.deleteFiles(d.items[1]);
    expect(Directory('${folder.path}/The Show').existsSync(), isFalse);
  });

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

  s.Stream stream(String url, String kind) => s.Stream({
    'url': url,
    'kind': kind,
    'name': kind,
    'addon': 'Test',
    'headers': {'x-needed': 'yes'},
  });

  Future<Download> settle(Download item) async {
    for (var i = 0; i < 300 && item.state != DownloadState.done && item.state != DownloadState.failed; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    return item;
  }

  test('a part the host ends short carries on from where it stopped, never left with zeros', () async {
    shortParts = 2;
    final d = Downloads(File('${folder.path}/list.json'))
      ..setSettings(boost: 2, folder: folder.path);
    final item = await save(d, '$base/film.mkv', 'file');
    expect(await File(item.file).readAsBytes(), film);
    expect(item.parts.every((p) => p[2] == p[1] - p[0] + 1), isTrue);
    d.dispose();
  });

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
      ..language = 'hin'
      ..setSettings(folder: folder.path, wifiOnly: true)
      ..setNetwork(false);
    await d.add(slug: 'film', title: 'A Film', stream: stream('$base/hls/master.m3u8', 'hls'), year: 1940);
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

  test('a folder that can’t be written to says so at once, without asking the host again', () async {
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
  });

  test('a damaged item in the saved list is skipped, and the rest kept', () {
    final list = File('${folder.path}/list.json')
      ..writeAsStringSync(
        jsonEncode({
          'items': [
            {'id': '1', 'slug': 'a', 'title': 'A', 'url': 'http://x/a.mkv', 'file': 'a.mkv', 'state': 'paused'},
            {'id': 2, 'slug': null},
            'nonsense',
          ],
          'settings': {'boost': 'many', 'atOnce': 2},
        }),
      );
    final d = Downloads(list);
    expect(d.items.map((i) => i.id), ['1']);
    expect(d.atOnce, 2);
    expect(d.boost, 4);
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
      ..setSettings(folder: folder.path, wifiOnly: true)
      ..setNetwork(false);
    await Future.wait([
      for (var i = 0; i < 5; i++)
        d.add(slug: 'show', title: 'Show', stream: stream('http://a/$i.mkv', 'file'), ep: '1:$i'),
    ]);
    expect(d.items.map((i) => i.id).toSet().length, 5);
    d.dispose();
  });
}
