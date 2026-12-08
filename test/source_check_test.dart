// Titles the service's daily source check found nothing to play for (the catalogue's
// `unplayable` page): left out wherever titles are offered, kept where the person has them; and
// titles not out yet, which show the day they come out in place of Play.
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart' hide Title;
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:watcher/browse/coming_page.dart' show comesOut;
import 'package:watcher/data/catalogue.dart';
import 'package:watcher/data/coming.dart' show releaseOf;
import 'package:watcher/data/library.dart';
import 'package:watcher/data/store.dart';
import 'package:watcher/home/poster_options.dart';
import 'package:watcher/shell/router.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('watcher-sources-'));
  tearDown(() => dir.deleteSync(recursive: true));

  // Four films and a series; [hidden] is the `unplayable` page (null: a catalogue from before it).
  String build({List<int>? hidden = const [1, 4]}) {
    final path = '${dir.path}/watcher.db';
    final db = sqlite3.open(path)
      ..execute('CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT)')
      ..execute('CREATE TABLE pages (key TEXT PRIMARY KEY, page TEXT)')
      ..execute('''INSERT INTO pages VALUES ('genres', '["Action"]')''')
      ..execute('CREATE TABLE ranks (region TEXT PRIMARY KEY, positions TEXT NOT NULL)')
      ..execute('CREATE TABLE details (slug TEXT PRIMARY KEY, record TEXT NOT NULL)')
      ..execute('CREATE TABLE episodes (slug TEXT PRIMARY KEY, seasons TEXT NOT NULL)')
      ..execute(
        'CREATE TABLE titles (at INTEGER PRIMARY KEY, slug TEXT NOT NULL, title TEXT NOT NULL, '
        'year INTEGER, type INTEGER, genres TEXT, runtime INTEGER, episodes INTEGER, '
        'credit TEXT, countries TEXT, programme TEXT, play INTEGER, poster TEXT)',
      );
    final titles = [
      ('heat-1995', 'Heat', 1995, 0, null),
      ('lost-film-2001', 'Lost Film', 2001, 0, null),
      ('pathaan-2023', 'Pathaan', 2023, 0, null),
      ('war-2019', 'War', 2019, 0, null),
      ('gone-show-2010', 'Gone Show', 2010, 1, 10),
    ];
    for (final (i, t) in titles.indexed) {
      db.execute('INSERT INTO titles VALUES (?,?,?,?,?,?,120,?,?,?,?,0,?)', [
        i,
        t.$1,
        t.$2,
        t.$3,
        t.$4,
        '[0]',
        t.$5,
        'Someone',
        'US',
        '',
        'p$i',
      ]);
      db.execute('INSERT INTO details VALUES (?, ?)', [
        t.$1,
        jsonEncode({'title': t.$2, 'year': t.$3, 'type': t.$4 == 1 ? 'series' : 'movie'}),
      ]);
    }
    db.execute("INSERT INTO ranks VALUES ('IN', '[2, 3, 1, 0, 4]')");
    db.execute('INSERT INTO pages VALUES (?, ?)', [
      'home:IN',
      jsonEncode({
        'shelves': [
          {
            'title': 'Popular',
            'rows': [0, 1, 2, 3, 4],
          },
        ],
        'rows': [],
      }),
    ]);
    db.execute('INSERT INTO pages VALUES (?, ?)', [
      'shelves:IN-all',
      jsonEncode({
        'counts': {'movies': 4, 'series': 1, 'anime': 0},
        'shelves': [
          {
            'genre': 'Action',
            'rows': [3, 1, 0],
          },
        ],
      }),
    ]);
    db.execute('INSERT INTO pages VALUES (?, ?)', [
      'franchises',
      jsonEncode([
        {
          'id': 'spy',
          'name': 'Spy',
          'films': [3, 2, 1],
        },
      ]),
    ]);
    if (hidden != null) {
      db.execute('INSERT INTO pages VALUES (?, ?)', ['unplayable', jsonEncode(hidden)]);
    }
    db.close();
    return path;
  }

  test('no-source titles are left out of shelves, folders, counts and the whole list', () async {
    final path = build();
    final catalogue = Catalogue(path);
    expect(catalogue.unplayable, {1, 4});
    // Home's shelves and a list page's opening: only what can be played.
    expect(catalogue.home('IN')!.moving.single.rows.map((m) => m.slug), [
      'heat-1995',
      'pathaan-2023',
      'war-2019',
    ]);
    final opening = catalogue.opening('all', 'IN')!;
    expect(opening.shelves.single.rows.map((m) => m.slug), ['war-2019', 'heat-1995']);
    // "4 movies, 1 series" counts only those shown.
    expect(opening.counts, {'movies': 3, 'series': 0, 'anime': 0});
    // A franchise folder: its films and its count.
    expect(catalogue.titlesAt(catalogue.franchise('spy')!.films).map((m) => m.slug), [
      'war-2019',
      'pathaan-2023',
    ]);
    expect(catalogue.folderCards('IN').single.note, '2 films');
    // Asked for with them, as the folder faces are.
    expect(catalogue.titlesAt([1], withHidden: true).single.noSource, isTrue);
    // A title read on its own says so, and its page still opens.
    expect(catalogue.title('lost-film-2001')!.noSource, isTrue);
    expect(catalogue.title('heat-1995')!.noSource, isFalse);
    expect(catalogue.noSource('gone-show-2010'), isTrue);

    // The whole list: search, filters, browsing, a person's titles and More like this read
    // `rows`; My list, Continue watching and history read `bySlug`, which keeps them.
    final library = Library(path, catalogue);
    await library.load('IN');
    expect(library.rows!.map((m) => m.slug), ['heat-1995', 'pathaan-2023', 'war-2019']);
    expect(library.bySlug.keys, hasLength(5));
    expect(library.bySlug['lost-film-2001']!.noSource, isTrue);
    expect(library.shownBySlug('lost-film-2001'), isNull);
    expect(library.shownBySlug('heat-1995')?.title, 'Heat');
    // Ranking by country still places every title, by its own index position.
    expect(library.bySlug['pathaan-2023']!.rank, 0);
    expect(library.bySlug['lost-film-2001']!.rank, 2);
    expect(library.bySlug['gone-show-2010']!.rank, 4);
    catalogue.close();
  });

  test('a catalogue from before the source check hides nothing', () {
    final catalogue = Catalogue(build(hidden: null));
    expect(catalogue.unplayable, isEmpty);
    expect(catalogue.home('IN')!.moving.single.rows, hasLength(5));
    expect(catalogue.opening('all', 'IN')!.counts['movies'], 4);
    expect(catalogue.noSource('lost-film-2001'), isFalse);
    catalogue.close();
  });

  group('not out yet', () {
    final now = DateTime(2026, 12, 8);
    Title film({String? released, int? year = 2026, bool noSource = false}) => Title(
      slug: 'film',
      title: 'Film',
      year: year,
      type: 'movie',
      genres: const [],
      runtime: 100,
      episodes: null,
      director: const [],
      cast: const [],
      poster: null,
      record: {'released': ?released},
      noSource: noSource,
    );
    Title show({String? released}) => Title(
      slug: 'show',
      title: 'Show',
      year: 2027,
      type: 'series',
      genres: const [],
      runtime: null,
      episodes: 8,
      director: const [],
      cast: const [],
      poster: null,
      record: {'released': ?released},
    );
    Season season(int n, List<Episode> e) => Season(n, e);

    test('a film by its release date, or with none by its year', () {
      expect(releaseOf(film(released: '2026-12-25'), const [], now: now), (
        out: false,
        day: DateTime(2026, 12, 25),
      ));
      expect(releaseOf(film(released: '2026-12-08'), const [], now: now).out, isTrue);
      expect(releaseOf(film(year: 2027), const [], now: now), (out: false, day: null));
      // This year with no date: Play stays (it may be out).
      expect(releaseOf(film(), const [], now: now).out, isTrue);
    });

    test('a series once any numbered episode is out; otherwise its first day to come', () {
      final coming = [
        season(0, [Episode(1, 'Special', 2026, null, null, DateTime(2026, 11, 1))]),
        season(1, [
          Episode(1, 'One', 2027, null, null, DateTime(2027, 1, 10)),
          Episode(2, 'Two', 2027, null, null, DateTime(2027, 1, 17)),
        ]),
      ];
      expect(releaseOf(show(), coming, now: now), (out: false, day: DateTime(2027, 1, 10)));
      expect(comesOut(releaseOf(show(), coming, now: now), now: now), 'Comes out 10 Jan 2027');
      final aired = [
        season(1, [Episode(1, 'One', 2026, null, null, DateTime(2026, 12, 1))]),
        ...coming.skip(1),
      ];
      expect(releaseOf(show(), aired, now: now).out, isTrue);
      // An episode with only a year: out once the year has come.
      expect(
        releaseOf(show(), [
          season(1, [const Episode(1, 'One', 2024, null, null)]),
        ], now: now).out,
        isTrue,
      );
      // No episodes known: by the series' own date.
      expect(releaseOf(show(released: '2027-02-01'), const [], now: now), (
        out: false,
        day: DateTime(2027, 2, 1),
      ));
      expect(comesOut((out: false, day: null)), 'Coming soon');
    });

    testWidgets('a poster not out yet offers the day and My list, never Play or Download', (
      tester,
    ) async {
      final s = Store(File('${dir.path}/watcher.json'));
      final router = AppRouter();
      late BuildContext context;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (c) {
              context = c;
              return const SizedBox();
            },
          ),
        ),
      );
      List<String> labels(Title m) => [
        for (final o in posterOptions(context, m, router, given: s)) o.label,
      ];
      final soon = labels(film(released: '2099-05-01', year: 2099));
      expect(soon.first, startsWith('Comes out 1 May'));
      expect(soon, isNot(contains('Play')));
      expect(soon, isNot(contains('Download')));
      expect(soon, contains('Add to my list'));
      expect(soon, contains('Details'));
      // Out, with no source: Play says so, and still looks.
      final none = labels(film(released: '2001-01-01', year: 2001, noSource: true));
      expect(none.first, 'No source right now');
      expect(none, contains('Download'));
      // Out, with a source: Play.
      expect(labels(film(released: '2001-01-01', year: 2001)).first, 'Play');
    });
  });
}
