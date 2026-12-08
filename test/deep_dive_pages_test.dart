// The deep dive of 9 Dec, pages and data: episodes not out yet, filters (fewer groups shown, the
// retired sorts, keywords), one List or Posters choice, searches kept and ranked, saved files
// kept when they can't be read, the catalogue kept on errors that aren't damage, and more.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:watcher/access/access_client.dart';
import 'package:watcher/data/catalogue.dart';
import 'package:watcher/data/catalogue_file.dart';
import 'package:watcher/data/dub_names.dart' show catalogueSource;
import 'package:watcher/data/filter_memory.dart';
import 'package:watcher/data/filters.dart';
import 'package:watcher/data/people.dart' show creditSearches;
import 'package:watcher/data/store.dart';
import 'package:watcher/data/view_choice.dart';
import 'package:watcher/data/year_review.dart';
import 'package:watcher/shell/requests_page.dart' show MissingSeasons;
import 'package:watcher/title/title_page.dart' show episodeIsOut, episodesOf, waitingLine;

Title row(String slug, {int rank = 0, int? runtime = 100, String type = 'movie'}) => Title(
  slug: slug,
  title: slug,
  year: 2001,
  type: type,
  genres: const ['Drama'],
  runtime: runtime,
  episodes: type == 'series' ? 10 : null,
  director: const [],
  cast: const [],
  poster: null,
  rank: rank,
  fold: slug,
);

Title series({int? seasons, String? status}) => Title(
  slug: 's',
  title: 'S',
  year: 2020,
  type: 'series',
  genres: const [],
  runtime: null,
  episodes: 10,
  director: const [],
  cast: const [],
  poster: null,
  seasons: seasons,
  record: {'status': ?status},
);

class _Vault implements DeviceVault {
  @override
  Future<String?> read() async => null;

  @override
  Future<void> write(String value) async {}

