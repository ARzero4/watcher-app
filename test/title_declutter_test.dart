// The title page and player options with less on them (the declutter of 11 Dec): where a film was
// left beside Resume (under it on a phone), the episodes' heading on one row with a square to
// save the season, More info at the foot of the facts, no fact said twice, and the connection's
// speed in the Quality page's body.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watcher/data/catalogue.dart' as data;
import 'package:watcher/design/tap.dart';
import 'package:watcher/design/tokens.dart';
import 'package:watcher/home/widgets.dart' show PlayButton;
import 'package:watcher/player/player_menu.dart' show connectionMbps;
import 'package:watcher/title/episodes.dart';
import 'package:watcher/title/title_page.dart' show PlayWithPlace, TitleBody, titleFacts;

// The screens the declutter was checked at: (size, pixel ratio, text size, phone, TV).
const screens = [
  (Size(360, 780), 3.0, 1.0, true, false),
  (Size(360, 780), 3.0, 1.3, true, false),
  (Size(412, 915), 2.6, 1.0, true, false),
  (Size(1366, 768), 1.0, 1.0, false, false),
  (Size(1920, 1080), 1.0, 1.0, false, false),
  (Size(960, 540), 2.0, 1.0, false, true),
];

String named((Size, double, double, bool, bool) s) =>
    '${s.$1.width.round()}${s.$3 == 1 ? '' : ' at text ${s.$3}'}${s.$5 ? ' TV' : ''}';

void setScreen(WidgetTester tester, (Size, double, double, bool, bool) s) {
  final (size, dpr, text, phone, tv) = s;
  tester.view.physicalSize = size * dpr;
  tester.view.devicePixelRatio = dpr;
  tester.platformDispatcher.textScaleFactorTestValue = text;
  onTv = tv;
  handheld = phone;
  bigTargets = phone;
  addTearDown(() {
    tester.view.reset();
    tester.platformDispatcher.clearTextScaleFactorTestValue();
    onTv = false;
    handheld = false;
    bigTargets = false;
  });
}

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

Widget page(double width, Widget child) => MaterialApp(
  home: Scaffold(
    body: SingleChildScrollView(
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: gutter(width)),
        child: child,
      ),
    ),
  ),
);

data.Title title({
  String type = 'movie',
  int? episodes,
  int? seasons,
  List<String> genres = const ['action', 'drama'],
}) => data.Title(
  slug: 'a-title',
  title: 'A Title',
  year: 2014,
  type: type,
  genres: genres,
  runtime: 169,
  episodes: episodes,
  seasons: seasons,
  director: const ['Someone'],
  cast: const ['Someone Else'],
  poster: null,
  countries: const ['US'],
  language: 'en',
);

