// Android's Data Saver (net_speed.dart's network, from MainActivity's networkInfo), a video file
// another app opens Watcher with (opened_file.dart), and HDR screens (best_copies_test.dart has
// the ranking). Nothing here reaches a phone or the internet: Android's answers are written out.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/access/access_client.dart' show Api;
import 'package:watcher/data/catalogue.dart' as data;
import 'package:watcher/data/store.dart';
import 'package:watcher/downloads/downloads.dart';
import 'package:watcher/downloads/smart_downloads.dart';
import 'package:watcher/player/engine.dart';
import 'package:watcher/player/hosts.dart';
import 'package:watcher/player/net_speed.dart';
import 'package:watcher/player/opened_file.dart';
import 'package:watcher/player/prefs.dart';
import 'package:watcher/player/seek_preview.dart';
import 'package:watcher/player/stream_info.dart';
import 'package:watcher/player/streams.dart';
import 'package:watcher/player/streams_ahead.dart';
import 'package:watcher/player/tester.dart';

void main() {
  late Directory folder;
  setUp(() => folder = Directory.systemTemp.createTempSync('watcher-saver-'));
  tearDown(() {
    network.value = const NetworkNow();
    OpenedFiles.reset();
    folder.deleteSync(recursive: true);
  });

  group('Data Saver', () {
    test('is part of what the network says, and counts as metered', () {
      const saving = NetworkNow(key: 'wifi:ab', metered: true, known: true, dataSaver: true);
      expect(saving == const NetworkNow(key: 'wifi:ab', metered: true, known: true), isFalse);
      network.value = saving;
      expect(dataSaverNow(), isTrue);
      expect(meteredNow(), isTrue);
    });

    test('says so to its listeners only when it changes', () {
      var heard = 0;
      void count() => heard++;
      dataSaverOn.addListener(count);
      addTearDown(() => dataSaverOn.removeListener(count));
      network.value = const NetworkNow(key: 'mobile', metered: true, known: true);
      expect(heard, 0);
      network.value = const NetworkNow(key: 'mobile', metered: true, known: true, dataSaver: true);
      expect(heard, 1);
      expect(dataSaverOn.value, isTrue);
      // Another speed estimate, Data Saver still on: nothing to say.
      network.value = const NetworkNow(
        key: 'mobile',
        metered: true,
        known: true,
        down: 1e6,
        dataSaver: true,
      );
      expect(heard, 1);
    });

    test('nothing is asked for ahead of Play', () {
      network.value = const NetworkNow(key: 'mobile', metered: true, known: true, dataSaver: true);
      final movie = data.Title(
        slug: 'saver-film',
        title: 'Saver',
        year: 2026,
        type: 'movie',
        genres: const [],
        runtime: 120,
        episodes: null,
        director: const [],
        cast: const [],
        poster: null,
      );
      // ask() leaves before it would reach the service, so it needs none.
      StreamsAhead.ask(_NoApi(), movie, null);
      expect(StreamsAhead.take('saver-film', null), isNull);
    });

    test('aims at 720p, so smaller copies come first', () {
      expect(aimFor(1080, dataSaver: true), 720);
      expect(aimFor(2160, dataSaver: true), 720);
      expect(aimFor(480, dataSaver: true), 480);
      expect(aimFor(null, dataSaver: true), 720);
      expect(aimFor(1080, dataSaver: false), 1080);
      expect(aimFor(null, dataSaver: false), isNull);
      final big = StreamInfo.of(Stream({'url': 'https://a.example/1', 'name': '1080p WEB-DL'}));
      final small = StreamInfo.of(Stream({'url': 'https://a.example/2', 'name': '720p WEB-DL'}));
      final saving = Viewing(screen: aimFor(1080, dataSaver: true));
      expect(bestScore(small, saving), lessThan(bestScore(big, saving)));
    });

    test('keeps only a little ahead, in memory', () {
      expect(Engine.storeFor(android: true, tv: false, low: false, dataSaver: true), (32, 8));
      expect(Engine.storeFor(android: true, tv: true, low: true, dataSaver: true), (24, 8));
      const gb = 1024 * 1024 * 1024;
      expect(
        Engine.storeOnDisk(lane: false, live: false, bytes: gb ~/ 4, dataSaver: true),
        isFalse,
      );
    });

    test('no smart download starts by itself while it’s on', () async {
      final list = File('${folder.path}/downloads.json')
        ..writeAsStringSync(
          jsonEncode({
            'items': [
              {
                'id': 'a',
                'slug': 'dark',
                'title': 'Dark',
                'label': '1080p',
                'url': 'http://127.0.0.1:1/a.mkv',
                'kind': 'file',
                'file': '${folder.path}/a.mkv',
                'ep': '1:1',
                'state': 'done',
                'total': 1,
                'received': 1,
              },
            ],
          }),
        );
      final downloads = Downloads(list)
        ..smart = true
        ..wifiOnly = false
        ..folder = folder.path;
      addTearDown(downloads.dispose);
      final store = Store(File('${folder.path}/w.json'));
      store.progress = {
        'dark/1:1': {'time': 300, 'duration': 3000, 'updated': 1},
      };
      final saver = ValueNotifier(true);
      final smart = SmartDownloads(
        downloads: downloads,
        store: store,
        titleOf: (slug) => data.Title(
          slug: slug,
          title: 'Dark',
          year: 2017,
          type: 'series',
          genres: const [],
          runtime: 50,
          episodes: 10,
          director: const [],
          cast: const [],
          poster: null,
        ),
        seasonsOf: (_) => [
          data.Season(1, [for (var n = 1; n <= 3; n++) data.Episode(n, null, null, null, null)]),
        ],
        saver: saver,
      );
      await smart.run();
      expect(downloads.items, hasLength(1), reason: 'nothing queued under Data Saver');
      saver.value = false;
      await smart.run();
      expect(downloads.items.length, greaterThan(1));
    });
  });

  group('a file another app opened Watcher with', () {
    test('counts as on this device: no host, no check, no test, no stills', () async {
      const url = 'fd://42';
      expect(onDevice(url), isTrue);
      expect(onDevice('fdclose://42'), isTrue);
      expect(onDevice('content://media/external/video/7'), isTrue);
      expect(onDevice('/data/user/0/dev.abhiman.watcher/files/a.mkv'), isTrue);
      expect(onDevice(r'C:\Users\me\Videos\a.mkv'), isTrue);
      expect(onDevice('https://a.example/film.mkv'), isFalse);
      expect(onDevice('http://127.0.0.1:8080/lane/1'), isFalse);
      expect(onDevice('magnet:?xt=urn:btih:abc'), isFalse);
      final s = Stream(_file().stream);
      expect(s.input, Input.local);
      expect(s.kind, 'file');
      expect(s.playsHere, isTrue);
      // The fast lane takes only web addresses; the tester likewise.
      expect(s.url.startsWith('http'), isFalse);
      expect(Tester.testable(s), isFalse);
      expect(Hosts.hostOf(url), isNull);
      // A check of it can't tell, so it opens at once rather than being skipped as missing.
      expect(await checkStream(s), isNull);
      // A second player reading the same descriptor would move the film's place in it.
      expect(SeekPreview.fits(url), isFalse);
    });

    test('is named by its file, and waits until the app is up to play', () {
      final closed = <int>[];
      OpenedFiles.closer = closed.add;
      OpenedFiles.heard({
        'id': 1,
        'url': 'fd://40',
        'name': 'Holiday 2025 1080p.mkv',
        'size': 2000,
      });
      final first = OpenedFiles.waiting.value!;
      expect(first.title, 'Holiday 2025 1080p');
      expect(OpenedFiles.href(first), '/watch/~file?f=1');
      expect(OpenedFiles.byId(1), same(first));
      // Another before the first was played: the first is let go.
      OpenedFiles.heard({'id': 2, 'url': 'fd://41', 'name': 'Trip.mp4', 'size': -1});
      expect(closed, [1]);
      expect(OpenedFiles.waiting.value!.size, isNull);
      OpenedFiles.close(OpenedFiles.byId(2)!);
      expect(closed, [1, 2]);
      // Android wouldn't hand one over: its name, to say so.
      OpenedFiles.heard({'failed': true, 'name': 'Gone.mkv'});
      expect(OpenedFiles.refused.value, 'Gone.mkv');
      expect(OpenedFile.fromMap({'name': 'x'}), isNull);
    });

    test('keeps its place on this device, by name and size', () {
      final prefs = PlayerPrefs(File('${folder.path}/player.json'));
      final f = _file();
      expect(OpenedFiles.placeOf(prefs, f), isNull);
      OpenedFiles.savePlace(prefs, f, 600, 5400);
      expect(OpenedFiles.placeOf(prefs, f), 600);
      // The same name, another size: another file.
      final other = OpenedFile(id: 9, url: 'fd://9', name: f.name, size: 1);
      expect(OpenedFiles.placeOf(prefs, other), isNull);
      // Played to its end: next time from the start.
      OpenedFiles.savePlace(prefs, f, 5380, 5400);
      expect(OpenedFiles.placeOf(prefs, f), isNull);
    });
  });
}

OpenedFile _file() =>
    const OpenedFile(id: 7, url: 'fd://42', name: 'Holiday 2025 1080p.mkv', size: 123456);

// Never reached: Data Saver stops StreamsAhead.ask first.
class _NoApi implements Api {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('asked the service');
}
