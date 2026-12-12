import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/downloads/downloads.dart';

void main() {
  test('a folder chosen for downloads is checked by writing to it, and made if missing', () async {
    final dir = Directory.systemTemp.createTempSync('folder');
    addTearDown(() => dir.deleteSync(recursive: true));
    final made = '${dir.path}${Platform.pathSeparator}Films';
    expect(await Downloads.canWrite(made), isTrue);
    expect(Directory(made).existsSync(), isTrue);
    // Nothing is left behind by the check.
    expect(Directory(made).listSync(), isEmpty);
    // A "folder" that's really a file can't be written to.
    final file = File('${dir.path}${Platform.pathSeparator}film.mkv')..writeAsStringSync('x');
    expect(await Downloads.canWrite('${file.path}${Platform.pathSeparator}inside'), isFalse);
  });

  test('a chosen folder is kept between starts, and cleared back to the app\'s own', () async {
    final dir = Directory.systemTemp.createTempSync('folder');
    addTearDown(() => dir.deleteSync(recursive: true));
    final list = File('${dir.path}${Platform.pathSeparator}list.json');
    // Each list starts its queue a moment after it's made, so it's let go after that.
    Future<void> close(Downloads d) async {
      await Future<void>.delayed(Duration.zero);
      d.dispose();
    }

    await close(Downloads(list)..setSettings(folder: '${dir.path}/Films'));
    final again = Downloads(list);
    expect(again.folder, '${dir.path}/Films');
    expect(await again.place, '${dir.path}/Films');
    await close(again..setSettings(folder: ''));
    final last = Downloads(list);
    expect(last.folder, '');
    await close(last);
  });

  test('a quiet torrent download waits for peers; other failures still give up', () {
    expect(Downloads.keepsWaiting('torrent', TimeoutException('quiet')), isTrue);
    expect(Downloads.keepsWaiting('torrent', const SocketException('helper gone')), isFalse);
    expect(Downloads.keepsWaiting('file', TimeoutException('quiet')), isFalse);
    final d = Download(
      id: '1',
      slug: 's',
      title: 'T',
      label: '',
      url: 'magnet:?xt=urn:btih:1',
      kind: 'torrent',
      file: 'x.mkv',
    )..state = DownloadState.downloading;
    // Not said before it has been still a while.
    expect(d.waitingForPeers, isFalse);
  });

  test('a torrent no one sends anything gives its place to what waits, and goes behind it', () {
    final dir = Directory.systemTemp.createTempSync('folder');
    addTearDown(() => dir.deleteSync(recursive: true));
    // Off Wi-Fi nothing starts by itself, so the queue stays as it's set here.
    final d = Downloads(File('${dir.path}${Platform.pathSeparator}list.json'))
      ..setSettings(folder: dir.path, mobileData: MobileData.wifi)
      ..setNetwork(false);
    addTearDown(d.dispose);
    Download item(String id, String kind) => Download(
      id: id,
      slug: id,
      title: id,
      label: '',
      url: 'http://x/$id',
      kind: kind,
      file: '${dir.path}/$id.mkv',
    );
    final torrent = item('t', 'torrent')
      ..state = DownloadState.downloading
      ..peers = 0
      ..stillFor = Downloads.peerlessFor.inSeconds - 2;
    final other = item('o', 'file');
    final last = item('l', 'file')..state = DownloadState.done;
    d.items.addAll([torrent, other, last]);
    d.tick();
    expect(torrent.state, DownloadState.downloading, reason: 'not still for long enough yet');
    // A torrent with someone sending keeps its place, however slowly it moves.
    torrent.peers = 1;
    d.tick();
    expect(torrent.state, DownloadState.downloading);
    torrent.peers = 0;
    d.tick();
    expect(torrent.state, DownloadState.queued);
    expect(d.items, [other, torrent, last]);
  });

  test('a torrent still waiting for peers keeps its place when nothing else waits', () {
    final dir = Directory.systemTemp.createTempSync('folder');
    addTearDown(() => dir.deleteSync(recursive: true));
    final d = Downloads(File('${dir.path}${Platform.pathSeparator}list.json'))
      ..setSettings(folder: dir.path, mobileData: MobileData.wifi)
      ..setNetwork(false);
    addTearDown(d.dispose);
    final torrent =
        Download(
            id: 't',
            slug: 't',
            title: 't',
            label: '',
            url: 'magnet:?xt=urn:btih:1',
            kind: 'torrent',
            file: '${dir.path}/t.mkv',
          )
          ..state = DownloadState.downloading
          ..peers = 0
          ..stillFor = Downloads.peerlessFor.inSeconds * 2;
    d.items.add(torrent);
    d.tick();
    expect(torrent.state, DownloadState.downloading);
  });

  test('downloads Android stopped in the background pause with the reason until resumed', () {
    final dir = Directory.systemTemp.createTempSync('folder');
    addTearDown(() => dir.deleteSync(recursive: true));
    final d = Downloads(File('${dir.path}${Platform.pathSeparator}list.json'))
      ..setSettings(folder: dir.path, mobileData: MobileData.wifi)
      ..setNetwork(false);
    addTearDown(d.dispose);
    final film = Download(
      id: 'f',
      slug: 'f',
      title: 'f',
      label: '',
      url: 'http://x/f.mkv',
      kind: 'file',
      file: '${dir.path}/f.mkv',
    );
    d.items.add(film);
    d.holdFor('Android stopped downloads.');
    expect(film.state, DownloadState.paused);
    expect(d.held, 'Android stopped downloads.');
    d.resumeAll();
    expect(film.state, DownloadState.queued);
    expect(d.held, isEmpty);
  });
}