void main() {
  setUpAll(loadFonts);

  group('where it was left, with Resume', () {
    for (final s in screens) {
      testWidgets('${named(s)}: ${s.$4 ? 'under' : 'beside'} it, on one line', (tester) async {
        setScreen(tester, s);
        var over = false;
        await tester.pumpWidget(
          page(
            s.$1.width,
            PlayWithPlace(
              play: PlayButton(key: const Key('play'), label: 'Resume at 9:41', onTap: () {}),
              time: 581,
              duration: 10144,
              phone: s.$4,
              onStartOver: () => over = true,
            ),
          ),
        );
        expect(tester.takeException(), isNull);
        expect(find.text('9:41 of 2:49:04 · '), findsOneWidget);
        final play = tester.getRect(find.byKey(const Key('play')));
        final time = tester.getRect(find.text('9:41 of 2:49:04 · '));
        final again = tester.getRect(find.text('Start over'));
        // "Start over" stays on the same line as the time.
        expect((again.center.dy - time.center.dy).abs(), lessThan(2));
        if (s.$4) {
          expect(time.top, greaterThanOrEqualTo(play.bottom));
          expect(time.top - play.bottom, lessThan(24));
          expect(time.left, play.left);
        } else {
          expect(time.left, greaterThan(play.right));
          expect((time.center.dy - play.center.dy).abs(), lessThan(2));
        }
        await tester.tap(find.text('Start over'));
        expect(over, isTrue);
      });
    }
  });

  group('the episodes heading', () {
    final seasons = [
      for (final n in [1, 2, 15])
        data.Season(n, [
          for (var e = 1; e <= 20; e++) data.Episode(e, 'Episode name $n.$e', 2019, 42, null),
        ]),
    ];
    for (final s in screens) {
      testWidgets('${named(s)}: Episodes, the season and a square to save it, one row', (
        tester,
      ) async {
        setScreen(tester, s);
        final reader = tester.ensureSemantics();
        await tester.pumpWidget(
          page(
            s.$1.width,
            Episodes(
              seasons: seasons,
              watching: 15,
              onPlay: (_, _) {},
              onSaveSeason: (_) async => '',
            ),
          ),
        );
        expect(tester.takeException(), isNull);
        final heading = tester.getRect(find.text('Episodes'));
        final choice = tester.getRect(find.byKey(const Key('season-choice')));
        final save = tester.getRect(find.byKey(const ValueKey('save-season-15')));
        final row = tester.getRect(find.byKey(const Key('episodes-head')));
        // Nothing drops to a row of its own.
        expect(row.height, lessThanOrEqualTo(controlHeight + 8));
        for (final r in [choice, save]) {
          expect((r.center.dy - heading.center.dy).abs(), lessThan(4));
        }
        expect(choice.left, greaterThan(heading.right));
        expect(save.left, greaterThan(choice.right));
        expect(save.right, lessThanOrEqualTo(row.right + 0.5));
        // The season's name shows whole, and the square says what it saves when pointed at.
        expect(find.text('Season 15'), findsOneWidget);
        expect(tester.getSize(find.text('Season 15')).width, lessThan(choice.width - 24));
        expect(save.width, moreOrLessEquals(save.height));
        expect(find.text('Download season'), findsNothing);
        expect(
          find.byWidgetPredicate((w) => w is Tooltip && w.message == 'Download season 15'),
          findsOneWidget,
        );
        expect(find.bySemanticsLabel('Download season 15'), findsOneWidget);
        reader.dispose();
      });
    }
  });

  group('the episodes heading with one season', () {
    final one = [
      data.Season(1, [
        for (var e = 1; e <= 120; e++) data.Episode(e, 'Episode name 1.$e', 2019, 42, null),
      ]),
    ];
    for (final text in [1.4, 1.6, 2.0]) {
      testWidgets('360 at text $text: the count cut short, never over the edge', (tester) async {
        setScreen(tester, (const Size(360, 780), 3.0, text, true, false));
        await tester.pumpWidget(
          page(
            360,
            Episodes(
              seasons: one,
              onPlay: (_, _) {},
              onSave: (_, _) async => '',
              onSaveSeason: (_) async => '',
            ),
          ),
        );
        expect(tester.takeException(), isNull);
        final row = tester.getRect(find.byKey(const Key('episodes-head')));
        expect(row.right, lessThanOrEqualTo(360 - gutter(360) + 0.5));
      });
    }

    testWidgets('an episode\'s Download says which episode, read out and when pointed at', (
      tester,
    ) async {
      setScreen(tester, screens[3]);
      final reader = tester.ensureSemantics();
      await tester.pumpWidget(
        page(1366, Episodes(seasons: one, onPlay: (_, _) {}, onSave: (_, _) async => '')),
      );
      expect(find.bySemanticsLabel('Download, Episode name 1.1'), findsOneWidget);
      expect(
        find.byWidgetPredicate((w) => w is Tooltip && w.message == 'Download, Episode name 1.1'),
        findsOneWidget,
      );
      reader.dispose();
    });
  });

  group('More info', () {
    for (final s in screens) {
      testWidgets('${named(s)}: at the foot of the facts', (tester) async {
        setScreen(tester, s);
        await tester.pumpWidget(
          page(
            s.$1.width,
            TitleBody(
              overview: 'A long overview ' * 40,
              tagline: 'Mankind was born on Earth.',
              phone: s.$4,
              facts: const [
                ('Directed by', Text('Christopher Nolan')),
                ('Language', Text('English')),
              ],
              more: const Text('More info', key: Key('more')),
            ),
          ),
        );
        expect(tester.takeException(), isNull);
        final facts = tester.getRect(find.byKey(const Key('title-facts')));
        final more = tester.getRect(find.byKey(const Key('more')));
        expect(more.left, facts.left);
        expect(more.top, greaterThanOrEqualTo(facts.bottom));
        expect(more.top - facts.bottom, lessThan(4));
      });
    }
  });

  group('facts said once', () {
    String terms(data.Title m) => titleFacts(m, linked: false).map((f) => f.$1).join(', ');

    test('a film\'s year, length, genres and score are the hero\'s alone', () {
      expect(terms(title()), 'Directed by, Starring, Country, Language');
    });

    test('more genres than the hero shows are all listed', () {
      expect(terms(title(genres: ['action', 'drama', 'comedy', 'crime'])), contains('Genre'));
    });

    test('a series keeps its episodes and an episode\'s length; its seasons are the hero\'s', () {
      final t = terms(title(type: 'tv', episodes: 327, seasons: 15));
      expect(t, contains('Episodes'));
      expect(t, contains('Running time'));
      expect(t, isNot(contains('Seasons')));
      expect(t, isNot(contains('Year')));
    });
  });

  test('the Quality page says the connection\'s speed in megabits', () {
    expect(connectionMbps(105e6 / 8), '105');
    expect(connectionMbps(8.5e6 / 8), '8.5');
  });
}
