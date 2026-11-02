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

  setUp(() async {
    requests.clear();
    keyRefusals = 0;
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
          r.add(film.sublist(from, to + 1));
        }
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

  test('live and protected streams say why they can’t be saved', () async {
    Future<String> text(String body) async => body;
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

  test('removing a download deletes everything it put on disk, and nothing else', () async {
    final dir = await Directory.systemTemp.createTemp('watcher-remove-');
    final film = '${dir.path}/Film (2001).mp4';
    final kept = File('${dir.path}/Someone else.mp4')..writeAsStringSync('mine');
    for (final path in [film, '$film.part', '${dir.path}/Film (2001).sound.m4a']) {
      File(path).writeAsStringSync('x');
    }
    Directory('$film.pieces').createSync();
    File('$film.pieces/v-0').writeAsStringSync('x');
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
}