  @override
  Future<void> clear() async {}
}

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('watcher-dive-'));
  tearDown(() {
    catalogueSource = null;
    try {
      dir.deleteSync(recursive: true);
    } on FileSystemException {
      // A file still open on Windows: left for the system to clear.
    }
  });

  group('episodes not out yet', () {
    final now = DateTime(2026, 12, 14, 10);
    Episode ep(int n, DateTime? aired, {int? year}) =>
        Episode(n, 'E$n', year ?? aired?.year, 40, null, aired);
    final seasons = [
      Season(1, [ep(1, DateTime(2026, 12, 1)), ep(2, DateTime(2026, 12, 13))]),
      Season(2, [ep(1, DateTime(2026, 12, 14)), ep(2, DateTime(2026, 12, 21))]),
      Season(3, [ep(1, null, year: 2027)]),
    ];

    test('an episode is out from the day after its air date, or with no date by its year', () {
      expect(episodeOut(seasons[0].episodes[1], now: now), isTrue, reason: 'aired yesterday');
      expect(episodeOut(seasons[1].episodes[0], now: now), isFalse, reason: 'airs today');
      expect(episodeOut(seasons[1].episodes[0], now: DateTime(2026, 12, 15, 0, 1)), isTrue);
      expect(episodeOut(seasons[2].episodes[0], now: now), isFalse);
      expect(episodeOut(const Episode(1, null, null, null, null), now: now), isTrue);
      // Counted in days: a clock change in between moves nothing.
      expect(outDayOf(DateTime(2026, 3, 28)), DateTime(2026, 3, 29));
      expect(outDayOf(DateTime(2026, 12, 31)), DateTime(2027, 1, 1));
    });

    test('Download season or series and the episode up next leave them out', () {
      expect(episodesOf(seasons, now: now), ['1:1', '1:2']);
      expect(episodeIsOut(seasons, '2:1', now: now), isFalse);
      expect(episodeIsOut(seasons, '1:2', now: now), isTrue);
      expect(episodeIsOut(seasons, '9:9', now: now), isTrue, reason: 'not listed');
      expect(waitingLine(seasons, '2:1', now: now), 'S2 E1 comes out 15 Dec.');
      expect(waitingLine(seasons, '3:1', now: now), 'S3 E1 isn’t out yet.');
    });

    test('a running series’ season announced next isn’t asked for', () {
      final have = [
        Season(1, [ep(1, DateTime(2024, 1, 1))]),
        Season(2, [ep(1, DateTime(2025, 1, 1))]),
      ];
      expect(MissingSeasons.of(series(seasons: 3, status: 'Returning Series'), have), isEmpty);
      expect(MissingSeasons.of(series(seasons: 3, status: 'Ended'), have), [3]);
      expect(MissingSeasons.of(series(seasons: 4, status: 'Returning Series'), have), [3]);
    });
  });

  group('filters', () {
    test('seven groups at once; Length, Seasons, Format, Country and Network under More', () {
      expect(
        [
          for (final g in groups)
            if (g.more) g.key,
        ],
        ['length', 'seasons', 'format', 'country', 'network'],
      );
      expect(
        [
          for (final g in groups)
            if (!g.more) g.key,
        ],
        ['type', 'genre', 'decade', 'rating', 'language', 'viewing'],
        reason: 'and People, from the catalogue\'s people',
      );
    });

    test('Shortest and Longest are gone: kept filters and addresses sort the usual way', () {
      final state = readFilters(const {});
      expect(sortsFor('movies', state).map((s) => s.value), isNot(contains('shortest')));
      final store = Store(File('${dir.path}/s.json'));
      final rows = [row('a', rank: 1, runtime: 90), row('b', rank: 0, runtime: 200)];
      final view = browse('movies', {'sort': 'longest'}, store, rows, 1);
      expect(view.sort, defaultSort);
      expect(view.results.map((m) => m.slug), ['b', 'a']);
      expect(filterParams({'sort': 'shortest', 'genre': 'drama'}), {'genre': 'drama'});
      File('${dir.path}/filters.json').writeAsStringSync(
        jsonEncode({
          'movies': {'sort': 'longest'},
          'series': {'sort': 'newest'},
        }),
      );
      final kept = FilterMemory(File('${dir.path}/filters.json'));
      expect(kept.of('movies'), isNull);
      expect(kept.of('series'), {'sort': 'newest'});
    });

    test('a keyword chip lists the titles with that keyword, read away from the screen', () async {
      final path = '${dir.path}/k.db';
      final db = sqlite3.open(path)
        ..execute('CREATE TABLE pages (key TEXT PRIMARY KEY, page TEXT)')
        ..execute('''INSERT INTO pages VALUES ('genres', '["Drama"]')''')
        ..execute('CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT)')
        ..execute('CREATE TABLE details (slug TEXT PRIMARY KEY, record TEXT)');
      final put = db.prepare('INSERT INTO details VALUES (?, ?)');
      put
        ..execute([
          'a',
          jsonEncode({
            'title': 'A',
            'keywords': ['Based on novel or book', 'heist'],
          }),
        ])
        ..execute([
          'b',
          jsonEncode({
            'title': 'B',
            'keywords': [
              {'name': 'heist'},
            ],
          }),
        ])
        ..execute([
          'c',
          jsonEncode({'title': 'C', 'overview': 'a heist'}),
        ])
        ..close();
      db.close();
      expect(Catalogue.slugsWithKeyword(path, 'HEIST'), {'a', 'b'});
      expect(Catalogue.slugsWithKeyword(path, 'based on novel or book'), {'a'});

      final catalogue = Catalogue(path);
      addTearDown(catalogue.close);
      catalogueSource = () => catalogue;
      final store = Store(File('${dir.path}/s.json'));
      final rows = [row('a', rank: 2), row('b', rank: 1), row('c', rank: 0)];
      final params = {keywordKey: 'heist'};
      var version = 1;
      expect(browse('all', params, store, rows, version++).results, isEmpty);
      final ticked = creditSearches.value;
      await Future.doWhile(() async {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        return creditSearches.value == ticked;
      });
      final view = browse('all', params, store, rows, version++);
      expect(view.results.map((m) => m.slug), ['b', 'a']);
      expect(choicesOf(view).map((c) => (c.key, c.label)), [(keywordKey, 'Heist')]);
      expect(view.chosen, 1);
    });

    test('a search is kept and shared, and the best matches come from all it found', () {
      final rows = [
        for (var i = 0; i < 500; i++) row('the alien hunter $i', rank: i + 1),
        row('alien', rank: 900),
      ];
      final first = search('alien', '', rows);
      expect(identical(search('alien', '', rows), first), isTrue);
      final best = bestMatches('alien', rows, 3);
      expect(best.first.slug, 'alien', reason: 'the name itself, though 500 come before it');
      expect(best.skip(1).map((m) => m.rank), [1, 2]);
    });
  });

  test('one List or Posters choice, taken from the four kept before', () {
    final file = File('${dir.path}/views.json')
      ..writeAsStringSync(
        jsonEncode({'results': 'list', 'mylist': 'posters', 'folders': 'posters'}),
      );
    expect(ViewChoice(file).of('mylist'), ResultsView.list, reason: 'the results\' choice');
    file.writeAsStringSync(jsonEncode({'mylist': 'posters', 'folders': 'list', 'person': 'list'}));
    expect(ViewChoice(file).of(), ResultsView.list, reason: 'most of them');
    final views = ViewChoice(file)..choose('person', ResultsView.posters);
    expect(views.of('results'), ResultsView.posters);
    expect(jsonDecode(file.readAsStringSync()), {'all': 'posters'});
    expect(ViewChoice(File('${dir.path}/none.json')).of(), ResultsView.posters);
  });

  group('the store', () {
    test('a file that can’t be read is set aside before anything is written over it', () {
      final file = File('${dir.path}/watcher.json')..writeAsStringSync('{"progress": {"a"');
      Store(file).toggleList('heat');
      expect(File('${file.path}.bad').readAsStringSync(), '{"progress": {"a"');
      expect((jsonDecode(file.readAsStringSync()) as Map)['list'], ['heat']);
    });

    test('a file only held at start is read in before the first write, with nothing lost', () {
      final file = File('${dir.path}/watcher.json')
        ..writeAsStringSync(
          jsonEncode({
            'progress': {
              'old/1:1': {'time': 600, 'duration': 2400, 'updated': 5},
            },
            'list': ['old'],
            'unsent': true,
            'owner': 'ana',
          }),
        );
      // Held: opened as a folder would be, it can't be read. Here the file is moved away and
      // back, which is the same to the store.
      final moved = file.renameSync('${file.path}.held');
      Directory(file.path).createSync();
      final store = Store(file);
      expect(store.list, isEmpty);
      Directory(file.path).deleteSync();
      moved.renameSync(file.path);
      store.toggleList('heat');
      expect(store.list, ['heat', 'old']);
      expect(store.resumeOf('old/1:1'), isNotNull);
      expect(store.owner, 'ana');
      final saved = jsonDecode(file.readAsStringSync()) as Map;
      expect(saved['list'], ['heat', 'old']);
      expect(saved['unsent'], isTrue);
    });

    test('marked not watched isn’t finished; a tick by hand is told apart from a play', () {
      final store = Store(File('${dir.path}/w.json'))
        ..saveProgress('show/1:1', 2390, 2400)
        ..setEpisodesWatched(['show/1:2'], true)
        ..setEpisodesWatched(['show/1:3'], true)
        ..setEpisodesWatched(['show/1:3'], false);
      expect(Store.isFinished(store.progress['show/1:1']), isTrue);
      expect(Store.isFinished(store.progress['show/1:3']), isFalse, reason: 'duration 0, time 0');
      expect(Store.markedByHand(store.progress['show/1:2']), isTrue);
      expect(Store.markedByHand(store.progress['show/1:1']), isFalse);
    });

    test('the year in review leaves episodes ticked by hand out of time and binges', () {
      final store = Store(File('${dir.path}/y.json'))
        ..saveProgress('show/1:1', 2390, 2400)
        ..setEpisodesWatched(['show/1:2', 'show/1:3', 'show/1:4', 'other/1:1'], true);
      final r = yearInReview(store, DateTime.now().year, (_) => null);
      expect(r.episodes, 1);
      expect(r.binge, isNull);
      expect(r.series, 2, reason: 'a series ticked is still one watched');
      expect(r.hours, closeTo(2390 / 3600, 0.001));
    });
  });

  group('the catalogue file', () {
    List<int> small(String version) {
      final path = '${dir.path}/small-$version.db';
      sqlite3.open(path)
        ..execute('CREATE TABLE pages (key TEXT PRIMARY KEY, page TEXT)')
        ..execute('''INSERT INTO pages VALUES ('genres', '["Drama"]')''')
        ..execute('CREATE TABLE titles (at INTEGER PRIMARY KEY, slug TEXT)')
        ..execute("INSERT INTO titles VALUES (0, 'a')")
        ..execute('CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT)')
        ..execute('INSERT INTO meta VALUES (?, ?)', ['version', version])
        ..close();
      return File(path).readAsBytesSync();
    }

    test('an error that isn’t damage keeps the file', () {
      final folder = Directory('${dir.path}/not-a-file')..createSync();
      expect(() => checkCatalogue(folder.path), throwsA(isA<SqliteException>()));
      final text = File('${dir.path}/text.db')..writeAsStringSync('not a database at all');
      expect(() => checkCatalogue(text.path), throwsA(isA<FormatException>()));
    });

    test('taking over goes by the version the database names', () async {
      final path = '${dir.path}/watcher.db';
      File(path).writeAsBytesSync(small('v1'));
      File('$path.version').writeAsStringSync('v1');
      File('$path.next').writeAsBytesSync(small('v2'));
      File('$path.next.version').writeAsStringSync('stale');
      final file = CatalogueFile(Api(_Vault(), null, address: 'http://127.0.0.1:9'), path);
      expect(file.adoptUpdateSync(), isTrue);
      expect(await file.version, 'v2');
      expect(File('$path.version').readAsStringSync(), 'v2');
      expect(File('$path.next.version').existsSync(), isFalse);
      // A version file that disagrees: the database is right.
      File('$path.version').writeAsStringSync('v1');
      expect(await file.version, 'v2');
    });

    test('a patch is applied only to the catalogue it was made from', () async {
      final path = '${dir.path}/base.db';
      File(path).writeAsBytesSync(small('other'));
      final lines = [
        {'from': 'v1', 'to': 'v2'},
        {
          't': 'meta',
          'columns': ['key', 'value'],
          'rows': [
            ['version', 'v2'],
          ],
        },
        {'end': true, 'lines': 3},
      ];
      final patch = File('${dir.path}/p.gz')
        ..writeAsBytesSync(gzip.encode(utf8.encode(lines.map(jsonEncode).join('\n'))));
      await expectLater(
        applyPatch(path, patch.path, from: 'v1', to: 'v2'),
        throwsA(isA<FormatException>()),
      );
      expect(versionIn(path), 'other');
      File(path).writeAsBytesSync(small('v1'));
      await applyPatch(path, patch.path, from: 'v1', to: 'v2');
      expect(versionIn(path), 'v2');
    });
  });

  test('a folder whose films all have no source isn’t offered, except from My list', () {
    final path = '${dir.path}/f.db';
    final db = sqlite3.open(path)
      ..execute('CREATE TABLE pages (key TEXT PRIMARY KEY, page TEXT)')
      ..execute('''INSERT INTO pages VALUES ('genres', '["Action"]')''')
      ..execute('CREATE TABLE ranks (region TEXT PRIMARY KEY, positions TEXT NOT NULL)')
      ..execute(
        'CREATE TABLE titles (at INTEGER PRIMARY KEY, slug TEXT NOT NULL, title TEXT NOT NULL, '
        'year INTEGER, type INTEGER, genres TEXT, runtime INTEGER, episodes INTEGER, '
        'credit TEXT, countries TEXT, programme TEXT, play INTEGER, poster TEXT)',
      );
    for (var i = 0; i < 4; i++) {
      db.execute(
        "INSERT INTO titles VALUES (?, ?, ?, 2020, 0, '[0]', 100, NULL, '', '', '', 0, ?)",
        [i, 'f$i', 'F$i', 'p$i'],
      );
    }
    db
      ..execute('INSERT INTO pages VALUES (?, ?)', [
        'franchises',
        jsonEncode([
          {
            'id': 'one',
            'name': 'One',
            'films': [0, 1],
          },
          {
            'id': 'two',
            'name': 'Two',
            'films': [2, 3],
          },
        ]),
      ])
      ..execute("INSERT INTO pages VALUES ('unplayable', '[2, 3]')")
      ..close();
    final catalogue = Catalogue(path);
    addTearDown(catalogue.close);
    expect(catalogue.folderCards('IN').map((f) => f.title), ['One']);
    expect(catalogue.folderCards('IN', only: ['two']).single.note, '0 films');
  });
}
