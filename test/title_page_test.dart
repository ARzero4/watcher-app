// The title page (the 9 Dec deep dive): the same hero as Home's at every size, the row of round
// actions under Play and what a screen reader hears of it, the overview beside the facts, the
// episodes' heading with the season choice beside it and rows that keep a name with its year and
// length; and the bugs around it: "More from" past seven on a wide window, the filter panel's
// People box, a person's heading and toolbar, and poster captions' surnames.
import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watcher/browse/browse_page.dart' show Intro, PageHeading;
import 'package:watcher/browse/dropdown.dart' show Dropdown;
import 'package:watcher/design/chip_row.dart';
import 'package:watcher/browse/person_page.dart';
import 'package:watcher/browse/results_view.dart' show ViewSwitch;
import 'package:watcher/data/people.dart' show Credit;
import 'package:watcher/data/view_choice.dart';
import 'package:watcher/data/catalogue.dart' as data;
import 'package:watcher/data/catalogue.dart' show surnameOf;
import 'package:watcher/design/tap.dart';
import 'package:watcher/design/tokens.dart';
import 'package:watcher/home/home_page.dart' show heroHeight;
import 'package:watcher/home/widgets.dart';
import 'package:watcher/main.dart' show tvOverscan;
import 'package:watcher/shell/router.dart';
import 'package:watcher/title/episodes.dart';
import 'package:watcher/title/title_hero.dart';
import 'package:watcher/title/title_menu.dart';
import 'package:watcher/title/title_page.dart' show TitleBody;

data.Title film(int i, {List<String> director = const ['Someone Else']}) => data.Title(
  slug: 'film-$i',
  title: 'Film $i',
  year: 2014,
  type: 'movie',
  genres: const [],
  runtime: 100,
  episodes: null,
  director: director,
  cast: const [],
  poster: null,
);

// Every action, as a film out with a trailer and everything off.
List<TitleAction> everyAction({bool series = false}) => [
  for (final what in TitleDo.values)
    if (describe(what, on: what == TitleDo.myList, series: series) case final d)
      TitleAction(
        what: what,
        label: d.label,
        tip: d.tip,
        icon: d.icon,
        toggled: d.toggled,
        lit: what == TitleDo.myList,
        act: () {},
      ),
];

// The words over the hero, as the title page gives them.
Widget heroWords() => Column(
  key: const Key('words'),
  crossAxisAlignment: CrossAxisAlignment.start,
  mainAxisSize: MainAxisSize.min,
  children: [
    FilmTitle('Interstellar', most: heroTitleMost(12)),
    const SizedBox(height: 12),
    const Text('2014 · 2 h 49 min · ★ 8.5 · Adventure · Science fiction'),
    const SizedBox(height: 20),
    PlayButton(label: 'Resume at 9:41', onTap: () {}),
    const SizedBox(height: 20),
    TitleActionRow(key: const Key('actions'), actions: everyAction()),
  ],
);

void setScreen(WidgetTester tester, Size size, double dpr) {
  tester.view.physicalSize = size * dpr;
  tester.view.devicePixelRatio = dpr;
  addTearDown(tester.view.reset);
}

// The real faces, so the labels are their true widths.
Future<void> loadFonts() async {
  for (final (face, file) in [
    (Face.text, 'LibreFranklin'),
    (Face.display, 'BigShouldersDisplay'),
  ]) {
    final loader = FontLoader(face)
      ..addFont(
        Future.value(ByteData.sublistView(File('assets/fonts/$file.ttf').readAsBytesSync())),
      );
    await loader.load();
  }
}

