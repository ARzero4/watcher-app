// The filters: what each gives, the chips of what's chosen above the results and Clear all, the
// address read and written back (older addresses' left-out options and groups let go), and the
// panel with a keyboard or a remote.
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/browse/chosen_filters.dart';
import 'package:watcher/browse/dropdown.dart';
import 'package:watcher/browse/filter_sheet.dart';
import 'package:watcher/data/catalogue.dart' as data;
import 'package:watcher/data/filters.dart';
import 'package:watcher/data/library.dart';
import 'package:watcher/data/store.dart';
import 'package:watcher/shell/router.dart';

data.Title title(
  String slug, {
  String type = 'movie',
  int? year = 2000,
  int? runtime = 100,
  int? episodes,
  int? seasons,
  List<String> genres = const ['Drama'],
  String? language,
  List<String> networks = const [],
  List<String> countries = const [],
  int rank = 0,
}) => data.Title(
  slug: slug,
  title: slug,
  year: year,
  type: type,
  genres: genres,
  runtime: runtime,
  episodes: episodes,
  director: const ['Someone'],
  cast: const [],
  poster: null,
  rank: rank,
  key: sortKey(slug),
  fold: fold(slug),
  credits: 'someone',
  language: language,
  networks: networks,
  seasons: seasons,
  countries: countries,
);

// Each test asks with its own catalogue version, so browse's kept answer is never another's.
var _version = 1000;

