// The UI deep dive of 9 Dec, section 3: My list's toolbar, columns and Select mode, the year in
// review, search's chips and captions, and the one page frame, at 1366, 1920 and a TV's 960, and
// on phones at 360 and 412, where no chip row may run off the screen.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watcher/browse/browse_page.dart';
import 'package:watcher/browse/dropdown.dart';
import 'package:watcher/browse/my_list_page.dart';
import 'package:watcher/browse/results_view.dart';
import 'package:watcher/data/catalogue.dart' as data;
import 'package:watcher/data/filters.dart';
import 'package:watcher/data/library.dart';
import 'package:watcher/data/store.dart';
import 'package:watcher/data/view_choice.dart';
import 'package:watcher/data/year_review.dart';
import 'package:watcher/design/stars.dart';
import 'package:watcher/design/tap.dart';
import 'package:watcher/design/tokens.dart';
import 'package:watcher/home/conveyor.dart' show TrailView;
import 'package:watcher/home/widgets.dart' show Intertitle;
import 'package:watcher/shell/year_page.dart';

Future<void> load(String family, String file) async {
  final loader = FontLoader(family)
    ..addFont(Future.value(ByteData.sublistView(File(file).readAsBytesSync())));
  await loader.load();
}

data.Title title(
  String slug, {
  String? name,
  String type = 'movie',
  List<String> director = const ['Christopher Nolan'],
  int? episodes,
  int? runtime = 169,
  double? score = 8.5,
  List<String> genres = const ['Science Fiction', 'Drama', 'Adventure'],
}) => data.Title(
  slug: slug,
  title: name ?? slug,
  year: 2014,
  type: type,
  genres: genres,
  runtime: runtime,
  episodes: episodes,
  director: director,
  cast: const ['Matthew McConaughey'],
  poster: null,
  score: score,
  votes: -1,
  key: sortKey(name ?? slug),
  fold: fold(name ?? slug),
);

Future<void> sized(WidgetTester tester, Size size, {double text = 1}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = text;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
}

Widget page(Widget child) => MaterialApp(
  home: Scaffold(
    body: Align(alignment: Alignment.topLeft, child: child),
  ),
);

