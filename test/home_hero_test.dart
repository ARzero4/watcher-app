// Home's hero on a computer and a TV: the picture across the window from its very top, behind the
// header, the words over its lower left on the shelves' edge; and its words, and those over the
// poster's glow, readable over any picture: white, pale or garish. And what it shows: one film
// (Interstellar until another is chosen), a new pick each day, or a random title each visit.
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Title;
import 'package:watcher/data/catalogue.dart' show Title;
import 'package:watcher/data/store.dart';
import 'package:watcher/data/ui_memory.dart';
import 'package:watcher/design/tap.dart';
import 'package:watcher/design/tokens.dart';
import 'package:watcher/home/conveyor.dart' show shelfMargin;
import 'package:watcher/home/home_page.dart';
import 'package:watcher/home/widgets.dart';
import 'package:watcher/main.dart' show tvOverscan;

const pictures = {
  'white': Color(0xFFFFFFFF),
  'pale cream': Color(0xFFF5E6C8),
  'pale sky': Color(0xFFDDEEFF),
  'yellow': Color(0xFFFFFF00),
  'magenta': Color(0xFFFF00FF),
  'green': Color(0xFF00FF00),
  'cyan': Color(0xFF00FFFF),
  'red': Color(0xFFFF0000),
  'orange': Color(0xFFFF8800),
};

Title _t(String slug, {int year = 2001, bool backdrop = true, String? folder}) => Title(
  slug: folder ?? slug,
  title: slug,
  year: year,
  type: 'movie',
  genres: const [],
  runtime: 100,
  episodes: null,
  director: const [],
  cast: const [],
  poster: 'p',
  backdrop: backdrop ? 'b' : null,
);

