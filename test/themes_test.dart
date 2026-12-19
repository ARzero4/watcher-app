// Searching by theme: "time travel", "sci fi", "post apocalyptic" find the titles about it, after
// those found by name, from an index of the catalogue's keywords kept beside it.
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart' hide Title;
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:watcher/data/catalogue.dart';
import 'package:watcher/data/dub_names.dart' show catalogueSource;
import 'package:watcher/data/filters.dart';
import 'package:watcher/data/people.dart' show creditSearches;
import 'package:watcher/data/store.dart';
import 'package:watcher/data/themes.dart';
import 'package:watcher/shell/header.dart';
import 'package:watcher/shell/router.dart';

Title row(String slug, {String? title, int rank = 0, List<String> genres = const ['Drama']}) =>
    Title(
      slug: slug,
      title: title ?? slug,
      year: 2001,
      type: 'movie',
      genres: genres,
      runtime: 100,
      episodes: null,
      director: const [],
      cast: const [],
      poster: null,
      rank: rank,
      fold: (title ?? slug).toLowerCase(),
    );

// A small catalogue: each title's details with its keywords, as TMDB's names or {name}s.
String makeCatalogue(Directory dir, Map<String, List<Object>> keywords, {String? version}) {
  final path = '${dir.path}/watcher.db';
  final db = sqlite3.open(path)
    ..execute('CREATE TABLE pages (key TEXT PRIMARY KEY, page TEXT)')
    ..execute(
      '''INSERT INTO pages VALUES ('genres', '["Drama","Sci-Fi","Romance","Comedy","Silent"]')''',
    )
    ..execute('CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT)')
    ..execute('CREATE TABLE details (slug TEXT PRIMARY KEY, record TEXT)');
  if (version != null) db.execute("INSERT INTO meta VALUES ('version', '$version')");
  final put = db.prepare('INSERT INTO details VALUES (?, ?)');
  for (final MapEntry(key: slug, value: list) in keywords.entries) {
    put.execute([
      slug,
      jsonEncode({'title': slug, 'overview': 'about keywords', 'keywords': list}),
    ]);
  }
  put.close();
  db.close();
  return path;
}

const _keywords = {
  'looper': ['time travel', 'hitman'],
  'primer': [
    {'name': 'Time Travel'},
    {'name': 'garage'},
  ],
  'road': ['post-apocalyptic future', 'father son relationship'],
  'mad-max': ['post‑apocalyptic', 'desert'],
  'warriors': ['warrior'],
  'heat': ['heist', 'bank heist'],
  'plain': <Object>[],
};