void main() {
  late Directory folder;
  late ViewChoice views;

  setUpAll(() async {
    await load(Face.text, 'assets/fonts/LibreFranklin.ttf');
    await load(Face.display, 'assets/fonts/BigShouldersDisplay.ttf');
  });
  setUp(() {
    folder = Directory.systemTemp.createTempSync('watcher-ui-lists-');
    views = ViewChoice(File('${folder.path}/views.json'));
  });
  tearDown(() {
    onTv = false;
    try {
      folder.deleteSync(recursive: true);
    } on FileSystemException {
      // Still held on Windows: left for the system.
    }
  });

  List<Widget> chips({String lit = 'All'}) => [
    for (final l in ['All', 'Movies', 'Series', 'Anime'])
      ListChip(label: l, on: l == lit, onTap: () {}),
    const ChipDivider(),
    for (final l in ['Not started', 'Watching', 'Watched', 'On Home'])
      ListChip(label: l, on: l == lit, onTap: () {}),
  ];

  Widget sortBox() => Dropdown(
    label: 'Sort by',
    single: true,
    options: const [Option('added', 'Recently added', -1)],
    chosen: const ['added'],
    onToggle: (_) {},
  );

  group('My list on a computer', () {
    for (final (name, size, tv) in [
      ('1366', const Size(1366, 768), false),
      ('1920', const Size(1920, 1080), false),
      ('TV', const Size(960, 540), true),
    ]) {
      testWidgets('one toolbar 44 high at $name: chips, Sort, the pill and Select', (tester) async {
        onTv = tv;
        await sized(tester, size);
        final g = gutter(size.width);
        await tester.pumpWidget(
          page(
            Padding(
              padding: EdgeInsets.symmetric(horizontal: g),
              child: MyListToolbar(
                chips: ChipRow(children: chips(lit: 'On Home')),
                sort: sortBox(),
                view: ViewSwitch(choice: views, compact: size.width < 1500),
                select: FilterButton(label: 'Select', onTap: () {}),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(tester.getSize(find.byType(MyListToolbar)).height, controlHeight);
        // Everything on the one line, Select ending on the page's right edge.
        final select = tester.getRect(find.text('Select'));
        expect(select.right, lessThanOrEqualTo(size.width - g));
        for (final kind in [ListChip, Dropdown, ViewSwitch, FilterButton]) {
          expect(
            tester.getCenter(find.byType(kind).first).dy,
            moreOrLessEquals(controlHeight / 2, epsilon: 1),
            reason: '$kind',
          );
        }
        // The lit chip is in view, clear of Sort.
        final lit = tester.getRect(find.text('On Home'));
        expect(lit.right, lessThan(tester.getRect(find.byType(Dropdown)).left));
        expect(lit.left, greaterThanOrEqualTo(g));
        if (!tv) {
          // A computer's chips all fit, nothing scrolled away.
          expect(tester.getRect(find.text('All')).left, greaterThanOrEqualTo(g));
        }
      });
    }

    test('the list\'s columns: Genre and Added only with room for them', () {
      expect(listColumns(1920 - 2 * gutter(1920)), (genre: true, added: true));
      expect(listColumns(1366 - 2 * gutter(1366)), (genre: true, added: true));
      expect(listColumns(1100 - 2 * gutter(1100)), (genre: false, added: false));
    });

    testWidgets('a row in columns: thumbnail, credit, genre, progress, year, length, added', (
      tester,
    ) async {
      await sized(tester, const Size(1366, 768));
      final m = title('supernatural', name: 'Supernatural', type: 'series', episodes: 327);
      await tester.pumpWidget(
        page(
          SizedBox(
            width: 1366 - 2 * gutter(1366),
            child: Column(
              children: [
                const ListTableHead(room: (genre: true, added: true)),
                ListTableRow(
                  movie: m,
                  room: (genre: true, added: true),
                  facts: (
                    watched: false,
                    part: null,
                    episode: (season: '15', episode: '19'),
                    added: DateTime(2026, 11, 3),
                  ),
                  onTap: () {},
                ),
              ],
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      for (final head in ['Title', 'Director or star', 'Genre', 'Progress', 'Year', 'Length']) {
        expect(find.text(head), findsOneWidget, reason: head);
      }
      expect(find.text('Added'), findsOneWidget);
      // Length never on two lines.
      final length = tester.getSize(find.text('327 episodes'));
      expect(length.height, lessThan(30));
      expect(find.text('S15 E19'), findsOneWidget);
      expect(find.text('3 Nov'), findsOneWidget);
      expect(find.text('Christopher Nolan'), findsOneWidget);
      // A title with no poster shows its title card, 56 across.
      expect(tester.getSize(find.byType(Intertitle)).width, 56);
      // The genres whole, as many as fit.
      final genre = tester.widget<Text>(
        find.descendant(of: find.byType(WordFit).last, matching: find.byType(Text)),
      );
      expect(genre.data, isNot(endsWith('…')));
      expect(genre.data, startsWith('Science Fiction'));
    });
  });

  group('Select mode', () {
    testWidgets('posters keep the grid with a 28 box to tick; a tick is on its own', (
      tester,
    ) async {
      await sized(tester, const Size(1366, 768));
      await tester.pumpWidget(
        page(
          Row(
            children: [
              SizedBox(
                width: 180,
                child: PosterFace(movie: title('heat', name: 'Heat'), width: 180, chosen: true),
              ),
              const SizedBox(width: 20),
              SizedBox(
                width: 180,
                child: PosterFace(
                  movie: title('ran', name: 'Ran'),
                  width: 180,
                  chosen: false,
                  seen: true,
                ),
              ),
            ],
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      final boxes = find.byType(TickBox);
      expect(boxes, findsNWidgets(2));
      expect(tester.getSize(boxes.first), const Size(28, 28));
      // The ticked one has the check; the one watched doesn't show its watched mark meanwhile.
      expect(find.byIcon(Icons.check), findsOneWidget);
      expect(find.byIcon(Icons.check_circle), findsNothing);
      // At the poster's top left.
      expect(tester.getTopLeft(boxes.first), const Offset(Space.s2, Space.s2));
    });

    testWidgets('a row in columns has its box at the left', (tester) async {
      await sized(tester, const Size(1366, 768));
      await tester.pumpWidget(
        page(
          SizedBox(
            width: 1200,
            child: ListTableRow(
              movie: title('heat', name: 'Heat'),
              room: (genre: true, added: false),
              facts: (watched: true, part: null, episode: null, added: null),
              chosen: true,
              onTap: () {},
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(tester.getTopLeft(find.byType(TickBox)).dx, 0);
      expect(find.text('Watched'), findsOneWidget);
      expect(find.text('Added'), findsNothing);
    });

    testWidgets('the bar of actions fits a small laptop on one line', (tester) async {
      await sized(tester, const Size(1366, 768));
      await tester.pumpWidget(
        page(
          Center(
            child: SelectBar(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: SelectActions(chosen: 3, onRemove: () {}, onMark: () {}, onTop: () {}),
                  ),
                  const SizedBox(width: Space.s4),
                  FilterButton(label: 'Done', onTap: () {}),
                ],
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('3 chosen'), findsOneWidget);
      expect(
        tester.getCenter(find.text('Move to top')).dy,
        moreOrLessEquals(tester.getCenter(find.text('3 chosen')).dy, epsilon: 2),
      );
    });
  });

  group('phones: no chip row runs off the screen', () {
    for (final (width, text) in [(360.0, 1.0), (360.0, 1.3), (360.0, 1.6), (412.0, 1.0)]) {
      testWidgets('at $width, text ${text}x', (tester) async {
        handheld = true;
        addTearDown(() => handheld = false);
        await sized(tester, Size(width, 800), text: text);
        final g = gutter(width);
        Future<void> show(String lit) async {
          await tester.pumpWidget(
            page(
              SizedBox(
                width: width,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      height: controlHeight,
                      child: ChipRow(
                        padding: EdgeInsets.symmetric(horizontal: g),
                        children: chips(lit: lit),
                      ),
                    ),
                    const SizedBox(height: Space.s3),
                    Padding(
                      padding: EdgeInsets.symmetric(horizontal: g),
                      child: NarrowListControls(
                        sort: sortBox(),
                        select: FilterButton(label: 'Select', onTap: () {}),
                        view: ViewSwitch(choice: views, compact: true),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
        }

        await show('All');
        expect(tester.takeException(), isNull);
        // The first chip starts on the page's edge, whole.
        expect(tester.getRect(find.text('All')).left, greaterThanOrEqualTo(g));
        // Sort, Select and the pill on one line, inside the page's edges.
        final select = tester.getRect(find.text('Select'));
        final pill = tester.getRect(find.byType(ViewSwitch));
        expect(pill.center.dy, moreOrLessEquals(select.center.dy, epsilon: 2));
        expect(pill.right, lessThanOrEqualTo(width - g + 0.5));
        expect(tester.getRect(find.byType(Dropdown)).width, greaterThan(80));
        // The last chip lit is brought whole into view, clear of the fade.
        await show('On Home');
        final lit = tester.getRect(find.text('On Home'));
        expect(lit.right, lessThanOrEqualTo(width));
        expect(lit.left, greaterThanOrEqualTo(0));
      });
    }
  });

  group('captions', () {
    test('in the shelves\' order: credit, then length and rating, or why, or the place', () {
      final m = title('interstellar', name: 'Interstellar');
      expect(m.shortCredit, endsWith(', 2014'));
      expect(gridMore(m), ['169 min', 'rated 8.5']);
      expect(gridMore(m, why: 'with Michael Caine'), ['with Michael Caine']);
      expect(gridMore(m, place: 'Season 1, episode 1'), ['Season 1, episode 1']);
    });

    test('cut after a whole word, never in the middle of one', () {
      final style = textStyle(size: TypeSize.fs15);
      const long = 'Harry Potter and the Deathly Hallows: Part 2';
      for (final w in [60.0, 100.0, 140.0, 200.0]) {
        final t = fitWords(long, style, w);
        if (t == long) continue;
        expect(t, endsWith('…'));
        final kept = t.substring(0, t.length - 1);
        expect(long.startsWith(kept), isTrue, reason: t);
        // The next letter in the full title is a space or punctuation, not a letter.
        expect(RegExp(r'^[\s:,]').hasMatch(long.substring(kept.length)), isTrue, reason: t);
      }
      // Parts are dropped whole from the end.
      expect(fitParts(['2017', 'Series', '26 episodes'], style, 120), '2017, Series');
    });

    testWidgets('a grid poster reads title, "Nolan, 2014", then the rest, cut at words', (
      tester,
    ) async {
      await sized(tester, const Size(1366, 768));
      final m = title(
        'dark',
        name: 'Dark: The Complete Story of a Small German Town',
        type: 'series',
        episodes: 26,
        director: const [],
      );
      await tester.pumpWidget(
        page(
          SizedBox(
            width: 170,
            child: PosterFace(movie: m, width: 170, more: gridMore(m)),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      final texts = [
        for (final t in tester.widgetList<Text>(
          find.descendant(of: find.byType(WordFit), matching: find.byType(Text)),
        ))
          t.data!,
      ];
      expect(texts, hasLength(3));
      expect(texts[1], 'Series, 2014');
      expect(texts[2], '26 episodes, rated 8.5');
      expect(texts[0], endsWith('…'));
      expect(m.title.substring(texts[0].length - 1).startsWith(' '), isTrue, reason: texts[0]);
      // No poster: its title card, never a grey box.
      expect(find.byType(Intertitle), findsOneWidget);
    });
  });

  group('search', () {
    test('kind chips count each kind with the other filters on, the type left out', () {
      final store = Store(File('${folder.path}/s.json'));
      final rows = [
        for (var i = 0; i < 5; i++) title('m$i', name: 'Film $i', genres: const ['Drama']),
        for (var i = 0; i < 3; i++)
          title('s$i', name: 'Show $i', type: 'series', episodes: 10, genres: const ['Drama']),
        title('a0', name: 'Anime 0', type: 'anime', episodes: 12, genres: const ['Comedy']),
      ];
      final view = browse('all', {'type': 'movie'}, store, rows, 1);
      expect(view.results, hasLength(5));
      expect(typeCounts(view, store), {'movie': 5, 'series': 3, 'anime': 1});
      final drama = browse('all', {'type': 'series', 'genre': 'drama'}, store, rows, 1);
      expect(typeCounts(drama, store), {'movie': 5, 'series': 3});
    });

    testWidgets('one List | Posters pill everywhere; a phone\'s is its icons, still named', (
      tester,
    ) async {
      await sized(tester, const Size(412, 800));
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(page(ViewToggle(choice: views)));
      expect(find.byType(ViewSwitch), findsOneWidget);
      expect(find.text('List'), findsNothing);
      expect(find.bySemanticsLabel(RegExp('^Posters')), findsOneWidget);
      expect(tester.getSize(find.byType(ViewSwitch)).height, controlHeight);
      await tester.tap(find.byIcon(Icons.view_list));
      expect(views.of(), ResultsView.list);
      semantics.dispose();
    });

    testWidgets('a row of posters has its still trail behind it, inside its own box', (
      tester,
    ) async {
      await sized(tester, const Size(1366, 768));
      await tester.pumpWidget(
        page(
          SizedBox(
            width: 1366,
            child: TrailedRow(
              movies: [title('a'), title('b'), title('c')],
              tile: 180,
              height: 300,
              gap: 20,
              below: 32,
              builder: (m) => ColoredBox(color: Tone.surface2, child: Text(m.slug)),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byType(TrailView), findsOneWidget);
      expect(tester.getSize(find.byType(TrailedRow)), const Size(1366, 332));
      // Clipped to the row, so it never lies over the row above.
      expect(
        find.ancestor(of: find.byType(TrailView), matching: find.byType(ClipRect)),
        findsWidgets,
      );
    });
  });

  group('one page frame', () {
    testWidgets('a single column centres at 960, text at its left, stars in the margins', (
      tester,
    ) async {
      await sized(tester, const Size(1920, 1080));
      await tester.pumpWidget(
        page(
          const SizedBox(
            width: 1920,
            child: CentredPage(
              seed: 3,
              child: PageHeading(title: 'Coming soon', intro: Intro('New episodes.')),
            ),
          ),
        ),
      );
      final g = gutter(1920);
      final heading = tester.getRect(find.text('Coming soon'));
      expect(heading.left, moreOrLessEquals((1920 - 960) / 2, epsilon: 1));
      expect(tester.getRect(find.textContaining('New episodes.')).left, heading.left);
      final fields = find.byType(StarField);
      expect(fields, findsNWidgets(2));
      for (final f in fields.evaluate()) {
        final r = tester.getRect(find.byWidget(f.widget));
        expect(r.overlaps(heading.inflate(g - 1)), isFalse);
      }
    });

    testWidgets('no stars without a seed (the shell\'s frame draws its own) or on a phone', (
      tester,
    ) async {
      await sized(tester, const Size(1920, 1080));
      await tester.pumpWidget(page(const CentredPage(child: SizedBox(height: 100))));
      expect(find.byType(StarField), findsNothing);
      await sized(tester, const Size(412, 800));
      await tester.pumpWidget(page(const CentredPage(seed: 1, child: SizedBox(height: 100))));
      expect(find.byType(StarField), findsNothing);
    });

    testWidgets('a heading\'s summary sits on its line, after the title', (tester) async {
      await sized(tester, const Size(1366, 768));
      await tester.pumpWidget(
        page(
          SizedBox(
            width: 1366,
            child: PageHeading(
              title: 'My list',
              aside: myListSummary(titles: 23, watching: 6, fresh: 4),
              action: FilterButton(label: 'Coming soon', onTap: () {}),
            ),
          ),
        ),
      );
      expect(find.text('23 titles · 6 watching · 4 with new episodes'), findsOneWidget);
      final title = tester.getRect(find.text('My list'));
      final aside = tester.getRect(find.text('23 titles · 6 watching · 4 with new episodes'));
      expect(aside.left, greaterThan(title.right));
      expect(aside.bottom, moreOrLessEquals(title.bottom, epsilon: 8));
      expect(myListSummary(titles: 1), '1 title');
    });
  });

  group('the year in review', () {
    Store watched(Directory dir) {
      final store = Store(File('${dir.path}/y.json'));
      store.saveProgress('interstellar', 4 * 3600, 4 * 3600 + 60);
      store.saveProgress('heat', 2 * 3600, 2 * 3600 + 60);
      for (var e = 1; e <= 4; e++) {
        store.saveProgress('dark/1:$e', 2700, 3000);
      }
      return store;
    }

    final titles = {
      'interstellar': title('interstellar', name: 'Interstellar'),
      'heat': title('heat', name: 'Heat', genres: const ['Crime', 'Drama']),
      'dark': title('dark', name: 'Dark', type: 'series', episodes: 26, genres: const ['Drama']),
    };

    test('the most watched, the months and the genres\' shares, from what\'s kept', () {
      final r = yearInReview(watched(folder), DateTime.now().year, (s) => titles[s]);
      expect(r.top.map((t) => t.slug), ['interstellar', 'dark', 'heat']);
      expect(r.top.first.hours, closeTo(4, 0.01));
      expect(r.months, hasLength(12));
      expect(r.months[DateTime.now().month - 1], closeTo(r.hours, 0.01));
      expect(r.genreShares.first.genre, 'Drama');
      expect(r.genreShares.fold(0.0, (a, s) => a + s.share), lessThanOrEqualTo(1.0001));
      expect(r.binge?.episodes, 4);
      expect(hoursLabel(0.5), '30 min');
      expect(hoursLabel(2.5), '2.5 h');
      expect(hoursLabel(2), '2 h');
      expect(hoursLabel(31.4), '31 h');
    });

    for (final (name, size, tv, twoColumns) in [
      ('1366', const Size(1366, 768), false, true),
      ('1920', const Size(1920, 1080), false, true),
      ('TV', const Size(960, 540), true, false),
      ('phone 360', const Size(360, 800), false, false),
    ]) {
      testWidgets('laid out at $name', (tester) async {
        onTv = tv;
        await sized(tester, size);
        final r = yearInReview(watched(folder), DateTime.now().year, (s) => titles[s]);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: YearReviewView(review: r, ended: false, titleOf: (s) => titles[s]),
              ),
            ),
          ),
        );
        expect(tester.takeException(), isNull);
        expect(find.text('Your ${r.year}'), findsOneWidget);
        // The four numbers across the hero's foot: four on a line, or two on a phone.
        final hours = tester.getRect(find.text('Hours watched'));
        final episodes = tester.getRect(find.text('Episodes'));
        expect(hours.top == episodes.top, size.width > phoneWidth);
        final most = tester.getRect(find.text('Most watched'));
        final genres = tester.getRect(find.text('Genres'));
        if (twoColumns) {
          expect(genres.left, greaterThan(size.width * 0.55));
          expect(genres.top, moreOrLessEquals(most.top, epsilon: 1));
        } else {
          expect(genres.top, greaterThan(most.bottom));
          expect(genres.left, most.left);
        }
        expect(find.byType(MonthBars), findsOneWidget);
        expect(find.textContaining('%'), findsWidgets);
        expect(find.text('4 episodes of Dark'), findsOneWidget);
      });
    }
  });
}
