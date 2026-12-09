// Home's hero on a computer and a TV: the picture across the window from its very top, behind the
// header, the words over its lower left on the shelves' edge; and its words, and those over the
// poster's glow, readable over any picture: white, pale or garish.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watcher/design/tap.dart';
import 'package:watcher/design/tokens.dart';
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

void main() {
  tearDown(() => onTv = false);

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
        final share = (gutter(width) + heroTextWidth(width)) / width;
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
      testWidgets('on a $name at text $text: across the window, words on the shelves\' edge', (
        tester,
      ) async {
        onTv = tv;
        tester.view.physicalSize = size * dpr;
        tester.view.devicePixelRatio = dpr;
        tester.platformDispatcher.textScaleFactorTestValue = text;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final g = gutter(size.width);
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
        expect(picture.height, greaterThanOrEqualTo(heroHeight(size) - 0.5));
        // Its words over its lower left, lined up with the shelves.
        expect(words.left, moreOrLessEquals(inset.left + g));
        expect(words.left, tester.getTopLeft(find.text('Continue watching')).dx);
        expect(words.top, greaterThan(inset.top + header));
        expect(words.bottom, lessThan(picture.bottom));
        expect(words.right, lessThanOrEqualTo(inset.left + g + heroTextWidth(size.width) + 0.5));
        // The shelves start below the picture.
        expect(
          tester.getTopLeft(find.text('Continue watching')).dy,
          greaterThanOrEqualTo(picture.bottom),
        );
      });
    }
  }
}
