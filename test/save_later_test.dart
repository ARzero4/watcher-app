// Files saved often (save_later.dart): written a moment after the last change and away from the
// screen's thread, swapped in whole, at once as the app goes, and the right account's.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:watcher/data/account_files.dart';
import 'package:watcher/data/recent_searches.dart';
import 'package:watcher/data/save_later.dart';
import 'package:watcher/data/source_checks.dart';
import 'package:watcher/data/ui_memory.dart';

void main() {
  late Directory dir;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('watcher-save-later-');
    SaveLater.later = true;
  });
  tearDown(() async {
    // Nothing left waiting to write into the folder as it goes.
    SaveLater.flushAllNow();
    SaveLater.later = false;
    dir.deleteSync(recursive: true);
  });

  File at(String name) => File(p.join(dir.path, name));

  test(
    'a change is kept in memory, written once the changes rest, and flushed on demand',
    () async {
      final memory = UiMemory(at('ui.json'))
        ..set('lastPlace', '/movies')
        ..set('lastScroll', 120.0);
      expect(at('ui.json').existsSync(), isFalse, reason: 'not written at each change');
      expect(memory.get<String>('lastPlace'), '/movies');
      await memory.flush();
      expect(jsonDecode(at('ui.json').readAsStringSync()), {
        'lastPlace': '/movies',
        'lastScroll': 120.0,
      });
      expect(
        at('ui.json.saving').existsSync(),
        isFalse,
        reason: 'swapped in, nothing left beside it',
      );

      // Written by itself a second after the last change.
      memory.set('lastScroll', 300.0);
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      expect(jsonDecode(at('ui.json').readAsStringSync())['lastScroll'], 300.0);
    },
  );

  test('as the app goes, everything waiting is written at once', () async {
    final searches = RecentSearches(at('searches.json'))..add('dune');
    final memory = UiMemory(at('ui.json'))..set('hero', 'random');
    expect(at('searches.json').existsSync(), isFalse);
    SaveLater.flushAllNow();
    expect(jsonDecode(at('searches.json').readAsStringSync()), ['dune']);
    expect(jsonDecode(at('ui.json').readAsStringSync()), {'hero': 'random'});
    // The awaitable kind too.
    searches.add('alien');
    memory.set('hero', 'pick');
    await SaveLater.flushAll();
    expect(jsonDecode(at('searches.json').readAsStringSync()), ['alien', 'dune']);
    expect(jsonDecode(at('ui.json').readAsStringSync()), {'hero': 'pick'});
  });

  test('a write on its way doesn’t land over a newer one made at once', () async {
    final memory = UiMemory(at('ui.json'))..set('hero', 'random');
    final slow = memory.flush();
    // Made directly while the first was being written (the app closing, say).
    memory.set('hero', 'pick');
    SaveLater.flushAllNow();
    await slow;
    await memory.flush();
    expect(jsonDecode(at('ui.json').readAsStringSync()), {'hero': 'pick'});
  });

  test('changes waiting when another account signs in go aside with the one they were', () {
    final searches = RecentSearches(at('searches.json'))..add('dune');
    parkAccountFiles(dir.path, from: 'ana', to: 'ben');
    searches.reload();
    expect(searches.words, isEmpty);
    final parked = File(p.join(accountFolder(dir.path, 'ana'), 'searches.json'));
    expect(jsonDecode(parked.readAsStringSync()), ['dune']);
    // Nothing of ana's is written into ben's file afterwards.
    SaveLater.flushAllNow();
    expect(at('searches.json').existsSync(), isFalse);
  });

  test(
    'a large file’s text is made on a thread of its own, the same as it would be here',
    () async {
      var now = DateTime.utc(2026, 12, 1);
      final checks = SourceChecks(clock: () => now)..open(at('sources.json'));
      final titles = {
        for (var i = 0; i < 3000; i++)
          't-$i': {'ok': i.isEven, 'at': now.subtract(Duration(minutes: i)).toIso8601String()},
      };
      checks
        ..timers = false
        ..begin((slugs) async => throw UnimplementedError());
      // What the service said, taken as send() takes it.
      checks.take(titles);
      expect(at('sources.json').existsSync(), isFalse, reason: 'written half a minute on');
      await checks.flush();
      final kept = jsonDecode(at('sources.json').readAsStringSync()) as Map<String, dynamic>;
      expect(kept, hasLength(3000));
      expect(kept['t-2'], [
        1,
        now.subtract(const Duration(minutes: 2)).millisecondsSinceEpoch ~/ 1000,
      ]);
      expect(SourceChecks(clock: () => now)..open(at('sources.json')), isNotNull);
      now = now.add(const Duration(days: 1));
      final again = SourceChecks(clock: () => now)..open(at('sources.json'));
      expect(again.due('t-0'), isFalse);
      expect(again.due('never-seen'), isTrue);
    },
  );

  test('a file changed every moment is still written once each wait', () async {
    var n = 0;
    final saver = SaveLater(at('busy.json'), () => {'n': n}, restart: false);
    for (var i = 0; i < 15; i++) {
      n = i;
      saver.soon();
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(at('busy.json').existsSync(), isTrue, reason: 'not put off by each change');
    await saver.flush();
    expect(jsonDecode(at('busy.json').readAsStringSync()), {'n': 14});
  });

  test('a write the disk refused is tried again by itself', () async {
    final file = at('held.json');
    final saver = SaveLater(
      file,
      () => {
        'list': ['heat'],
      },
      wait: Duration.zero,
    );
    // A folder where its new copy goes: every write fails.
    final blocking = Directory('${file.path}.saving')..createSync();
    saver.soon();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(file.existsSync(), isFalse);
    expect(saver.pending, isTrue);
    blocking.deleteSync();
    await Future<void>.delayed(const Duration(seconds: 3));
    expect(jsonDecode(file.readAsStringSync()), {
      'list': ['heat'],
    });
  });
}