void main() {
  setUpAll(loadFonts);
  tearDown(() {
    onTv = false;
    touchDevice.value = false;
  });

  group('poster captions', () {
    test('a director\'s surname, past suffixes and initials', () {
      expect(surnameOf('Christopher Nolan'), 'Nolan');
      expect(surnameOf('Martin Luther King, Jr.'), 'King');
      expect(surnameOf('Robert Downey Jr.'), 'Downey');
      expect(surnameOf('Davis Guggenheim Sr'), 'Guggenheim');
      expect(surnameOf('Louis Gossett III'), 'Gossett');
      expect(surnameOf('Henry Ford II'), 'Ford');
      expect(surnameOf('Sundar C'), 'Sundar');
      expect(surnameOf('Sundar C.'), 'Sundar');
      expect(surnameOf('Ashok D.'), 'Ashok');
      expect(surnameOf('Abrams J.J.'), 'Abrams');
      expect(surnameOf('J. J. Abrams'), 'Abrams');
      expect(surnameOf('S. S. Rajamouli'), 'Rajamouli');
      expect(surnameOf('Ang Lee'), 'Lee');
      expect(surnameOf('Vetrimaaran'), 'Vetrimaaran');
      expect(surnameOf('  Pedro   Almodóvar '), 'Almodóvar');
      // Nothing better to show: the last word.
      expect(surnameOf('C. D.'), 'D.');
      expect(surnameOf(''), '');
    });

    test('a card says "Surname, year", never a suffix or an initial', () {
      expect(film(1, director: const ['Robert Downey Jr.']).shortCredit, 'Downey, 2014');
      expect(film(2, director: const ['Sundar C']).shortCredit, 'Sundar, 2014');
      expect(film(3, director: const ['Ashok D.']).shortCredit, 'Ashok, 2014');
      expect(film(4, director: const []).shortCredit, '2014');
    });
  });

  group('the actions', () {
    ({
      bool out,
      bool series,
      bool noSource,
      bool trailer,
      bool canSave,
      bool saved,
      bool inList,
      bool watched,
      bool onHome,
      bool followed,
      bool notifies,
    })
    now({bool out = true, bool series = false, bool noSource = false, bool notifies = true}) => (
      out: out,
      series: series,
      noSource: noSource,
      trailer: true,
      canSave: true,
      saved: false,
      inList: true,
      watched: false,
      onHome: false,
      followed: false,
      notifies: notifies,
    );
    List<TitleDo> kinds(List<(TitleDo, bool)> l) => [for (final (k, _) in l) k];

    test('a film out: the same as the old "⋯" list, My list first', () {
      expect(kinds(titleDos(now())), [
        TitleDo.myList,
        TitleDo.download,
        TitleDo.trailer,
        TitleDo.watched,
        TitleDo.onHome,
      ]);
      expect(titleDos(now()).first, (TitleDo.myList, true));
    });

    test('a series is marked in its episodes, and is told of new ones', () {
      final l = kinds(titleDos(now(series: true)));
      expect(l, isNot(contains(TitleDo.watched)));
      expect(l, contains(TitleDo.notify));
    });

    test('a film not out yet: nothing to download or watch, and no Notify', () {
      final l = kinds(titleDos(now(out: false)));
      expect(l, isNot(contains(TitleDo.download)));
      expect(l, isNot(contains(TitleDo.watched)));
      expect(l, isNot(contains(TitleDo.notify)));
      expect(kinds(titleDos(now(out: false, series: true))), contains(TitleDo.notify));
    });

    test('no Notify where nothing notifies: a TV, a computer', () {
      expect(kinds(titleDos(now(series: true, notifies: false))), isNot(contains(TitleDo.notify)));
      expect(
        kinds(titleDos(now(out: false, series: true, notifies: false))),
        isNot(contains(TitleDo.notify)),
      );
    });

    testWidgets('Download turns while it looks for a copy, and a second press does nothing', (
      tester,
    ) async {
      setScreen(tester, const Size(1366, 768), 1);
      final looking = Completer<void>();
      var presses = 0;
      final d = describe(TitleDo.download, on: false);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TitleActionRow(
              actions: [
                TitleAction(
                  what: TitleDo.download,
                  label: d.label,
                  tip: d.tip,
                  icon: d.icon,
                  act: () {
                    presses++;
                    return looking.future;
                  },
                ),
              ],
            ),
          ),
        ),
      );
      await tester.tap(find.bySemanticsLabel('Download'));
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('Download'));
      await tester.pump();
      expect(presses, 1);
      looking.complete();
      await tester.pumpAndSettle();
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byIcon(Icons.download_outlined), findsOneWidget);
    });

    test('Download in Downloads says so, as the episode list and notes do', () {
      expect(describe(TitleDo.download, on: true).label, 'In Downloads');
    });

    test('no source: nothing to download', () {
      expect(kinds(titleDos(now(noSource: true))), isNot(contains(TitleDo.download)));
    });

    testWidgets('a screen reader hears each one\'s name and whether it\'s on', (tester) async {
      setScreen(tester, const Size(1366, 768), 1);
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: TitleActionRow(actions: everyAction())),
        ),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel('My list')),
        isSemantics(label: 'My list', isButton: true, hasToggledState: true, isToggled: true),
      );
      // On Home can't be turned off, only another title put there: a button saying what it does.
      expect(
        tester.getSemantics(find.bySemanticsLabel('Show on my Home')),
        isSemantics(label: 'Show on my Home', isButton: true, hasToggledState: false),
      );
      // A button says what it does.
      expect(find.bySemanticsLabel('Download'), findsOneWidget);
      expect(find.bySemanticsLabel('Watch trailer'), findsOneWidget);
      // The label under each isn't read twice.
      expect(find.bySemanticsLabel('Trailer'), findsNothing);
      handle.dispose();
    });

    testWidgets('44 across, 12 apart; on a computer a label shows with the focus', (tester) async {
      setScreen(tester, const Size(1366, 768), 1);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: TitleActionRow(actions: everyAction())),
        ),
      );
      final first = tester.getRect(find.bySemanticsLabel('My list'));
      final second = tester.getRect(find.bySemanticsLabel('Download'));
      expect(first.size, const Size(44, 44));
      expect(second.left - first.right, 12);
      expect(second.top, first.top, reason: 'one row');
      double shown(String label) => tester
          .widget<AnimatedOpacity>(
            find.ancestor(of: find.text(label), matching: find.byType(AnimatedOpacity)),
          )
          .opacity;
      expect(shown('Download'), 0);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(shown('Download'), 1);
      expect(shown('My list'), 0);
      expect(find.byType(Tooltip), findsNWidgets(TitleDo.values.length));
    });

    testWidgets('on a TV: 48 across, labels always, all on one row', (tester) async {
      onTv = true;
      setScreen(tester, const Size(960, 540), 2);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: titleWordsWidth(const Size(960, 540)),
              child: TitleActionRow(actions: everyAction()),
            ),
          ),
        ),
      );
      final rects = [
        for (final a in everyAction()) tester.getRect(find.bySemanticsLabel(a.spoken)),
      ];
      expect(rects.first.size, const Size(48, 48));
      expect(rects.map((r) => r.top).toSet(), hasLength(1));
      expect(find.byType(Tooltip), findsNothing);
      for (final a in everyAction()) {
        expect(find.text(a.label), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('on a phone: the most used, then "⋯" for the rest in a sheet', (tester) async {
      touchDevice.value = true;
      setScreen(tester, const Size(412, 915), 2.6);
      final all = everyAction();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: TitleActionRow(
                heading: 'Interstellar',
                actions: [
                  for (final a in all)
                    if (phoneRow.contains(a.what)) a,
                ],
                more: [
                  for (final a in all)
                    if (!phoneRow.contains(a.what)) a,
                ],
              ),
            ),
          ),
        ),
      );
      final row = [
        for (final l in ['My list', 'Download', 'Watch trailer', 'Show on my Home', 'More actions'])
          tester.getRect(find.bySemanticsLabel(l)),
      ];
      expect(row.map((r) => r.top).toSet(), hasLength(1), reason: 'one row');
      expect(find.text('Mark as watched'), findsNothing);
      await tester.tap(find.bySemanticsLabel('More actions'));
      await tester.pumpAndSettle();
      expect(find.text('Mark as watched'), findsOneWidget);
      expect(find.text('Notify me of new episodes'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('the hero, as Home\'s', () {
    const screens = [
      ('laptop', Size(1366, 768), 1.0, false, 134.0),
      ('desktop', Size(1920, 1080), 1.0, false, 88.0),
      ('TV', Size(960, 540), 2.0, true, 72.0),
    ];
    for (final (name, size, dpr, tv, header) in screens) {
      testWidgets('on a $name: from the window\'s top and edges, words in its left half', (
        tester,
      ) async {
        onTv = tv;
        setScreen(tester, size, dpr);
        final g = gutter(size.width);
        // As main.dart lays a page out: inside a TV's overscan margin, under the header.
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              backgroundColor: Tone.screen,
              body: Padding(
                padding: tv ? tvOverscan : EdgeInsets.zero,
                child: SingleChildScrollView(
                  clipBehavior: Clip.none,
                  child: Padding(
                    padding: EdgeInsets.only(top: header),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        TitleHero(
                          top: header,
                          picture: const ColoredBox(key: Key('picture'), color: Colors.white),
                          words: heroWords(),
                        ),
                        Padding(
                          padding: EdgeInsets.only(left: g),
                          child: const Text('The overview'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        final picture = tester.getRect(find.byKey(const Key('picture')));
        final words = tester.getRect(find.byKey(const Key('words')));
        final inset = tv ? tvOverscan : EdgeInsets.zero;
        // No frame: the screen's top and both edges, a TV's overscan margin too.
        expect(picture.top, moreOrLessEquals(0));
        expect(picture.left, moreOrLessEquals(0));
        expect(picture.width, moreOrLessEquals(size.width));
        expect(picture.height, greaterThanOrEqualTo(heroHeight(size) - 0.5));
        // In the middle of its left half, halfway down (heroWordsAt), never inside the margin.
        final across = size.width - inset.horizontal;
        expect(
          words.left,
          moreOrLessEquals(inset.left + g + (across - 2 * g - words.width) / 4, epsilon: 0.5),
        );
        expect(words.left, greaterThanOrEqualTo(inset.left + g - 0.5));
        expect(words.center.dx, lessThan(inset.left + across / 2));
        expect(tester.getTopLeft(find.text('The overview')).dx, moreOrLessEquals(inset.left + g));
        expect(words.top, greaterThan(header + inset.top));
        expect(words.bottom, lessThan(picture.bottom));
        expect(words.bottom, lessThanOrEqualTo(size.height - inset.bottom + 400));
        // The buttons on one row.
        final actions = [
          for (final a in everyAction()) tester.getRect(find.bySemanticsLabel(a.spoken)),
        ];
        expect(actions.map((r) => r.top).toSet(), hasLength(1));
        expect(actions.last.right, lessThanOrEqualTo(size.width - inset.right - g));
        expect(
          tester.getTopLeft(find.text('The overview')).dy,
          greaterThanOrEqualTo(picture.bottom),
        );
      });
    }

    testWidgets('no backdrop: the poster blurred under a darker shade, not an empty frame', (
      tester,
    ) async {
      setScreen(tester, const Size(1366, 768), 1);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: TitleHero(
                top: 0,
                picture: const BlurredPoster(child: ColoredBox(color: Colors.orange)),
                words: heroWords(),
              ),
            ),
          ),
        ),
      );
      final filter = tester.widget<ImageFiltered>(find.byType(ImageFiltered));
      expect(filter.imageFilter.toString(), contains('40'));
      expect(
        tester.getSize(find.byType(BlurredPoster)).height,
        greaterThanOrEqualTo(heroHeight(const Size(1366, 768)) - 0.5),
      );
      expect(BlurredPoster.shade.a, greaterThan(0));
    });

    testWidgets('a phone: the picture across the screen under its bar, the words below', (
      tester,
    ) async {
      touchDevice.value = true;
      const size = Size(412, 915);
      setScreen(tester, size, 2.6);
      const bar = 100.0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: PhoneTitleHero(
                barSpace: bar,
                picture: const ColoredBox(key: Key('picture'), color: Colors.white),
                words: heroWords(),
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      final picture = tester.getRect(find.byKey(const Key('picture')));
      final words = tester.getRect(find.byKey(const Key('words')));
      expect(picture.top, bar);
      expect(picture.left, 0);
      expect(picture.width, size.width);
      expect(picture.height, moreOrLessEquals(size.width * 9 / 16));
      expect(words.top, greaterThanOrEqualTo(picture.bottom));
      expect(words.left, gutter(size.width));
      expect(words.right, lessThanOrEqualTo(size.width - gutter(size.width) + 0.5));
    });

    test('a phone on its side keeps the picture to 0.6 of the height', () {
      expect(phonePictureHeight(const Size(915, 412)), moreOrLessEquals(412 * 0.6));
      expect(phonePictureHeight(const Size(412, 915)), moreOrLessEquals(412 * 9 / 16));
    });
  });

  group('below the hero', () {
    for (final (size, dpr) in [(const Size(1366, 768), 1.0), (const Size(1920, 1080), 1.0)]) {
      testWidgets('at ${size.width}: the overview at most 720 wide, the facts beside it', (
        tester,
      ) async {
        setScreen(tester, size, dpr);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: TitleBody(
                  overview: 'A long overview ' * 40,
                  tagline: 'Mankind was born on Earth.',
                  phone: false,
                  facts: const [
                    ('Directed by', Text('Christopher Nolan')),
                    ('Genre', Text('Adventure')),
                  ],
                ),
              ),
            ),
          ),
        );
        final overview = tester.getRect(find.byKey(const Key('title-overview')));
        final facts = tester.getRect(find.byKey(const Key('title-facts')));
        expect(overview.width, lessThanOrEqualTo(720));
        expect(facts.left, greaterThan(overview.right));
        expect(facts.top, overview.top);
        // No line drawn across the page above them.
        expect(
          find.byWidgetPredicate(
            (w) =>
                w is Container &&
                w.decoration is BoxDecoration &&
                (w.decoration! as BoxDecoration).border != null,
          ),
          findsNothing,
        );
      });
    }
  });

  group('episodes', () {
    final seasons = [
      for (final n in [1, 2])
        data.Season(n, [
          for (var e = 1; e <= 3; e++) data.Episode(e, 'Episode name $n.$e', 2019, 42, null),
        ]),
    ];
    for (final (size, dpr, tv) in [
      (const Size(1366, 768), 1.0, false),
      (const Size(1920, 1080), 1.0, false),
      (const Size(960, 540), 2.0, true),
    ]) {
      testWidgets('at ${size.width}: the season beside the heading, name and length together', (
        tester,
      ) async {
        onTv = tv;
        setScreen(tester, size, dpr);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: gutter(size.width)),
                  child: Episodes(seasons: seasons, onPlay: (_, _) {}),
                ),
              ),
            ),
          ),
        );
        expect(tester.takeException(), isNull);
        final heading = tester.getRect(find.text('Episodes'));
        final choice = tester.getRect(find.byKey(const Key('season-choice')));
        expect(choice.height, controlHeight);
        expect(choice.left, greaterThan(heading.right));
        expect((choice.center.dy - heading.center.dy).abs(), lessThan(2));
        final name = tester.getRect(find.text('Episode name 1.1'));
        final when = tester.getRect(find.text('2019, 42 min').first);
        expect(when.left, name.left);
        expect(when.top - name.bottom, lessThan(8));
      });
    }
  });

  group('More from, past seven', () {
    testWidgets('every card can be reached with the keys on a wide window', (tester) async {
      setScreen(tester, const Size(1920, 1080), 1);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: SevenAcross(
                title: 'More from Christopher Nolan',
                movies: [for (var i = 0; i < 12; i++) film(i)],
                onOpen: (_) {},
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      // Seven across fill the row, as CardShelf's.
      final g = gutter(1920);
      final w = (1920 - 2 * g - 6 * Space.s5) / 7;
      expect(tester.getSize(find.byType(PosterCard).first).width, moreOrLessEquals(w));
      expect(tester.getRect(find.text('Film 11').last).left, greaterThan(1920));
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      for (var i = 0; i < 11; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
      }
      final last = tester.getRect(find.text('Film 11').last);
      expect(last.left, greaterThanOrEqualTo(0));
      expect(last.right, lessThanOrEqualTo(1920));
      // And a mouse has the arrows.
      expect(find.bySemanticsLabel('Back along the row'), findsOneWidget);
    });
  });

  group('the People box', () {
    testWidgets('draws in the filter panel, which has no Material of its own', (tester) async {
      await tester.pumpWidget(
        WidgetsApp(
          color: Tone.screen,
          localizationsDelegates: const [
            DefaultMaterialLocalizations.delegate,
            DefaultWidgetsLocalizations.delegate,
          ],
          builder: (_, _) => Center(
            child: SizedBox(
              width: 300,
              child: PeopleBox(chosen: const [], any: false, onChange: (_, _) {}),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.byType(TextField), findsOneWidget);
    });
  });

  group('a person\'s page', () {
    // The heading and the toolbar as the page has them: a round Play beside the name, then one
    // row of roles | kinds, and Sort.
    Future<void> person(
      WidgetTester tester, {
      List<String> roles = const ['director', 'writer', 'cast'],
      bool both = true,
      String name = 'Yash',
      ValueChanged<String>? onType,
    }) async {
      var type = '';
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            backgroundColor: Tone.screen,
            body: StatefulBuilder(
              builder: (_, set) => ListView(
                children: [
                  PageHeading(
                    title: name,
                    phoneTitle: true,
                    bottom: Space.s6,
                    intro: const Intro('16 titles · 0 watched'),
                    beside: RoundPlay(label: 'Play SI Yugandhar', onTap: () {}),
                  ),
                  PersonToolbar(
                    roles: roles,
                    role: '',
                    onRole: (_) {},
                    both: both,
                    type: type,
                    onType: (t) => set(() {
                      type = t;
                      onType?.call(t);
                    }),
                    sort: 'newest',
                    onSort: (_) {},
                    view: ViewSwitch(compact: true, choice: ViewChoice()),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    String? focused() {
      final at = FocusManager.instance.primaryFocus?.context;
      return at?.findAncestorWidgetOfExactType<Tap>()?.label ??
          at?.findAncestorWidgetOfExactType<Dropdown>()?.label;
    }

    const chipLabels = ['All roles', 'Director', 'Writer', 'Cast', 'All', 'Movies', 'Series'];
    for (final (name, size, dpr, scale, tv) in [
      ('phone 360', const Size(360, 780), 3.0, 1.0, false),
      ('phone 360, text 1.6', const Size(360, 780), 3.0, 1.6, false),
      ('phone 412', const Size(412, 915), 2.6, 1.0, false),
      ('laptop 1366', const Size(1366, 768), 1.0, 1.0, false),
      ('desktop 1920', const Size(1920, 1080), 1.0, 1.0, false),
      ('wide 2560', const Size(2560, 1440), 1.0, 1.0, false),
      ('TV', const Size(960, 540), 2.0, 1.0, true),
    ]) {
      testWidgets('one calm toolbar row under the heading: $name', (tester) async {
        setScreen(tester, size, dpr);
        onTv = tv;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final semantics = tester.ensureSemantics();
        await person(tester, name: scale > 1 ? 'Apichatpong Weerasethakul' : 'Yash');
        expect(tester.takeException(), isNull);
        final phone = phoneLayout(size);
        final g = gutter(size.width);

        // Play is a round button beside the name, the count under it.
        final play = tester.getRect(find.byType(RoundPlay));
        expect(play.width, moreOrLessEquals(controlHeight));
        expect(play.height, moreOrLessEquals(controlHeight));
        final title = tester.getRect(find.text(scale > 1 ? 'Apichatpong Weerasethakul' : 'Yash'));
        expect(play.left, greaterThan(title.right));
        expect(play.center.dy, moreOrLessEquals(title.center.dy, epsilon: 1));
        expect(
          tester.getRect(find.textContaining('16 titles · 0 watched')).top,
          greaterThan(title.bottom),
        );
        expect(find.bySemanticsLabel('Play SI Yugandhar'), findsOneWidget);
        // Named when pointed at on a computer; a TV has nothing that hovers.
        expect(find.byType(Tooltip), tv ? findsNothing : findsOneWidget);
        expect(find.text('Play SI Yugandhar'), findsNothing);

        // Every chip and Sort on one row, all one height, under the heading.
        final sort = tester.getRect(find.byType(Dropdown));
        expect(sort.height, moreOrLessEquals(controlHeight));
        expect(
          sort.top,
          greaterThan(tester.getRect(find.textContaining('16 titles · 0 watched')).bottom),
        );
        for (final c in find.byType(ListChip).evaluate()) {
          final r = tester.getRect(find.byWidget(c.widget));
          expect(r.height, moreOrLessEquals(controlHeight), reason: (c.widget as ListChip).label);
          expect(r.top, moreOrLessEquals(sort.top), reason: (c.widget as ListChip).label);
        }
        expect(find.byType(ChipDivider), findsOneWidget);
        expect(find.text('Both'), findsNothing);
        // Sort, then List or Posters at the right, on the page's margin, on the same row.
        final view = tester.getRect(find.byType(ViewSwitch));
        expect(view.right, moreOrLessEquals(size.width - g));
        expect(view.center.dy, moreOrLessEquals(sort.center.dy, epsilon: 1));
        expect(sort.right, lessThan(view.left));
        final scroll = tester.state<ScrollableState>(
          find.descendant(of: find.byType(ChipRow), matching: find.byType(Scrollable)),
        );
        final first = tester.getRect(find.text('All roles'));
        if (phone) {
          // An icon that opens the sheet, and the chips scroll with the margin inside the row.
          expect(sort.width, moreOrLessEquals(controlHeight));
          expect(find.text('Newest first'), findsNothing);
          expect(find.bySemanticsLabel('Sort by, Newest first'), findsOneWidget);
          expect(scroll.position.maxScrollExtent, greaterThan(0));
          expect(first.left, greaterThan(g));
          expect(first.left, lessThan(g + Space.s5));
          scroll.position.jumpTo(scroll.position.maxScrollExtent);
          await tester.pumpAndSettle();
          final last = tester.getRect(find.text('Series'));
          expect(last.right, lessThan(sort.left));
          await tester.tap(find.byType(Dropdown));
          await tester.pumpAndSettle();
          expect(find.text('Highest rated'), findsOneWidget, reason: 'the sheet');
          await tester.tapAt(const Offset(10, 10));
          await tester.pumpAndSettle();
          // Back to the start, as the page opens.
          scroll.position.jumpTo(0);
          await tester.pumpAndSettle();
        } else {
          // Everything fits on a computer's row; a TV's 960 scrolls its chips, Sort kept whole.
          expect(find.text('Newest first'), findsOneWidget);
          if (!tv) expect(scroll.position.maxScrollExtent, 0);
          scroll.position.jumpTo(scroll.position.maxScrollExtent);
          await tester.pumpAndSettle();
          expect(tester.getRect(find.text('Series')).right, lessThan(sort.left));
          scroll.position.jumpTo(0);
          await tester.pumpAndSettle();
        }
        expect(tester.takeException(), isNull);

        // Focus goes Play, then along the row to Sort.
        FocusManager.instance.primaryFocus?.unfocus();
        final order = <String?>[];
        for (var i = 0; i < 12; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pumpAndSettle();
          final now = focused();
          if (order.isNotEmpty && now == order.first) break;
          if (order.isEmpty || order.last != now) order.add(now);
        }
        expect(order.take(chipLabels.length + 4).toList(), [
          'Play SI Yugandhar',
          ...chipLabels,
          phone ? 'Sort by, Newest first' : 'Sort by',
          'List',
          'Posters, chosen',
        ]);
        // A remote along the row: each chip whole on screen as it's reached, then Sort.
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        for (var i = 0; i < 20 && focused() != 'All roles'; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pumpAndSettle();
        }
        expect(focused(), 'All roles');
        for (final label in [...chipLabels.skip(1), 'Sort by']) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
          await tester.pumpAndSettle();
          expect(focused(), startsWith(label));
          if (label != 'Sort by') {
            final r = tester.getRect(find.text(label));
            expect(r.left, greaterThanOrEqualTo(0), reason: label);
            expect(r.right, lessThanOrEqualTo(sort.left), reason: label);
          }
        }
        expect(tester.takeException(), isNull);
        semantics.dispose();
      });
    }

    testWidgets('only the choices there are: no roles for one, no kinds for one kind', (
      tester,
    ) async {
      setScreen(tester, const Size(412, 915), 2.6);
      await person(tester, roles: const ['cast']);
      expect(find.text('All roles'), findsNothing);
      expect(find.text('Cast'), findsNothing);
      expect(find.byType(ChipDivider), findsNothing);
      expect(find.text('Movies'), findsOneWidget);

      await person(tester, roles: const ['director', 'writer'], both: false);
      expect(find.text('All roles'), findsOneWidget);
      expect(find.text('Movies'), findsNothing);
      expect(find.byType(ChipDivider), findsNothing);

      // Nothing to choose but the order: Sort alone at the right.
      await person(tester, roles: const ['cast'], both: false);
      expect(find.byType(ListChip), findsNothing);
      expect(tester.getRect(find.byType(ViewSwitch)).right, moreOrLessEquals(412 - gutter(412)));
      expect(tester.getRect(find.byType(Dropdown)).right, lessThan(412 - gutter(412) - 60));
      expect(tester.takeException(), isNull);
    });

    for (final (name, size, dpr, scale, tv) in [
      ('phone 360', const Size(360, 780), 3.0, 1.0, false),
      ('phone 360, text 1.6', const Size(360, 780), 3.0, 1.6, false),
      ('TV', const Size(960, 540), 2.0, 1.0, true),
    ]) {
      testWidgets('long cast credits wrap inside their column: $name', (tester) async {
        setScreen(tester, size, dpr);
        onTv = tv;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        Credit credit(int i, String name, String part) =>
            Credit(fold: 'p$i', name: name, role: 'cast', ord: i, slug: 'dark', part: part);
        final credits = [
          credit(0, 'Andreas Pietschmann', 'The Stranger / Jonas Kahnwald (adult)'),
          credit(1, 'Daan Lennard Liebrenz', 'Mikkel Nielsen / Michael Kahnwald (young)'),
          credit(2, 'Ryan Polly', 'Matt Black'),
          credit(3, 'Dietrich Hollinderbäumer', 'Adam'),
        ];
        final phone = phoneLayout(size);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              backgroundColor: Tone.screen,
              body: SingleChildScrollView(
                padding: EdgeInsets.symmetric(horizontal: gutter(size.width)),
                child: labelled(
                  phone: phone,
                  labelWidth: 136,
                  label: const Text('Starring'),
                  value: creditLinks(credits),
                ),
              ),
            ),
          ),
        );
        expect(tester.takeException(), isNull);
        final right = size.width - gutter(size.width);
        for (final e in find.byType(PersonLink).evaluate()) {
          final r = tester.getRect(find.byWidget(e.widget));
          expect(r.right, lessThanOrEqualTo(right + 0.5), reason: (e.widget as PersonLink).name);
        }
        // Each name, its part and its comma one run of text.
        expect(find.textContaining('Ryan Polly'), findsOneWidget);
        expect(find.text(', '), findsNothing);
      });
    }

    for (final (name, size, dpr) in [
      ('phone 360', const Size(360, 780), 3.0),
      ('laptop 1366', const Size(1366, 768), 1.0),
    ]) {
      testWidgets('search\'s people on one sideways line, titles in sight under it: $name', (
        tester,
      ) async {
        setScreen(tester, size, dpr);
        final hits = [
          for (var i = 0; i < 7; i++) (fold: 'p$i', name: 'Person Number $i', titles: 3 + i),
        ];
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              backgroundColor: Tone.screen,
              body: RouterScope(
                router: AppRouter(),
                child: ListView(
                  children: [
                    PeopleRow(words: 'person', router: AppRouter(), found: hits),
                    const Text('The titles'),
                  ],
                ),
              ),
            ),
          ),
        );
        expect(tester.takeException(), isNull);
        final tops = {
          for (final e in find.byType(PersonButton).evaluate())
            tester.getRect(find.byWidget(e.widget)).top,
        };
        expect(tops, hasLength(1), reason: 'one line');
        final first = tester.getRect(find.byType(PersonButton).first);
        expect(first.left, moreOrLessEquals(gutter(size.width)));
        expect(find.byType(ChipRow), findsOneWidget);
        // The rest scroll into view; the titles start right under the line.
        expect(tester.getRect(find.text('The titles')).top - first.bottom, lessThan(Space.s8 + 4));
      });
    }

    testWidgets('a kind chip narrows to it', (tester) async {
      setScreen(tester, const Size(1366, 768), 1);
      String? chosen;
      await person(tester, onType: (t) => chosen = t);
      await tester.tap(find.text('Series'));
      await tester.pump();
      expect(chosen, 'series');
      final lit = tester.widget<ListChip>(find.widgetWithText(ListChip, 'Series'));
      expect(lit.on, isTrue);
      expect(tester.widget<ListChip>(find.widgetWithText(ListChip, 'All')).on, isFalse);
    });
  });
}
