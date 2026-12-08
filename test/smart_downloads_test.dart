// Smart downloads: the episode being watched and the next two come by themselves, and episodes
// before it, finished more than a week ago, are let go. Only when it's turned on.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/data/catalogue.dart';
import 'package:watcher/data/store.dart';
import 'package:watcher/downloads/downloads.dart';
import 'package:watcher/downloads/smart_downloads.dart';

void main() {
  late Directory folder;
  setUp(() => folder = Directory.systemTemp.createTempSync('watcher-smart-'));
  tearDown(() => folder.deleteSync(recursive: true));

  Map<String, Object?> item(String id, String ep, {String state = 'done', String cause = ''}) {
    final file = '${folder.path}/$id.mkv';
    File(file).writeAsBytesSync([0]);
    return {
      'id': id,
      'slug': 'dark',
      'title': 'Dark',
      'label': '1080p',
      'url': 'http://127.0.0.1:1/$id.mkv',
      'kind': 'file',
      'file': file,
      'ep': ep,
      'state': state,
      'cause': cause,
      'total': 1,
      'received': 1,
    };
  }

  test('the one being watched and two more come; long-finished ones before it go', () async {
    final list = File('${folder.path}/downloads.json')
      ..writeAsStringSync(
        jsonEncode({
          'items': [item('a', '1:1'), item('b', '1:2'), item('c', '1:3')],
        }),
      );
    final downloads = Downloads(list);
    addTearDown(downloads.dispose);
    final store = Store(File('${folder.path}/w.json'));
    final now = DateTime(2026, 11, 20);
    // 1:1 finished long ago, 1:2 finished yesterday, 1:3 marked "not watched" long ago (no time
    // kept: it stays), 1:4 being watched.
    store.progress = {
      'dark/1:1': {
        'time': 2900,
        'duration': 0,
        'updated': DateTime(2026, 11, 1).millisecondsSinceEpoch,
      },
      'dark/1:2': {
        'time': 2900,
        'duration': 0,
        'updated': DateTime(2026, 11, 19).millisecondsSinceEpoch,
      },
      'dark/1:3': {
        'time': 0,
        'duration': 0,
        'updated': DateTime(2026, 11, 1).millisecondsSinceEpoch,
      },
      'dark/1:4': {'time': 300, 'duration': 3000, 'updated': now.millisecondsSinceEpoch},
    };
    final seasons = [
      Season(1, [for (var n = 1; n <= 10; n++) Episode(n, null, null, null, null)]),
    ];
    final smart = SmartDownloads(
      downloads: downloads,
      store: store,
      titleOf: (_) => null,
      seasonsOf: (_) => seasons,
      clock: () => now,
    );
    final plan = smart.planFor('dark');
    expect(plan.fetch, ['1:4', '1:5', '1:6']);
    expect(plan.drop.map((d) => d.ep), ['1:1']);
    // Not watching it now: nothing either way.
    store.progress = {};
    expect(smart.planFor('dark').fetch, isEmpty);
    expect(downloads.smart, isFalse);
  });

  test('a failed episode is resumed, keeping what it has; one whose link went is fetched anew', () {
    final list = File('${folder.path}/downloads.json')
      ..writeAsStringSync(
        jsonEncode({
          'items': [
            item('a', '1:4', state: 'failed'),
            item('b', '1:5', state: 'failed', cause: 'link'),
          ],
          'settings': {'wifiOnly': true},
        }),
      );
    final downloads = Downloads(list)..setNetwork(false);
    addTearDown(downloads.dispose);
    final store = Store(File('${folder.path}/w.json'))
      ..progress = {
        'dark/1:4': {'time': 300, 'duration': 3000, 'updated': 1},
      };
    final smart = SmartDownloads(
      downloads: downloads,
      store: store,
      titleOf: (_) => null,
      seasonsOf: (_) => [
        Season(1, [for (var n = 1; n <= 10; n++) Episode(n, null, null, null, null)]),
      ],
    );
    final plan = smart.planFor('dark');
    expect(plan.resume.map((d) => d.ep), ['1:4']);
    expect(plan.fetch, ['1:5', '1:6']);
  });

  test('nothing is resumed or added while downloads are held', () async {
    final list = File('${folder.path}/downloads.json')
      ..writeAsStringSync(
        jsonEncode({
          'items': [item('a', '1:4', state: 'failed')],
          'settings': {'smart': true, 'wifiOnly': false},
        }),
      );
    final downloads = Downloads(list);
    addTearDown(downloads.dispose);
    downloads.holdFor('Android stopped downloads.');
    final store = Store(File('${folder.path}/w.json'))
      ..progress = {
        'dark/1:4': {'time': 300, 'duration': 3000, 'updated': 1},
      };
    final smart = SmartDownloads(
      downloads: downloads,
      store: store,
      titleOf: (_) => Title(
        slug: 'dark',
        title: 'Dark',
        year: 2017,
        type: 'series',
        genres: const [],
        runtime: null,
        episodes: null,
        director: const [],
        cast: const [],
        poster: null,
      ),
      seasonsOf: (_) => [
        Season(1, [for (var n = 1; n <= 10; n++) Episode(n, null, null, null, null)]),
      ],
    );
    await smart.run();
    expect(downloads.items.single.state, DownloadState.failed);
    expect(downloads.held, isNotEmpty);
    expect(downloads.items, hasLength(1), reason: 'nothing added');
  });

  testWidgets('a look comes within 20 seconds even while downloads change every second', (
    tester,
  ) async {
    final list = File('${folder.path}/downloads.json')
      ..writeAsStringSync(
        jsonEncode({
          'items': [item('a', '1:1')],
          'settings': {'smart': true, 'wifiOnly': false},
        }),
      );
    final downloads = Downloads(list);
    final store = Store(File('${folder.path}/w.json'));
    var looks = 0;
    final smart = SmartDownloads(
      downloads: downloads,
      store: store,
      titleOf: (_) {
        looks++;
        return null;
      },
      seasonsOf: (_) => const [],
    )..watch();
    for (var s = 0; s < 45; s++) {
      // What a download's progress does every second.
      downloads.setSettings(limit: 0);
      await tester.pump(const Duration(seconds: 1));
    }
    expect(looks, inInclusiveRange(2, 3));
    smart.dispose();
    downloads.dispose();
    store.dispose();
  });
}