Future<void> waitForIndex() async {
  themeIndex();
  while (themeIndexLoading) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('themes'));
  tearDown(() {
    catalogueSource = null;
    try {
      dir.deleteSync(recursive: true);
    } on FileSystemException {
      // Still held on Windows; the system's temp folder is tidied anyway.
    }
  });

  group('words', () {
    test('hyphens, dashes and marks are spaces; case and accents go', () {
      expect(themeText('Post‑apocalyptic  Future!'), 'post apocalyptic future');
      expect(themeText('Futuro postapocalíptico'), 'futuro postapocaliptico');
      expect(themeWords(' Sci-Fi '), ['sci', 'fi']);
    });

    test('forms of a word meet, without cutting short words', () {
      expect(stem('apocalyptic'), stem('apocalypse'));
      expect(stem('zombies'), stem('zombie'));
      expect(stem('movies'), stem('movie'));
      expect(stem('comedies'), stem('comedy'));
      expect(stem('travelling'), 'travel');
      expect(stem('heists'), 'heist');
      expect(stem('anime'), 'anime', reason: 'not "anim", which would find animals');
      expect(stem('war'), 'war');
      expect(stem('boss'), 'boss');
    });

    test('little and filler words are left out; a search of only those names nothing', () {
      expect(themeStems('time travel movies'), ['time', 'travel']);
      expect(themeStems('the'), isEmpty);
    });

    test('aliases go by the words, with or without spaces and hyphens', () {
      for (final q in ['sci fi', 'Sci-Fi', 'scifi', 'science fiction']) {
        expect(aliasOf(q)?.why, 'Science fiction', reason: q);
      }
      expect(aliasOf('Rom-Com')?.genres, ['Romance', 'Comedy']);
      expect(aliasOf('post apocalyptic')?.keywords, contains('post-apocalyptic future'));
      expect(aliasOf('heist'), isNull);
    });

    test('keywords are read from details in either shape', () {
      expect(keywordsIn('{"title":"A","keywords":["heist","a [b]"]}'), ['heist', 'a [b]']);
      expect(keywordsIn('{"keywords": [{"name":"time travel"},{"id":1}]}'), ['time travel']);
      expect(keywordsIn('{"title":"no keywords"}'), isEmpty);
      expect(keywordsIn('{"keywords":"broken'), isEmpty);
    });
  });

  group('the index', () {
    test('made once, kept beside the catalogue, read back the same', () {
      final path = makeCatalogue(dir, _keywords, version: 'v1');
      File('${dir.path}/themes-v0.idx').writeAsStringSync('an older catalogue');
      final made = openThemeIndex(path);
      expect(made.slugsWith('TIME TRAVEL'), {'looper', 'primer'});
      expect(made.slugsWith('heist'), {'heat'});
      expect(made.slugsWith('nothing like it'), isEmpty);
      expect(made.slugs, isNot(contains('plain')), reason: 'no keywords, no place');
      final file = File('${dir.path}/themes-v1.idx');
      expect(file.existsSync(), isTrue);
      expect(File('${dir.path}/themes-v0.idx').existsSync(), isFalse, reason: 'older one gone');

      final read = ThemeIndex.decode(file.readAsBytesSync(), 'v1')!;
      expect(read.names, made.names);
      expect(read.slugs, made.slugs);
      expect(read.postings, made.postings);
      expect(read.spaced, contains('post apocalyptic'));
      expect(ThemeIndex.decode(file.readAsBytesSync(), 'v2'), isNull, reason: 'another version');
      // Opened again, it's the file's.
      expect(openThemeIndex(path).slugsWith('garage'), {'primer'});
    });

    test('a catalogue with no version is known by its size and time', () {
      final path = makeCatalogue(dir, _keywords);
      expect(themeKeyOf(path), matches(RegExp(r'^\d+-\d+$')));
    });

    test('the keyword filter reads from the index once it is here', () async {
      final path = makeCatalogue(dir, _keywords, version: 'v1');
      final catalogue = Catalogue(path);
      addTearDown(catalogue.close);
      catalogueSource = () => catalogue;
      expect(keywordTitles('heist'), isNull, reason: 'waits for the index');
      await waitForIndex();
      expect(keywordTitles('Heist'), {'heat'});
    });
  });

  group('matching', () {
    late ThemeIndex index;
    setUp(() => index = openThemeIndex(makeCatalogue(dir, _keywords, version: 'v1')));
    const genres = [('Drama', 'Drama'), ('Sci-Fi', 'Science fiction'), ('Comedy', 'Comedy')];

    List<SearchTheme> themesOf(String q, {List<(String, String)> genres = genres}) {
      final s = ThemeSearch(q, index, genres);
      for (var k = 0; k < s.keywordCount; k++) {
        s.take(k);
      }
      return s.themes();
    }

    List<String> keywordsOf(SearchTheme t) => [for (final k in t.keywords) index.names[k]];

    test('a keyword said whole is a strong theme, in any form', () {
      for (final q in ['time travel', 'Time-Travel', 'time travelling', 'time travel movies']) {
        final found = themesOf(q);
        expect(found.map(keywordsOf), [
          ['time travel'],
        ], reason: q);
        expect(found.single.strong, isTrue);
        expect(found.single.why, 'Theme: Time travel');
      }
      expect(themesOf('heists').first.why, 'Theme: Heist');
    });

    test('every word somewhere in a keyword is a weak theme', () {
      final found = themesOf('apocalyptic');
      expect(found.every((t) => !t.strong), isTrue);
      expect(found.expand(keywordsOf), containsAll(['post-apocalyptic future']));
      final heist = themesOf('heist');
      expect(heist.map((t) => (keywordsOf(t).single, t.strong)), [
        ('heist', true),
        ('bank heist', false),
      ]);
    });

    test('a short word is a word, not the start of a longer one', () {
      expect(themesOf('war').expand(keywordsOf), isNot(contains('warrior')));
      expect(themesOf('wa'), isEmpty, reason: 'too few letters');
    });

    test('aliases count only what the catalogue has', () {
      final post = themesOf('post apocalyptic').first;
      expect(post.why, 'Post-apocalyptic');
      // The catalogue's own dash counts as a hyphen.
      expect(keywordsOf(post).map(themeText), ['post apocalyptic future', 'post apocalyptic']);
      final scifi = themesOf('scifi').single;
      expect(scifi.why, 'Science fiction');
      expect(scifi.genres, ['Sci-Fi']);
      expect(scifi.keywords, isEmpty, reason: 'no "science fiction" keyword here');
      // No Romance genre here: rom com has nothing to go by.
      expect(themesOf('rom com'), isEmpty);
      expect(themesOf('rom com', genres: [...genres, ('Romance', 'Romance')]).single.genres, [
        'Romance',
        'Comedy',
      ]);
    });

    test('a genre named outright, by its name or its label', () {
      expect(themesOf('comedies').single.genres, ['Comedy']);
      expect(themesOf('science fiction').single.genres, ['Sci-Fi']);
    });
  });

  group('search', () {
    late Store store;
    var version = 1000;
    setUp(() async {
      final path = makeCatalogue(dir, _keywords, version: 'v1');
      final catalogue = Catalogue(path);
      addTearDown(catalogue.close);
      catalogueSource = () => catalogue;
      store = Store(File('${dir.path}/s.json'));
      await waitForIndex();
    });

    final rows = [
      row('heat', rank: 0, genres: ['Drama']),
      row('looper', rank: 1, genres: ['Sci-Fi']),
      row('time-travel-guide', title: 'A Time Travel Guide', rank: 5),
      row('primer', rank: 2, genres: ['Sci-Fi', 'Drama']),
      row('road', rank: 3),
      row('mad-max', rank: 4, genres: ['Comedy', 'Romance']),
    ];

    List<String> found(String q, [Map<String, String> more = const {}]) => browse(
      'all',
      {'q': q, ...more},
      store,
      rows,
      version++,
    ).results.map((m) => m.slug).toList();

    test('titles about a theme come after those found by name, most popular first, once', () {
      expect(found('time travel'), ['time-travel-guide', 'looper', 'primer']);
      final view = browse('all', {'q': 'time travel'}, store, rows, version++);
      expect(view.why['looper'], 'Theme: Time travel');
      expect(view.why.containsKey('time-travel-guide'), isFalse);
      expect(found('heat'), ['heat'], reason: 'found by name, not again by its keyword');
    });

    test('aliases and genres: sci fi, post apocalyptic, rom com', () {
      expect(found('sci fi'), ['looper', 'primer']);
      expect(found('post apocalyptic'), ['road', 'mad-max']);
      expect(found('rom-com'), ['mad-max']);
    });

    test('the filters still apply', () {
      expect(found('time travel', {'genre': 'drama'}), ['time-travel-guide', 'primer']);
    });

    test('worked out ahead in pieces, the same as at once', () async {
      final was = aheadFrom;
      aheadFrom = 0;
      addTearDown(() => aheadFrom = was);
      await searchAhead('zombie heist', rows, 'all');
      await searchAhead('post apocalyptic', rows, 'all');
      expect(found('post apocalyptic'), ['road', 'mad-max']);
    });
  });

  testWidgets('typing "time travel" finds a title only by its keyword', (tester) async {
    final path = makeCatalogue(dir, _keywords, version: 'v1');
    final catalogue = Catalogue(path);
    addTearDown(catalogue.close);
    catalogueSource = () => catalogue;
    final router = AppRouter();
    await tester.pumpWidget(
      MaterialApp(
        home: Material(
          child: SizedBox(width: 300, child: SearchBox(router: router)),
        ),
      ),
    );
    final ticks = creditSearches.value;
    // The cursor in the box starts the index.
    await tester.tap(find.byType(TextField));
    await tester.pump();
    expect(themeIndexLoading, isTrue);
    // Read on a real thread; its answer comes back through the test's own clock.
    for (var i = 0; i < 500 && themeIndexLoading; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
    expect(themeIndexLoading, isFalse);
    expect(creditSearches.value, greaterThan(ticks), reason: 'pages are told to ask again');
    await tester.enterText(find.byType(TextField), 'time travel');
    await tester.pump(searchPause);
    expect(router.here.queryParameters['q'], 'time travel');
    final rows = [row('looper', rank: 0), row('heat', rank: 1)];
    final view = browse(
      'all',
      router.here.queryParameters,
      Store(File('${dir.path}/s.json')),
      rows,
      99999,
    );
    expect(view.results.map((m) => m.slug), ['looper']);
    expect(view.why['looper'], 'Theme: Time travel');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
  });
}
