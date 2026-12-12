// HLS pieces joined into the film as they arrive, against a local host: the film is the pieces
// in order, a pause or a crash at any point carries on to an exact file, and the disk never holds
// much more than one copy. Nothing here reaches the internet.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/downloads/downloads.dart';
import 'package:watcher/player/streams.dart' as s;

Uint8List filled(int length, int seed) =>
    Uint8List.fromList(List.generate(length, (i) => (i * 31 + seed) & 0xff));

void main() {
  late HttpServer server;
  late Directory folder;
  late String base;
  final requests = <String>[];
  // The order pieces were sent in full.
  final sent = <int>[];
  // How long the host waits before sending piece i.
  Duration Function(int i) delayOf = (_) => Duration.zero;
  // Pieces from this one on wait until [release] completes.
  int? holdFrom;
  var release = Completer<void>();

  // Piece i of a list whose pieces are [size] bytes, and the start piece as -1.
  Uint8List piece(int i, int size) => filled(size, i + 1000);
  Uint8List film(int n, int size, {bool start = false}) => Uint8List.fromList([
    if (start) ...piece(-1, size),
    for (var i = 0; i < n; i++) ...piece(i, size),
  ]);

  setUp(() async {
    requests.clear();
    sent.clear();
    delayOf = (_) => Duration.zero;
    holdFrom = null;
    release = Completer<void>();
    Downloads.retryUnit = const Duration(milliseconds: 50);
    Downloads.isDebrid = (_) => false;
    folder = await Directory.systemTemp.createTemp('watcher-join-');
    server = await HttpServer.bind('127.0.0.1', 0);
    base = 'http://127.0.0.1:${server.port}';
    server.listen((request) async {
      final r = request.response;
      final path = request.uri.path;
      requests.add(path);
      try {
        // /join/list-<pieces>-<size>[-start].m3u8
        final list = RegExp(r'^/join/list-(\d+)-(\d+)(-start)?\.m3u8$').firstMatch(path);
        final one = RegExp(r'^/join/p(-?\d+)-(\d+)\.(ts|mp4)$').firstMatch(path);
        if (list != null) {
          final n = int.parse(list[1]!), size = int.parse(list[2]!);
          final ext = list[3] != null ? 'mp4' : 'ts';
          r.write(
            '#EXTM3U\n'
            '${list[3] != null ? '#EXT-X-MAP:URI="p-1-$size.mp4"\n' : ''}'
            '${[for (var i = 0; i < n; i++) '#EXTINF:4,\np$i-$size.$ext\n'].join()}'
            '#EXT-X-ENDLIST\n',
          );
        } else if (one != null) {
          final i = int.parse(one[1]!), size = int.parse(one[2]!);
          await Future<void>.delayed(delayOf(i));
          if (holdFrom != null && i >= holdFrom!) await release.future;
          r.contentLength = size;
          r.add(piece(i, size));
          await r.close();
          sent.add(i);
          return;
        } else {
          r.statusCode = 404;
        }
        await r.close();
      } on Object {
        // The download let go of the piece.
      }
    });
  });

  tearDown(() async {
    if (!release.isCompleted) release.complete();
    await server.close(force: true);
    await folder.delete(recursive: true);
  });

  s.Stream stream(String url) =>
      s.Stream({'url': url, 'kind': 'hls', 'name': 'hls', 'addon': 'Test'});

  Future<Download> settle(Download item) async {
    for (
      var i = 0;
      i < 600 && item.state != DownloadState.done && item.state != DownloadState.failed;
      i++
    ) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    return item;
  }

  Future<void> until(bool Function() ok) async {
    for (var i = 0; i < 400 && !ok(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(ok(), isTrue);
  }

  // What the note beside the pieces claims for the picture: pieces joined, and the length after.
  (int, int) noted(Download item) {
    final line = File('${item.piecesFolder}/joined')
        .readAsLinesSync()
        .firstWhere((l) => l.startsWith('v '));
    final words = line.split(' ');
    return (int.parse(words[1]), int.parse(words[2]));
  }

  File joinedFile(Download item) => File('${item.piecesFolder}/v.joined');
  File pieceFile(Download item, int i) => File('${item.piecesFolder}/v-$i');

  // Starts a download of [n] pieces of [size] bytes, held at piece [hold], and pauses it once
  // every piece before that is in.
  Future<(Downloads, Download)> pausedAt(int n, int size, int hold) async {
    holdFrom = hold;
    final d = Downloads(File('${folder.path}/list.json'))
      ..boost = 3
      ..setSettings(folder: folder.path);
    await d.add(slug: 'film', title: 'A Film', stream: stream('$base/join/list-$n-$size.m3u8'));
    final item = d.items.single;
    await until(() => item.piecesDone == hold);
    d.pause(item);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    return (d, item);
  }

  test('pieces that arrive out of order are joined in order, the start piece first', () async {
    // The earlier the piece, the longer it takes: later ones are in first.
    delayOf = (i) => Duration(milliseconds: (40 - i) * 4);
    final d = Downloads(File('${folder.path}/list.json'))
      ..boost = 6
      ..setSettings(folder: folder.path);
    await d.add(
      slug: 'film',
      title: 'A Film',
      stream: stream('$base/join/list-40-3001-start.m3u8'),
    );
    final item = await settle(d.items.single);
    expect(item.state, DownloadState.done, reason: item.error);
    expect(item.file, endsWith('.mp4'));
    expect(await File(item.file).readAsBytes(), film(40, 3001, start: true));
    expect(item.piecesDone, item.pieces);
    expect(item.pieces, 41);
    final order = sent.where((i) => i >= 0).toList();
    expect(order, isNot(orderedEquals([...order]..sort())), reason: 'they did come out of order');
    expect(Directory(item.piecesFolder).existsSync(), isFalse);
    d.dispose();
  });

  test('paused part way, the note claims only what is joined, and it carries on exactly', () async {
    final (d, item) = await pausedAt(40, 5003, 20);
    final (count, length) = noted(item);
    expect(count, inInclusiveRange(1, 20));
    expect(length, count * 5003);
    // What the note claims is on disk, in order; what it doesn't is still a piece.
    final joined = joinedFile(item).readAsBytesSync();
    expect(joined.length, greaterThanOrEqualTo(length));
    expect(joined.sublist(0, length), film(count, 5003));
    for (var i = 0; i < 20; i++) {
      expect(pieceFile(item, i).existsSync(), i >= count, reason: 'piece $i');
    }
    expect(item.piecesDone, 20);
    requests.clear();
    release.complete();
    d.resume(item);
    await settle(item);
    expect(item.state, DownloadState.done, reason: item.error);
    expect(await File(item.file).readAsBytes(), film(40, 5003));
    expect(item.piecesDone, item.pieces);
    // Nothing joined or fetched before was asked for again.
    final asked = {
      for (final r in requests)
        if (RegExp(r'/p(\d+)-').firstMatch(r) case final m?) int.parse(m[1]!),
    };
    expect(asked.where((i) => i < 20), isEmpty);
    d.dispose();
  });

  test('a crash between joining and the note carries on to an exact file after a restart', () async {
    final (d, item) = await pausedAt(40, 4099, 24);
    d.dispose();
    final (count, _) = noted(item);
    expect(count, greaterThan(4));
    // As a crash leaves it: pieces joined after the note was last written are still in the file
    // and still on disk, the note claiming fewer. Half a piece more went in before the power went.
    final claimed = count ~/ 2;
    File('${item.piecesFolder}/joined').writeAsStringSync('v $claimed ${claimed * 4099}');
    for (var i = claimed; i < count; i++) {
      pieceFile(item, i).writeAsBytesSync(piece(i, 4099));
    }
    joinedFile(item).writeAsBytesSync(piece(99, 2000), mode: FileMode.append);
    // A piece the note claims, written before the crash could delete it.
    pieceFile(item, 0).writeAsBytesSync(piece(0, 4099));
    requests.clear();
    holdFrom = null;
    final again = Downloads(File('${folder.path}/list.json'))..setSettings(folder: folder.path);
    final back = again.items.single;
    again.resume(back);
    await settle(back);
    expect(back.state, DownloadState.done, reason: back.error);
    expect(await File(back.file).readAsBytes(), film(40, 4099));
    expect(back.piecesDone, back.pieces);
    final asked = {
      for (final r in requests)
        if (RegExp(r'/p(\d+)-').firstMatch(r) case final m?) int.parse(m[1]!),
    };
    expect(asked.where((i) => i < 24), isEmpty, reason: 'every piece it had was used');
    again.dispose();
  });

  test('a joined file shorter than its note claims is not trusted', () async {
    final (d, item) = await pausedAt(30, 2048, 15);
    final (count, length) = noted(item);
    expect(count, greaterThan(0));
    // Something cut the file short: what it had is fetched again rather than stitched past.
    final raf = joinedFile(item).openSync(mode: FileMode.append)..truncateSync(length - 100);
    raf.closeSync();
    release.complete();
    d.resume(item);
    await settle(item);
    expect(item.state, DownloadState.done, reason: item.error);
    expect(await File(item.file).readAsBytes(), film(30, 2048));
    d.dispose();
  });

  test('the disk holds little more than one copy of the film as it arrives', () async {
    const n = 96, size = 1024 * 1024;
    final d = Downloads(File('${folder.path}/list.json'))
      ..boost = 6
      ..setSettings(folder: folder.path);
    await d.add(slug: 'film', title: 'A Film', stream: stream('$base/join/list-$n-$size.m3u8'));
    final item = d.items.single;
    var peak = 0, looked = 0;
    final watch = Timer.periodic(const Duration(milliseconds: 3), (_) {
      var used = 0;
      try {
        for (final f in folder.listSync(recursive: true).whereType<File>()) {
          try {
            used += f.lengthSync();
          } on FileSystemException {
            // Gone meanwhile.
          }
        }
      } on FileSystemException {
        return;
      }
      if (used > peak) peak = used;
      // The note never claims more than the file has.
      try {
        final (count, length) = noted(item);
        looked++;
        expect(joinedFile(item).lengthSync(), greaterThanOrEqualTo(length));
        expect(count * size, length);
      } on FileSystemException {
        // Not written yet, or being swapped.
      } on StateError {
        // Being written.
      }
    });
    await settle(item);
    watch.cancel();
    expect(item.state, DownloadState.done, reason: item.error);
    expect(File(item.file).lengthSync(), n * size);
    expect(peak, lessThan(n * size * 1.4), reason: 'peak ${peak ~/ size} MB');
    expect(looked, greaterThan(0), reason: 'the note was seen part way');
    d.dispose();
  });
}
