// Tidying the device (lib/data/tidy.dart), in temporary folders: what's no longer needed goes,
// and what's in use, kept, new or not Watcher's stays.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:watcher/data/tidy.dart';
import 'package:watcher/player/prefs.dart';
import 'package:watcher/player/skip_store.dart';

final _now = DateTime.now();
final _twoDays = _now.subtract(const Duration(days: 2));
final _tenDays = _now.subtract(const Duration(days: 10));

late Directory root;

String at(String path) => '${root.path}/$path';

File put(String path, {String text = 'x', DateTime? modified}) {
  final f = File(at(path))
    ..createSync(recursive: true)
    ..writeAsStringSync(text);
  if (modified != null) f.setLastModifiedSync(modified);
  return f;
}

bool here(String path) => FileSystemEntity.typeSync(at(path)) != FileSystemEntityType.notFound;

// A catalogue that passes the check, with a record for each of [titles] (slug: IMDb id).
void catalogue(String path, {Map<String, String> titles = const {'a-film': 'tt1'}}) {
  final db = sqlite3.open(path)
    ..execute('CREATE TABLE pages (key TEXT PRIMARY KEY, page TEXT)')
    ..execute('CREATE TABLE titles (at INTEGER PRIMARY KEY, slug TEXT)')
    ..execute('CREATE TABLE details (slug TEXT PRIMARY KEY, record TEXT NOT NULL)')
    ..execute('CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT)')
    ..execute("INSERT INTO pages VALUES ('genres', '[\"Drama\"]')")
    ..execute("INSERT INTO meta VALUES ('version', 'v2')");
  var n = 0;
  for (final e in titles.entries) {
    db
      ..execute('INSERT INTO titles VALUES (?, ?)', [n++, e.key])
      ..execute('INSERT INTO details VALUES (?, ?)', [
        e.key,
        jsonEncode({'title': e.key, 'tconst': e.value}),
      ]);
  }
  db.close();
}

TidyPlaces places({
  String? downloads,
  Set<String> kept = const {},
  bool catalogueUpdating = false,
}) => TidyPlaces(
  support: at('support'),
  cache: at('cache'),
  temp: at('temp'),
  version: '1.0.18',
  started: _now.subtract(const Duration(minutes: 1)),
  catalogue: at('support/watcher.db'),
  catalogueUpdating: catalogueUpdating,
  downloads: downloads,
  downloadsKept: kept,
);