void main() {
  Store memoryStore() {
    final folder = Directory.systemTemp.createTempSync('watcher-filters-');
    addTearDown(() => folder.deleteSync(recursive: true));
    return Store(File('${folder.path}/watcher.json'));
  }

  List<String> slugs(Browsed view) => view.results.map((m) => m.slug).toList();

  final rows = [
    title(
      'short-hindi',
      rank: 0,
      year: 1975,
      runtime: 80,
      language: 'hi',
      genres: const ['Horror'],
    ),
    title(
      'mid-english',
      rank: 1,
      year: 1988,
      runtime: 110,
      language: 'en',
      genres: const ['Comedy'],
    ),
    title(
      'long-english',
      rank: 2,
      year: 2012,
      runtime: 150,
      language: 'en',
      genres: const ['Horror'],
    ),
    title(
      'one-season',
      rank: 3,
      type: 'series',
      runtime: 45,
      episodes: 8,
      seasons: 1,
      language: 'en',
      networks: const ['Netflix'],
    ),
    title(
      'many-seasons',
      rank: 4,
      type: 'series',
      runtime: 22,
      episodes: 200,
      seasons: 9,
      language: 'ja',
      networks: const ['TOKYO MX', 'Netflix'],
    ),
    title(
      'few-seasons',
      rank: 5,
      type: 'series',
      runtime: 50,
      episodes: 30,
      seasons: 3,
      language: 'cn',
      networks: const ['&TV'],
    ),
  ];

  test('each filter gives the titles it says', () {
    final store = memoryStore();
    Browsed view(String kind, Map<String, String> params) =>
        browse(kind, params, store, rows, _version++);

    expect(slugs(view('all', {'language': 'hi'})), ['short-hindi']);
    expect(slugs(view('all', {'language': 'en,ja'})), hasLength(4));
    // Groups no longer offered (Length, Seasons, Network, Country, Format) are let go.
    expect(slugs(view('series', {'network': 'netflix', 'seasons': 'one'})), hasLength(3));
    expect(slugs(view('movies', {'length': 'short'})), hasLength(3));
    expect(slugs(view('movies', {'from': '1980', 'to': '1999'})), ['mid-english']);
    expect(slugs(view('movies', {'from': '1980'})), ['mid-english', 'long-english']);
    expect(slugs(view('movies', {'to': '1980'})), ['short-hindi']);
    // An address from before the range, with decades, still works.
    final old = view('movies', {'decade': '1970,1980'});
    expect(slugs(old), ['short-hindi', 'mid-english']);
    expect(old.chosen, 1);
    expect(describe(old.active, old.sort, old.found), '1970 to 1989.');
    final seventies = view('movies', {'decade': '1970'});
    expect(describe(seventies.active, seventies.sort, seventies.found), '1970s.');
    expect(languageLabel('cn'), 'Cantonese');
    expect(languageLabel('hi'), 'Hindi');
  });

  test('your viewing, named as My list\'s chips: not started, watching, watched, on my list', () {
    final store = memoryStore();
    store.saveProgress('mid-english', 600, 6000);
    store.saveProgress('long-english', 8900, 9000);
    store.toggleList('one-season');
    Browsed view(Map<String, String> params) => browse('all', params, store, rows, _version++);

    // Started or finished is seen; the rest are not.
    expect(slugs(view({'viewing': 'not-seen'})), [
      'short-hindi',
      'one-season',
      'many-seasons',
      'few-seasons',
    ]);
    expect(slugs(view({'viewing': 'in-list'})), ['one-season']);
    expect(slugs(view({'viewing': 'in-progress'})), ['mid-english']);
    // Played to its end, or marked by hand.
    expect(slugs(view({'viewing': 'watched'})), ['long-english']);
    store.setWatched('few-seasons', true);
    expect(slugs(view({'viewing': 'watched'})), containsAll(['long-english', 'few-seasons']));
    store.setWatched('few-seasons', false);
    // The older "not started" still reads from an address, but isn't offered.
    expect(slugs(view({'viewing': 'not-started'})), hasLength(5));
    final viewing = facets(
      'all',
      readFilters(const {}),
      rows,
      store,
    ).firstWhere((f) => f.group.key == 'viewing').options;
    expect([for (final o in viewing) o.value], ['not-seen', 'in-progress', 'watched', 'in-list']);
    expect(
      [for (final o in viewing) o.label],
      ['Not started', 'Watching', 'Watched', 'On my list'],
    );
  });

  test('a tap chooses an option and a second takes it off; one left out before is let go', () {
    final store = memoryStore();
    final view = browse('movies', {'genre': '-horror'}, store, rows, _version++);
    expect(slugs(view), hasLength(3));
    expect(view.chosen, 0);
    expect(describe(view.active, view.sort, view.found), '');

    final genre = groups.firstWhere((g) => g.key == 'genre');
    var state = readFilters(const {});
    state = pick(state, genre, 'horror');
    expect(state['genre'], ['horror']);
    state = pick(pick(state, genre, 'comedy'), genre, 'horror');
    expect(state['genre'], ['comedy']);
    // A single choice is replaced.
    final viewing = groups.firstWhere((g) => g.key == 'viewing');
    state = pick(pick(state, viewing, 'in-list'), viewing, 'in-progress');
    expect(state['viewing'], ['in-progress']);
    expect(pick(state, viewing, '')['viewing'], isEmpty);
  });

  test('an option that would give nothing stays, counted 0, and the most used come first', () {
    final store = memoryStore();
    final state = readFilters(const {'from': '1980', 'to': '1989'});
    final genre = facets(
      'movies',
      state,
      rows.where((m) => m.type == 'movie').toList(),
      store,
    ).firstWhere((f) => f.group.key == 'genre');
    expect(genre.options.map((o) => (o.value, o.count, o.total)), [
      ('horror', 0, 2),
      ('comedy', 1, 1),
    ]);
  });

  // Kept by the list itself: another list of the same size with the same first and last titles
  // (a refilter swapping one in the middle, another search) is counted afresh.
  test('the panel’s totals and names follow a new list with the same size and ends', () {
    final store = memoryStore();
    final first = title('first', genres: const ['Drama']);
    final last = title('last', genres: const ['Drama']);
    List<(String, int)> genres(List<data.Title> pool) => [
      for (final o in facets(
        'movies',
        const {},
        pool,
        store,
      ).firstWhere((f) => f.group.key == 'genre').options)
        (o.value, o.total),
    ];
    expect(
      genres([
        first,
        title('mid', genres: const ['Comedy']),
        last,
      ]),
      [('drama', 2), ('comedy', 1)],
    );
    expect(
      genres([
        first,
        title('other', genres: const ['Horror']),
        last,
      ]),
      [('drama', 2), ('horror', 1)],
    );
  });

  test('hidden titles asked about don’t push the searches kept out of their place', () {
    final store = memoryStore();
    final shown = [title('alien'), title('aliens')];
    final found = search('alien', shown);
    final view = browse('all', const {'q': 'alien'}, store, shown, ++_version);
    for (var i = 0; i < 10; i++) {
      // A new list of hidden titles each time, as Library.hidden's filtered copy is.
      expect(hiddenOffered('all', view, store, [title('alien-$i')]), hasLength(1));
    }
    expect(identical(search('alien', shown), found), isTrue);
  });

  test('each title’s words, spelt loosely, come with the catalogue, not at the first search', () {
    final spelt = spellingsOf('dilwale dulhania', 'shah rukh khan', 'ddlj');
    expect(spelt.looseWords.split(' '), [loose('dilwale'), loose('dulhania'), loose('ddlj')]);
    final m = data.Title(
      slug: 'ddlj',
      title: 'Dilwale Dulhania',
      year: 1995,
      type: 'movie',
      genres: const [],
      runtime: 180,
      episodes: null,
      director: const [],
      cast: const [],
      poster: null,
      fold: 'dilwale dulhania',
      spelt: spelt,
    );
    // One letter out, found by those words.
    expect(search('dulhxnia', [m]), [m]);
  });

  test('the address round trip keeps every choice', () {
    const params = {
      'q': 'night',
      'genre': 'comedy,horror',
      'from': '1970',
      'to': '1989',
      'language': 'en',
      'rating': '7',
      'viewing': 'not-seen',
      'sort': 'newest',
    };
    final state = readFilters(params);
    final href = Uri.parse(filterHref('all', params, state, 'newest'));
    expect(href.path, '/all');
    expect(href.queryParameters, params);
    expect(readFilters(href.queryParameters), state);
    // Decades become years, and the years are put in order.
    expect(
      Uri.parse(filterHref('movies', const {}, readFilters(const {'decade': '1940'}), 'popular'))
          .queryParameters,
      {'from': '1940', 'to': '1949'},
    );
    expect(readFilters(const {'from': '1999', 'to': '1990'})['from'], ['1990']);
    expect(filterHref('movies', const {'genre': 'drama'}, noFilters(), defaultSort), '/movies');
  });

  group('the chips above the results', () {
    Future<AppRouter> show(WidgetTester tester, String address, {bool phone = false}) async {
      if (phone) {
        tester.view.physicalSize = const Size(400, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
      }
      final store = memoryStore();
      final router = AppRouter()..go(address);
      final kind = router.path.substring(1);
      await tester.pumpWidget(
        MaterialApp(
          home: Material(
            child: ListenableBuilder(
              listenable: router,
              builder: (_, _) => Wrap(
                children: chosenChips(
                  router: router,
                  kind: kind,
                  view: browse(kind, router.here.queryParameters, store, rows, _version++),
                ),
              ),
            ),
          ),
        ),
      );
      return router;
    }

    testWidgets('show each choice, and its x takes it off', (tester) async {
      final router = await show(
        tester,
        '/movies?genre=comedy,horror&from=1980&to=1989&sort=newest&q=x',
      );
      expect(find.text('Comedy'), findsOneWidget);
      expect(find.text('Horror'), findsOneWidget);
      expect(find.text('1980s'), findsOneWidget);
      // The sort is in the toolbar's own Sort, not a chip.
      expect(find.text('Newest first'), findsNothing);

      await tester.tap(find.text('Horror'));
      await tester.pump();
      expect(router.here.queryParameters['genre'], 'comedy');
      await tester.tap(find.text('1980s'));
      await tester.pump();
      expect(router.here.queryParameters.containsKey('from'), isFalse);
      expect(router.here.queryParameters, {'genre': 'comedy', 'sort': 'newest', 'q': 'x'});
    });

    testWidgets('Clear takes every filter and the sort off, and keeps the search', (tester) async {
      final router = await show(tester, '/movies?genre=comedy&language=en&sort=title&q=x');
      await tester.tap(find.text('Clear'));
      await tester.pump();
      expect(router.here.toString(), '/movies?q=x');
      expect(find.text('Clear'), findsNothing);
    });

    for (final phone in [false, true]) {
      testWidgets('on All the type is lit in its own chips, so it isn\'t shown and Clear keeps it'
          '${phone ? ', on a phone too' : ''}', (tester) async {
        final router = await show(tester, '/all?type=series&language=en', phone: phone);
        expect(find.text('Series'), findsNothing);
        expect(find.text('English'), findsOneWidget);
        await tester.tap(find.text('Clear'));
        await tester.pump();
        expect(router.here.toString(), '/all?type=series');
      });
    }

    testWidgets('two types aren\'t lit in the type chips: shown here', (tester) async {
      await show(tester, '/all?type=series,movie');
      expect(find.text('Series'), findsOneWidget);
    });

    testWidgets('nothing chosen shows nothing', (tester) async {
      await show(tester, '/movies?list=1');
      expect(find.text('Clear'), findsNothing);
    });
  });

  group('the panel', () {
    final films = [
      title('a', genres: const ['Comedy']),
      title('b', genres: const ['Horror']),
      title('c', genres: const ['Horror']),
    ];

    Future<AppRouter> open(WidgetTester tester) async {
      final store = memoryStore();
      final router = AppRouter()..go('/movies?list=1');
      final version = _version++;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(
                PageRouteBuilder<void>(
                  pageBuilder: (_, _, _) => Material(
                    child: SizedBox(
                      width: 420,
                      height: 600,
                      child: ListenableBuilder(
                        listenable: router,
                        builder: (_, _) => FilterPanel(
                          router: router,
                          phone: false,
                          rows: films,
                          store: store,
                          version: version,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              child: const Text('Filter'),
            ),
          ),
        ),
      );
      return router;
    }

    testWidgets('on All its Type is left out while the page\'s toolbar has the type chips', (
      tester,
    ) async {
      final store = memoryStore();
      final router = AppRouter()..go('/all?genre=horror');
      final mixed = [
        ...films,
        title('s', type: 'series', episodes: 8, genres: const ['Horror']),
      ];
      Future<void> pump() => tester.pumpWidget(
        MaterialApp(
          home: Material(
            child: SizedBox(
              width: 420,
              height: 900,
              child: FilterPanel(
                router: router,
                phone: false,
                rows: mixed,
                store: store,
                version: _version++,
              ),
            ),
          ),
        ),
      );
      await pump();
      expect(find.text('Type'), findsOneWidget);
      filtersOnPage.value++;
      addTearDown(() => filtersOnPage.value--);
      await pump();
      expect(find.text('Type'), findsNothing);
      expect(find.text('Genre'), findsOneWidget);
    });

    testWidgets('a keyboard or remote opens it on its first group; arrows, OK and Back', (
      tester,
    ) async {
      final router = await open(tester);
      // Moving with keys puts the focus where a remote would have it, then Enter opens it.
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('Filter and sort'), findsOneWidget);
      final first = FocusManager.instance.primaryFocus?.context;
      expect(first?.findAncestorWidgetOfExactType<Dropdown>()?.label, 'Sort by');

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pump();
      final picked = router.here.queryParameters['genre'];
      expect(['comedy', 'horror'], contains(picked));
      // OK again takes it off.
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pump();
      expect(router.here.queryParameters['genre'], isNull);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('Filter and sort'), findsNothing);
    });

    testWidgets('touch leaves the focus alone; a tap chooses an option', (tester) async {
      final router = await open(tester);
      await tester.tap(find.text('Filter'));
      await tester.pumpAndSettle();
      expect(
        FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<Dropdown>(),
        isNull,
      );
      expect(find.text('Show 3 titles'), findsOneWidget);
      await tester.tap(find.textContaining('Horror'));
      await tester.pump();
      expect(router.here.queryParameters['genre'], 'horror');
      expect(find.text('Show 2 titles'), findsOneWidget);
    });

    testWidgets('years are typed as a range, or picked by decade', (tester) async {
      final router = await open(tester);
      await tester.tap(find.text('Filter'));
      await tester.pumpAndSettle();
      // One decade only among these films, so there are no years to choose; any range typed in
      // an address still shows.
      expect(find.text('Years'), findsNothing);
      router.go('/movies?list=1&from=1990', replace: true);
      await tester.pump();
      expect(find.text('Years'), findsOneWidget);
      await tester.enterText(find.widgetWithText(TextField, 'To'), '2005');
      await tester.pump();
      expect(router.here.queryParameters['to'], '2005');
      await tester.tap(find.textContaining('2000s'));
      await tester.pump();
      expect(router.here.queryParameters['from'], '2000');
      expect(router.here.queryParameters['to'], '2009');
    });
  });
}