void main() {
  tearDown(() => onTv = false);

  group('what the top of Home shows', () {
    late Directory folder;
    setUp(() => folder = Directory.systemTemp.createTempSync('watcher-hero-'));
    tearDown(() => folder.deleteSync(recursive: true));

    test('One film by default, Interstellar until another is chosen; older choices kept', () {
      final memory = UiMemory(File('${folder.path}/ui.json'));
      expect(heroChoiceIn(memory), HeroChoice.film);
      expect(heroChoiceIn(null), HeroChoice.film);
      expect(heroChoiceNames.values, ['One film', 'A new pick each day', 'Random']);
      expect(featuredSlug, 'interstellar-2014');
      expect(Store(File('${folder.path}/w.json')).homeFilm, isNull);
      for (final (saved, choice) in [
        ('favourites', HeroChoice.film),
        ('pick', HeroChoice.pick),
        ('fresh', HeroChoice.random),
        ('random', HeroChoice.random),
        ('film', HeroChoice.film),
      ]) {
        memory.set('hero', saved);
        expect(heroChoiceIn(memory), choice, reason: saved);
      }
      // One film has no list of its own: the film follows.
      final store = Store(File('${folder.path}/w.json'));
      expect(heroCandidates(HeroChoice.film, store: store, day: 3, like: [_t('a')]), isEmpty);
    });

    test('a new pick each day: from For you, leaving out what\'s been watched', () {
      final store = Store(File('${folder.path}/w.json'))..setWatched('b', true);
      final like = [_t('a'), _t('b'), _t('c'), _t('d')];
      List<String> on(int day) =>
          heroCandidates(HeroChoice.pick, store: store, day: day, like: like);
      expect(on(0), ['a', 'c', 'd']);
      expect(on(1), ['c', 'd', 'a']);
      expect(on(2).first, 'd');
      // The same all day.
      expect(on(1), on(1));
      expect(heroCandidates(HeroChoice.pick, store: store, day: 0), isEmpty);
    });

    test('random: a title that\'s out, with a picture, not turned down; differs by visit', () {
      final store = Store(File('${folder.path}/w.json'))..setRating('down', -1);
      final rows = [
        for (var i = 0; i < 40; i++) _t('t$i'),
        _t('later', year: DateTime.now().year + 2),
        _t('bare', backdrop: false),
        _t('down'),
        _t('x', folder: 'franchise:x'),
      ];
      final seen = <String>{};
      for (var visit = 0; visit < 6; visit++) {
        final got = heroCandidates(
          HeroChoice.random,
          store: store,
          day: 0,
          rows: rows,
          random: Random(visit),
        );
        expect(got, hasLength(8));
        expect(got.toSet(), hasLength(8));
        for (final slug in got) {
          expect(slug, startsWith('t'), reason: 'only titles out, with a picture, wanted');
        }
        seen.add(got.first);
      }
      expect(seen.length, greaterThan(1), reason: 'a new one each visit');
      expect(heroCandidates(HeroChoice.random, store: store, day: 0), isEmpty);
    });

    // The whole catalogue's rows carry neither a backdrop nor the day a title comes out: each
    // candidate is read whole (catalogue.title) to be sure, as the app does.
    test('random from library rows: each read whole for its picture and its release day', () {
      final store = Store(File('${folder.path}/w.json'));
      final now = DateTime(2026, 6, 15);
      // As Catalogue.readAll gives them: no backdrop at all.
      final rows = [
        for (var i = 0; i < 20; i++) _t('t$i', year: 2026, backdrop: false),
        for (var i = 0; i < 20; i++) _t('bare$i', backdrop: false),
        _t('soon', year: 2026, backdrop: false),
      ];
      final read = <String>[];
      Title? whole(String slug) {
        read.add(slug);
        final out = slug.startsWith('t') ? '2026-03-01' : '2026-11-20';
        return Title(
          slug: slug,
          title: slug,
          year: 2026,
          type: 'movie',
          genres: const [],
          runtime: 100,
          episodes: null,
          director: const [],
          cast: const [],
          poster: 'p',
          backdrop: slug.startsWith('bare') ? null : 'b',
          // Due later this year: not out, though its year is this one.
          record: {'released': slug == 'soon' ? '2026-11-20' : out},
        );
      }

      // Without reading them whole, none would do: rows have no backdrop.
      expect(
        heroCandidates(HeroChoice.random, store: store, day: 0, rows: rows, now: now),
        isEmpty,
      );
      final got = heroCandidates(
        HeroChoice.random,
        store: store,
        day: 0,
        rows: rows,
        whole: whole,
        random: Random(3),
        now: now,
      );
      expect(got, hasLength(8));
      for (final slug in got) {
        expect(slug, matches(RegExp(r'^t\d+$')), reason: 'out, with a picture');
      }
      // A few dozen read at most, however large the catalogue.
      expect(read.length, lessThanOrEqualTo(48));
    });
  });

  test('on a TV the facts have room for one line: 56% of the screen', () async {
    final loader = FontLoader(Face.text)
      ..addFont(
        Future.value(
          ByteData.sublistView(File('assets/fonts/LibreFranklin.ttf').readAsBytesSync()),
        ),
      );
    await loader.load();
    onTv = true;
    expect(heroTextWidth(960), closeTo(960 * 0.56, 0.01));
    final p = TextPainter(
      text: TextSpan(
        text: '1995 · 1 h 21 min · ★ 8.0 · Adventure · Animation · Comedy',
        style: textStyle(color: heroFactsColor, height: 1.35),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: heroTextWidth(960));
    expect(p.computeLineMetrics(), hasLength(1));
    p.dispose();
  });

  group('readable over any picture', () {
    test('the hero\'s words on their shade: at least 4.5 to 1', () {
      for (final MapEntry(key: name, value: picture) in pictures.entries) {
        final behind = heroBehindText(picture);
        for (final (what, colour) in [('title', Tone.print), ('facts', heroFactsColor)]) {
          expect(
            contrastRatio(colour, behind),
            greaterThanOrEqualTo(4.5),
            reason: '$what over $name',
          );
        }
      }
    });

    test('the shade is at least as dark as that all the way under the words', () {
      for (final width in [1280.0, 1366.0, 1920.0, 2560.0, 960.0]) {
        final share = (shelfMargin(width, bleed: true) + heroTextWidth(width)) / width;
        final shade = heroShade(share);
        expect(shade.stops![1], closeTo(share, 1e-9));
        // From the left edge to where the words end it only lightens to its least.
        for (final c in shade.colors.take(2)) {
          expect(c.a, greaterThanOrEqualTo(heroShadeUnderText - 1e-6));
        }
        expect(shade.colors[1].a, closeTo(heroShadeUnderText, 0.01));
      }
    });

    test('the glow behind a phone\'s words never gets bright enough to lose them', () {
      // A white poster, the brightest any can be.
      expect(contrastRatio(Tone.silver, spillBrightest), greaterThanOrEqualTo(4.5));
      expect(contrastRatio(Tone.print, spillBrightest), greaterThanOrEqualTo(4.5));
    });

    test('the words\' colours are Watcher\'s own', () {
      expect(heroFactsColor, isNot(Tone.silver));
      expect(Tone.print.computeLuminance(), greaterThan(0.7));
    });
  });

  testWidgets('a title page’s hero: no tap on its picture, its own words’ width and reach', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1366, 768);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.all(30),
              child: HeroBand(
                top: 0,
                wordsWidth: 300,
                bleed: const EdgeInsets.all(30),
                picture: const ColoredBox(key: Key('picture'), color: Colors.white),
                words: const SizedBox(key: Key('words'), height: 40, width: double.infinity),
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.byType(Tap), findsNothing);
    expect(tester.getSize(find.byKey(const Key('words'))).width, 300);
    final picture = tester.getRect(find.byKey(const Key('picture')));
    expect(picture.left, moreOrLessEquals(0));
    expect(picture.top, moreOrLessEquals(0));
    // From the screen's left edge to its right, past the page's margin.
    expect(picture.width, moreOrLessEquals(1366));
  });

  const screens = [
    ('laptop', Size(1366, 768), 1.0, false, 134.0),
    ('desktop', Size(1920, 1080), 1.0, false, 88.0),
    ('TV', Size(960, 540), 2.0, true, 72.0),
  ];
  for (final (name, size, dpr, tv, header) in screens) {
    for (final text in [1.0, 1.3]) {
      testWidgets('on a $name at text $text: across the window, words in its left half', (
        tester,
      ) async {
        onTv = tv;
        tester.view.physicalSize = size * dpr;
        tester.view.devicePixelRatio = dpr;
        tester.platformDispatcher.textScaleFactorTestValue = text;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final g = shelfMargin(size.width, bleed: true);
        // A TV's pages keep clear of its edges, as the app's are (main.dart); its picture still
        // fills the screen.
        final inset = tv ? tvOverscan : EdgeInsets.zero;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              backgroundColor: Tone.screen,
              body: Padding(
                padding: inset,
                child: SingleChildScrollView(
                  clipBehavior: Clip.none,
                  child: Padding(
                    padding: EdgeInsets.only(top: header),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        HeroBand(
                          top: header,
                          label: 'Interstellar, details',
                          onOpen: () {},
                          picture: const ColoredBox(key: Key('picture'), color: Colors.white),
                          words: Column(
                            key: const Key('words'),
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              FilmTitle(
                                'The Lord of the Rings: The Return of the King',
                                most: heroTitleMost(46),
                              ),
                              const SizedBox(height: 16),
                              const Text('2003 · 3 h 21 min · ★ 8.9 · Adventure · Fantasy'),
                              const SizedBox(height: 20),
                              PlayButton(label: 'Resume at 1:12:30', onTap: () {}),
                            ],
                          ),
                        ),
                        Padding(
                          padding: EdgeInsets.only(left: g),
                          child: const ShelfHeading(title: 'Continue watching'),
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
        // From the window's top, behind the header, edge to edge.
        expect(picture.top, moreOrLessEquals(0));
        expect(picture.left, moreOrLessEquals(0));
        expect(picture.width, moreOrLessEquals(size.width));
        // Kept 2 short of its fade's foot (no bright line there when scrolled to part of a pixel).
        expect(picture.height, greaterThanOrEqualTo(heroHeight(size) - 2.5));
        // In the middle of its left half, halfway down (heroWordsAt), never inside the margin.
        final across = size.width - inset.horizontal;
        expect(
          words.left,
          moreOrLessEquals(inset.left + g + (across - 2 * g - words.width) / 4, epsilon: 0.5),
        );
        expect(words.left, greaterThanOrEqualTo(inset.left + g - 0.5));
        expect(words.center.dx, lessThan(inset.left + across / 2));
        expect(
          tester.getTopLeft(find.text('Continue watching')).dx,
          moreOrLessEquals(inset.left + g),
        );
        expect(words.top, greaterThan(inset.top + header));
        expect(words.bottom, lessThan(picture.bottom));
        expect(words.width, lessThanOrEqualTo(heroTextWidth(size.width) + 0.5));
        // The shelves start below the picture.
        expect(
          tester.getTopLeft(find.text('Continue watching')).dy,
          greaterThanOrEqualTo(picture.bottom),
        );
      });
    }
  }
}