void main() {
  setUp(() => root = Directory.systemTemp.createTempSync('watcher-tidy-'));
  tearDown(() => root.deleteSync(recursive: true));

  test('catalogue leftovers go once the catalogue in use opens', () {
    Directory(at('support')).createSync();
    catalogue(at('support/watcher.db'));
    put('support/watcher.db.version', text: 'v2');
    put('support/watcher.db.patch.gz', modified: _twoDays);
    put('support/watcher.db.next', modified: _twoDays);
    put('support/watcher.db.gz.part', modified: _now);
    put('support/watcher.db.gz.part.version', text: 'v2');
    final freed = tidyFiles(places());
    expect(here('support/watcher.db'), isTrue);
    expect(here('support/watcher.db.version'), isTrue);
    for (final gone in ['patch.gz', 'next', 'gz.part', 'gz.part.version']) {
      expect(here('support/watcher.db.$gone'), isFalse, reason: gone);
    }
    expect(freed.bytes.keys, ['catalogue leftovers']);
    expect(freed.line, startsWith('watcher-tidy: freed'));
  });

  test('a catalogue update under way, or waiting to take over, stays', () {
    Directory(at('support')).createSync();
    catalogue(at('support/watcher.db'));
    put('support/watcher.db.version', text: 'v2');
    put('support/watcher.db.patch.gz');
    put('support/watcher.db.next', modified: _twoDays);
    put('support/watcher.db.next.version', text: 'v3');
    put('support/watcher.db.gz.part', modified: _twoDays);
    put('support/watcher.db.gz.part.version', text: 'v3');
    expect(tidyFiles(places()).items, 0);
  });

  test('a patch going in keeps its copy, though the copy kept the old file’s time', () {
    Directory(at('support')).createSync();
    catalogue(at('support/watcher.db'));
    put('support/watcher.db.version', text: 'v2');
    // The copy made for the patch, its version not yet written (CatalogueFile._patched).
    put('support/watcher.db.next', modified: _twoDays);
    expect(tidyFiles(places(catalogueUpdating: true)).items, 0);
    expect(here('support/watcher.db.next'), isTrue);
    // Once nothing is updating, it's a leftover.
    expect(tidyFiles(places()).items, 1);
  });

  test('SQLite’s journal from a patch cut short goes with its copy, or an hour on alone', () {
    Directory(at('support')).createSync();
    catalogue(at('support/watcher.db'));
    put('support/watcher.db.version', text: 'v2');
    put('support/watcher.db.next-journal', modified: _twoDays);
    put('support/watcher.db.next-wal', modified: _twoDays);
    put('support/watcher.db.next-shm');
    tidyFiles(places());
    expect(here('support/watcher.db.next-journal'), isFalse);
    expect(here('support/watcher.db.next-wal'), isFalse);
    expect(here('support/watcher.db.next-shm'), isTrue, reason: 'new: may still be in use');
    // Beside a copy still being patched, it's that patch's.
    put('support/watcher.db.next');
    put('support/watcher.db.next-journal', modified: _twoDays);
    tidyFiles(places());
    expect(here('support/watcher.db.next-journal'), isTrue);
  });

  test('a copy with a new patch beside it stays, though the copy has the old file’s time', () {
    Directory(at('support')).createSync();
    catalogue(at('support/watcher.db'));
    put('support/watcher.db.version', text: 'v2');
    // macOS's copy, the moment before it's dated now; tidying began just before the patch did.
    put('support/watcher.db.patch.gz');
    put('support/watcher.db.next', modified: _twoDays);
    expect(tidyFiles(places()).items, 0);
    expect(here('support/watcher.db.next'), isTrue);
  });

  test('nothing of the catalogue goes while the one in use is broken', () {
    put('support/watcher.db', text: 'not a database');
    put('support/watcher.db.patch.gz', modified: _twoDays);
    tidyFiles(places());
    expect(here('support/watcher.db.patch.gz'), isTrue);
    expect(here('support/watcher.db'), isTrue);
  });

  test('update packages up to this version go, newer ones stay', () {
    put('support/updates/Watcher-1.0.17-android.apk');
    put('support/updates/Watcher-1.0.18-windows-setup.exe');
    put('support/updates/Watcher-1.0.18-windows-setup.exe.part');
    put('support/updates/unpacked/Watcher/watcher.exe');
    tidyFiles(places());
    expect(Directory(at('support/updates')).listSync(), isEmpty);

    put('support/updates/Watcher-1.0.19-windows-portable.zip');
    put('support/updates/unpacked/Watcher/watcher.exe');
    tidyFiles(places());
    expect(here('support/updates/Watcher-1.0.19-windows-portable.zip'), isTrue);
    expect(here('support/updates/unpacked'), isTrue);
  });

  test('half-written files go after a day; settings stay', () {
    put('support/player.json');
    put('support/player.json.new', modified: _twoDays);
    put('support/ui.json.new');
    put('cache/watcher-lane/hosts.json.new', modified: _twoDays);
    put('support/ui.json.saving', modified: _twoDays);
    put('support/downloads.json.soon', modified: _twoDays);
    put('support/views.json.saving');
    tidyFiles(places());
    expect(here('support/player.json'), isTrue);
    expect(here('support/player.json.new'), isFalse);
    expect(here('support/ui.json.new'), isTrue);
    expect(here('cache/watcher-lane/hosts.json.new'), isFalse);
    expect(here('support/ui.json.saving'), isFalse);
    expect(here('support/downloads.json.soon'), isFalse);
    expect(here('support/views.json.saving'), isTrue, reason: 'may be a write under way');
  });

  test('unfinished parts no download owns go; films and owned parts stay', () {
    final kept = {
      for (final f in ['films/Show/Season 1/e1.mkv.part', 'films/Show/e2.5.pieces']) tidyKey(at(f)),
    };
    put('films/Film.mkv', modified: _tenDays);
    put('films/Old.mkv.part', modified: _twoDays);
    put('films/New.mkv.part');
    put('films/.watcher-123', text: '', modified: _twoDays);
    put('films/Show/Season 1/e1.mkv.part', modified: _twoDays);
    put('films/Show/Season 1/e3.9.pieces/0.ts', modified: _twoDays);
    put('films/Show/e2.5.pieces/0.ts', modified: _twoDays);
    put('films/Other.mkv.tmp', modified: _twoDays);
    final freed = tidyFiles(places(downloads: at('films'), kept: kept));
    expect(here('films/Old.mkv.part'), isFalse);
    expect(here('films/.watcher-123'), isFalse);
    expect(here('films/Show/Season 1/e3.9.pieces'), isFalse);
    for (final stays in [
      'films/Film.mkv',
      'films/New.mkv.part',
      'films/Show/Season 1/e1.mkv.part',
      'films/Show/e2.5.pieces/0.ts',
      'films/Other.mkv.tmp',
    ]) {
      expect(here(stays), isTrue, reason: stays);
    }
    expect(freed.bytes.keys, ['unfinished downloads']);
  });

  test('with the download list unread, no part goes', () {
    put('films/Old.mkv.part', modified: _twoDays);
    tidyFiles(places());
    expect(here('films/Old.mkv.part'), isTrue);
  });

  test('only Watcher\'s own temporary files go, after a day', () {
    put('temp/watcher-sub-abc.vtt', modified: _twoDays);
    put('temp/watcher-sub-synced-abc.srt', modified: _twoDays);
    put('temp/watcher-listen-0.wav', modified: _twoDays);
    put('temp/watcher-print-120.wav', modified: _twoDays);
    put('temp/watcher-sub-new.vtt');
    put('temp/someone-else.vtt', modified: _twoDays);
    put('temp/watcher-cache/old.bin', modified: _twoDays);
    put('temp/watcher-cache/now.bin');
    put('temp/watcher-torrents/film.mkv', modified: _twoDays);
    tidyFiles(places());
    expect(
      Directory(at('temp')).listSync().map((e) => p.basename(e.path)),
      unorderedEquals(['watcher-sub-new.vtt', 'someone-else.vtt', 'watcher-cache']),
    );
    expect(here('temp/watcher-cache/now.bin'), isTrue);
    expect(here('temp/watcher-cache/old.bin'), isFalse);
  });

  test('an earlier run\'s fast-lane stores go, this run\'s stay', () {
    final before = _now.subtract(const Duration(days: 1)).microsecondsSinceEpoch;
    final mine = _now.microsecondsSinceEpoch;
    put('cache/watcher-lane/$before-1.parts', modified: _twoDays);
    put('cache/watcher-lane/$mine-2.parts', modified: _twoDays);
    put('cache/watcher-lane/hosts.json', modified: _twoDays);
    tidyFiles(places());
    expect(here('cache/watcher-lane/$before-1.parts'), isFalse);
    expect(here('cache/watcher-lane/$mine-2.parts'), isTrue);
    expect(here('cache/watcher-lane/hosts.json'), isTrue);
  });

  test('the torrent helper\'s folder is moved aside only while no helper runs', () {
    put('cache/watcher-torrents/abc/film.mkv');
    expect(setTorrentFolderAside(at('cache'), () => false), isFalse);
    expect(here('cache/watcher-torrents/abc/film.mkv'), isTrue);
    expect(setTorrentFolderAside(at('cache'), () => true), isTrue);
    expect(here('cache/watcher-torrents'), isFalse);
    final freed = tidyFiles(places());
    expect(Directory(at('cache')).listSync(), isEmpty);
    expect(freed.bytes.keys, ['torrent helper leftovers']);
    // No folder: the helper isn't even asked.
    expect(setTorrentFolderAside(at('cache'), () => throw StateError('asked')), isFalse);
  });

  test('a series\' sound prints go after 60 days unplayed', () {
    put(
      'support/intro-prints/tt1/1x1-intro.bin',
      modified: _now.subtract(const Duration(days: 61)),
    );
    put('support/intro-prints/tt2/1x1-intro.bin', modified: _tenDays);
    tidyFiles(places());
    expect(here('support/intro-prints/tt1'), isFalse);
    expect(here('support/intro-prints/tt2'), isTrue);
  });

  test('nothing to do, nothing done', () {
    final freed = tidyFiles(places());
    expect(freed.items, 0);
    expect(freed.line, 'watcher-tidy: nothing to clear');
  });

  group('per-title settings', () {
    test('titles kept come from the list, history, marks and parked changes', () {
      expect(
        titlesKept(
          ['listed'],
          {
            'watched': {},
            'show/1:2': {},
            '#seen/seen-one': {},
            '#rate/rated': {},
            '#region': {},
            'file:abc': {},
          },
          {
            'other': {
              'list': ['theirs'],
              'progress': {'their-show/1:1': {}},
            },
          },
        ),
        {'listed', 'watched', 'show', 'seen-one', 'rated', 'theirs', 'their-show'},
      );
    });

    test('a downloaded title keeps its settings, with nothing else of it here', () async {
      final kept = titlesKept([], {}, {}, downloaded: ['saved-film']);
      expect(kept, {'saved-film'});
      // Both left the catalogue; only the downloaded one's sound and subtitle timing stay.
      Directory(at('support')).createSync();
      final db = at('support/watcher.db');
      catalogue(db, titles: {'other': 'tt1'});
      final prefs = PlayerPrefs(File(at('support/player.json')))
        ..set({
          'delays': {'saved-film': 0.5, 'gone-film': 1.0},
          'soundsFor': {
            'saved-film': {'lang': 'hin'},
          },
        });
      await tidyTitles(
        catalogue: db,
        kept: kept,
        prefs: prefs,
        skips: SkipStore(File(at('support/skips.json'))),
      );
      expect(prefs.values['delays'], {'saved-film': 0.5});
      expect((prefs.values['soundsFor'] as Map).keys, ['saved-film']);
    });

    test('only the settings of titles gone change', () {
      final patch = prefsWithout(
        {
          'delays': {'gone/1:1|sub': 0.5, 'here': 1.0, 'file:x': 2.0},
          'subtitlesFor': {'here': true},
          'soundsFor': {'gone': <String, String>{}},
        },
        {'gone'},
      );
      expect(patch, {
        'delays': {'here': 1.0, 'file:x': 2.0},
        'soundsFor': <String, Object?>{},
      });
    });

    test('settings and old skip times of titles nobody keeps go', () async {
      Directory(at('support')).createSync();
      final db = at('support/watcher.db');
      catalogue(db, titles: {'in-catalogue': 'tt1', 'watched-show': 'tt2'});
      final prefs = PlayerPrefs(File(at('support/player.json')))
        ..set({
          'delays': {'left-catalogue/1:1': 0.5, 'in-catalogue': 1.0, 'watched-gone': 2.0},
          'seriesLangs': {
            'left-catalogue': {'subLang': 'eng'},
          },
        });
      final old = _now.subtract(const Duration(days: 100)).millisecondsSinceEpoch;
      File(at('support/skips.json')).writeAsStringSync(
        jsonEncode({
          'tt2': {'at': old, 'state': 'ready'},
          'tt9': {'at': old, 'state': 'ready'},
          'tt8': {
            'at': old,
            'mine': {'hand': {}},
          },
          'tt7': {'at': _now.millisecondsSinceEpoch, 'state': 'none'},
        }),
      );
      final skips = SkipStore(File(at('support/skips.json')));
      final freed = await tidyTitles(
        catalogue: db,
        kept: {'watched-gone', 'watched-show'},
        prefs: prefs,
        skips: skips,
      );
      expect(prefs.values['delays'], {'in-catalogue': 1.0, 'watched-gone': 2.0});
      expect(prefs.values['seriesLangs'], isEmpty);
      final kept = (jsonDecode(File(at('support/skips.json')).readAsStringSync()) as Map).keys;
      expect(kept, unorderedEquals(['tt2', 'tt8', 'tt7']));
      expect(freed.bytes.keys, unorderedEquals(['settings of titles gone', 'old skip times']));
      // Again: nothing left to do.
      expect(
        (await tidyTitles(
          catalogue: db,
          kept: {'watched-gone', 'watched-show'},
          prefs: prefs,
          skips: skips,
        )).items,
        0,
      );
    });

    test('a catalogue that won\'t read lets nothing go', () async {
      put('support/watcher.db', text: 'broken');
      final prefs = PlayerPrefs(File(at('support/player.json')))
        ..set({
          'delays': {'anything': 0.5},
        });
      final skips = SkipStore(File(at('support/skips.json')));
      await expectLater(
        tidyTitles(catalogue: at('support/watcher.db'), kept: {}, prefs: prefs, skips: skips),
        throwsA(anything),
      );
      expect(prefs.values['delays'], {'anything': 0.5});
    });
  });
}
