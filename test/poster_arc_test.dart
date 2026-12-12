// Where a poster's options float: never more than five, a curve beside the poster on the side
// with room, every button and every name on screen, clear of the bars, and no two rows (a button
// and its name) touching, with the names measured in the app's own font at the largest options,
// on every screen, at every text size, with the poster held at each edge. Holding OK to open them
// never picks one, and a switch is read out with its state.
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watcher/data/catalogue.dart' as data;
import 'package:watcher/design/tap.dart';
import 'package:watcher/design/tokens.dart';
import 'package:watcher/home/conveyor.dart' show forgetShelves;
import 'package:watcher/home/poster_options.dart';
import 'package:watcher/home/shelves.dart';
import 'package:watcher/home/widgets.dart' show PosterCard;
import 'package:watcher/shell/note.dart' show phoneNavShown;
import 'package:watcher/shell/router.dart';

// The longest names each kind of card can have, in the app's own words.
PosterOption _o(String label, {bool on = false}) =>
    PosterOption(label, Icons.circle_outlined, () {}, on: on);
final sets = {
  'film in Continue': [
    _o('Play next'),
    _o('Details'),
    _o('Remove from Continue watching'),
    _o('Mark as watched'),
  ],
  'film on Home': [
    _o('Resume'),
    _o('Remove from my list', on: true),
    _o('Take off my Home', on: true),
    _o('Details'),
    _o('Not for me', on: true),
  ],
  'series not out yet': [
    _o('Comes out 30 September 2027'),
    _o('Stop notifying me', on: true),
    _o('Remove from my list', on: true),
  ],
  'series not started': [
    _o('Details'),
    _o('Add to my list'),
    _o('Show on my Home'),
    _o('Not for me'),
  ],
  'folder': [_o('Open'), _o('Remove from my list', on: true)],
};

// Screens in the app's own points: phones as their display size draws them.
const screens = {
  'phone 360': (Size(360 / 0.85, 780 / 0.85), EdgeInsets.only(top: 28, bottom: 28), 124.0),
  'phone 412': (Size(412 / 0.9, 915 / 0.9), EdgeInsets.only(top: 27, bottom: 27), 124.0),
  'phone sideways': (Size(915 / 0.9, 412 / 0.9), EdgeInsets.only(top: 27), 124.0),
  'laptop 1280': (Size(1280, 720), EdgeInsets.zero, 147.0),
  'laptop 1366': (Size(1366, 768), EdgeInsets.zero, 157.0),
  'desktop 1920': (Size(1920, 1080), EdgeInsets.zero, 184.0),
  'tv 960': (Size(960, 540), EdgeInsets.zero, 128.0),
  'short window': (Size(900, 330), EdgeInsets.zero, 128.0),
};

Future<void> loadFonts() async {
  final loader = FontLoader(Face.text)
    ..addFont(
      Future.value(ByteData.sublistView(File('assets/fonts/LibreFranklin.ttf').readAsBytesSync())),
    );
  await loader.load();
}

void main() {
  setUpAll(loadFonts);

  void check(ArcLayout arc, Size screen, EdgeInsets insets, int count, String where) {
    final room = Rect.fromLTRB(0, insets.top, screen.width, screen.height - insets.bottom);
    for (var i = 0; i < count; i++) {
      final button = arc.buttonAt(i), label = arc.labels[i];
      for (final (what, r) in [('button', button), ('name', label)]) {
        if (r.width == 0) continue;
        expect(r.left, greaterThanOrEqualTo(-0.5), reason: '$where: $what $i off the left');
        expect(
          r.right,
          lessThanOrEqualTo(room.right + 0.5),
          reason: '$where: $what $i off the right',
        );
        expect(r.top, greaterThanOrEqualTo(room.top - 0.5), reason: '$where: $what $i too high');
        expect(r.bottom, lessThanOrEqualTo(room.bottom + 0.5), reason: '$where: $what $i too low');
      }
      // A name too long for its room is cut, never dropped where there's room to read it.
      expect(label.width, anyOf(0, greaterThan(48)), reason: '$where: name $i');
      expect(button.width, greaterThanOrEqualTo(36), reason: '$where: button $i');
      for (var j = 0; j < i; j++) {
        // No two rows share a line: no button or name over another's.
        expect(
          arc.rowAt(i).overlaps(arc.rowAt(j).deflate(0.5)),
          isFalse,
          reason: '$where: rows $j and $i touch',
        );
        expect(arc.centres[i].dy, greaterThan(arc.centres[j].dy), reason: '$where: in order');
      }
    }
  }

  test('no more than five options on any card', () {
    for (final s in sets.values) {
      expect(s.length, lessThanOrEqualTo(5));
    }
    expect(sets['film on Home'], hasLength(5));
  });

  test('on a TV the five never cover a shelf’s heading, above or below', () {
    onTv = true;
    addTearDown(() => onTv = false);
    const screen = Size(960, 540);
    const width = 128.0, height = width * 1.5;
    // A Home shelf on a TV: the heading, 24 under it the poster (8 into the shelf), then the
    // names under the poster, and the next shelf's heading 72 under them.
    const heading = 28 * 1.2, caption = 12 + 19.5 + 4 + 20.8;
    final names = measureNames(sets['film on Home']!, TextScaler.noScaling);
    for (final x in [40.0, 400.0, 780.0]) {
      for (final y in [100.0, 170.0, 250.0]) {
        final poster = Rect.fromLTWH(x, y, width, height);
        final card = Rect.fromLTRB(x, y, x + width, y + height + caption);
        final band = Rect.fromLTRB(0, card.top - 24, 0, card.bottom + 24);
        if (band.top < ArcLayout.margin || band.bottom > screen.height - ArcLayout.margin) {
          continue;
        }
        final above = Rect.fromLTRB(0, y - 8 - 24 - heading, screen.width, y - 8 - 24);
        final below = Rect.fromLTRB(0, card.bottom + 72, screen.width, card.bottom + 72 + heading);
        final arc = ArcLayout.around(poster, screen, EdgeInsets.zero, names, band: band);
        check(arc, screen, EdgeInsets.zero, 5, 'TV, poster at $x,$y');
        for (var i = 0; i < 5; i++) {
          for (final r in [arc.buttonAt(i), arc.labels[i]]) {
            if (r.width == 0) continue;
            expect(r.overlaps(above), isFalse, reason: 'row $i over the heading, poster at $x,$y');
            expect(r.overlaps(below), isFalse, reason: 'row $i over the next, poster at $x,$y');
          }
          expect(arc.button, greaterThanOrEqualTo(48), reason: 'big enough for a TV');
        }
      }
    }
  });

  for (final scale in [1.0, 1.3, 1.6]) {
    test('names measured at text size $scale never meet, on any screen, at any edge', () {
      for (final MapEntry(key: name, value: (screen, insets, width)) in screens.entries) {
        final height = width * 1.5;
        final xs = [12.0, (screen.width - width) / 2, screen.width - width - 12];
        final ys = [insets.top + 60, (screen.height - height) / 2, screen.height - height - 8];
        for (final MapEntry(key: kind, value: options) in sets.entries) {
          final names = measureNames(options, TextScaler.linear(scale));
          for (final x in xs) {
            for (final y in ys) {
              final poster = Rect.fromLTWH(x, y, width, height);
              final arc = ArcLayout.around(poster, screen, insets, names);
              check(arc, screen, insets, options.length, '$name @$scale, $kind, poster at $x,$y');
            }
          }
        }
      }
    });
  }

  test('the curve spans about ±50°, beside a poster with room, the middle level with it', () {
    const screen = Size(1366, 768);
    const poster = Rect.fromLTWH(300, 200, 157, 236);
    final names = measureNames(sets['film on Home']!, TextScaler.noScaling);
    final arc = ArcLayout.around(poster, screen, EdgeInsets.zero, names);
    expect(arc.right, isTrue);
    double angle(int i) =>
        atan2(arc.centres[i].dy - arc.origin.dy, arc.centres[i].dx - arc.origin.dx);
    expect(angle(0) * 180 / pi, closeTo(-50, 1));
    expect(angle(4) * 180 / pi, closeTo(50, 1));
    expect((arc.origin.dy - poster.center.dy).abs(), lessThan(1));
    // At the right of the screen it goes to the left.
    final left = ArcLayout.around(
      poster.shift(const Offset(900, 0)),
      screen,
      EdgeInsets.zero,
      names,
    );
    expect(left.right, isFalse);
  });

  group('drawn', () {
    late List<String> picked;
    List<PosterOption> options() => [
      PosterOption('Play', Icons.play_arrow, () => picked.add('Play')),
      PosterOption('Remove from my list', Icons.bookmark, () {}, on: true, toggle: 'My list'),
      PosterOption('Show on my Home', Icons.star_outline, () {}, toggle: 'Show on my Home'),
      PosterOption('Details', Icons.info_outline, () => picked.add('Details')),
      PosterOption('Not for me', Icons.thumb_down_outlined, () {}, toggle: 'Not for me'),
    ];
    final movie = data.Title(
      slug: 'heat',
      title: 'Heat',
      year: 1995,
      type: 'movie',
      genres: const [],
      runtime: 170,
      episodes: null,
      director: const [],
      cast: const [],
      poster: null,
    );

    Future<BuildContext> card(WidgetTester tester, Size size, double scale) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      late BuildContext at;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RouterScope(
              router: AppRouter(),
              child: Stack(
                children: [
                  Positioned(
                    left: 40,
                    top: 120,
                    width: 150,
                    height: 280,
                    child: Builder(
                      builder: (c) {
                        at = c;
                        return const ColoredBox(color: Color(0xFF333333));
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      return at;
    }

    for (final (size, scale) in [(const Size(1366, 768), 1.0), (const Size(412, 915), 1.3)]) {
      testWidgets('rows drawn apart and on screen at $size, text $scale', (tester) async {
        picked = [];
        phoneNavShown = false;
        final at = await card(tester, size, scale);
        showPosterOptions(at, movie, given: options());
        await tester.pumpAndSettle();
        final taps = find.descendant(of: find.byType(Stack).last, matching: find.byType(Tap));
        final rects = [for (final e in taps.evaluate()) tester.getRect(find.byWidget(e.widget))];
        expect(rects, hasLength(5));
        for (var i = 0; i < rects.length; i++) {
          expect(Offset.zero & size, predicate<Rect>((r) => r.intersect(rects[i]) == rects[i]));
          for (var j = 0; j < i; j++) {
            expect(rects[i].overlaps(rects[j].deflate(0.5)), isFalse, reason: 'rows $j and $i');
          }
        }
        await tester.tap(find.text('Details'));
        await tester.pumpAndSettle();
        expect(picked, ['Details']);
      });
    }

    testWidgets('the poster held stays lit over the dimming, 4% larger and ringed', (tester) async {
      final at = await card(tester, const Size(1366, 768), 1);
      showPosterOptions(
        at,
        movie,
        given: options(),
        poster: const ColoredBox(key: Key('poster'), color: Color(0xFF884422)),
      );
      await tester.pumpAndSettle();
      // The card is 150 wide at 40,120: its poster 225 high from its top.
      const poster = Rect.fromLTWH(40, 120, 150, 225);
      final lit = tester.getRect(find.byKey(const Key('poster')));
      expect(lit.center.dx, closeTo(poster.center.dx, 0.5));
      expect(lit.center.dy, closeTo(poster.center.dy, 0.5));
      expect(lit.width, closeTo(150 * LiftedPoster.scale, 0.5));
      expect(lit.height, closeTo(225 * LiftedPoster.scale, 0.5));
      final boxes = [
        for (final e
            in find
                .descendant(of: find.byType(LiftedPoster), matching: find.byType(DecoratedBox))
                .evaluate())
          (e.widget as DecoratedBox),
      ];
      final ring = boxes.singleWhere((b) => (b.decoration as BoxDecoration).border != null);
      final border = (ring.decoration as BoxDecoration).border! as Border;
      expect(border.top.width, 2);
      expect(border.top.color, Tone.print);
      // In its own colours: nothing is drawn over it but the ring, the shadow goes under it.
      expect((ring.decoration as BoxDecoration).boxShadow, isNull);
      final shadow = boxes.singleWhere((b) => (b.decoration as BoxDecoration).boxShadow != null);
      expect(shadow.position, DecorationPosition.background);
      // A tap on it closes them.
      await tester.tapAt(lit.center);
      await tester.pumpAndSettle();
      expect(find.byType(LiftedPoster), findsNothing);
    });

    // The lit copy against the card's own poster: the same rect grown 4% about its middle.
    void onCard(WidgetTester tester, Rect poster, String what) {
      final lit = tester.getRect(find.byKey(const Key('poster')));
      expect(lit.center.dx, closeTo(poster.center.dx, 1), reason: what);
      expect(lit.center.dy, closeTo(poster.center.dy, 1), reason: what);
      expect(lit.width, closeTo(poster.width * LiftedPoster.scale, 1), reason: what);
      expect(lit.height, closeTo(poster.height * LiftedPoster.scale, 1), reason: what);
    }

    Rect posterOfCard(WidgetTester tester, Finder card) {
      final r = tester.getRect(card);
      return Rect.fromLTWH(r.left, r.top, r.width, r.width * 1.5);
    }

    testWidgets('the lit poster stays on the card\'s own when the page moves under it', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1366, 768);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final scroll = ScrollController(initialScrollOffset: 200);
      addTearDown(scroll.dispose);
      late BuildContext at;
      // A still row (Continue watching's) part way down a page that scrolls.
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RouterScope(
              router: AppRouter(),
              child: SingleChildScrollView(
                controller: scroll,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SizedBox(height: 500),
                    Row(
                      children: [
                        for (var i = 0; i < 4; i++)
                          Padding(
                            padding: const EdgeInsets.only(left: 20),
                            child: SizedBox(
                              key: Key('card $i'),
                              width: 160,
                              height: 300,
                              child: Builder(
                                builder: (c) {
                                  if (i == 1) at = c;
                                  return const ColoredBox(color: Color(0xFF333333));
                                },
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 1500),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      showPosterOptions(
        at,
        movie,
        given: options(),
        poster: const ColoredBox(key: Key('poster'), color: Color(0xFF884422)),
      );
      await tester.pumpAndSettle();
      final card = find.byKey(const Key('card 1'));
      onCard(tester, posterOfCard(tester, card), 'as opened');
      // The page moves on under the dimming (a wheel's glide finishing): the lit copy goes with
      // the card, and the options with it.
      final before = tester.getRect(find.text('Play'));
      scroll.jumpTo(80);
      await tester.pump();
      onCard(tester, posterOfCard(tester, card), 'the page scrolled');
      expect(tester.getRect(find.text('Play')).top, closeTo(before.top + 120, 1));
      // And as it settles, moved a moment after opening.
      scroll.jumpTo(140);
      await tester.pump(const Duration(milliseconds: 16));
      onCard(tester, posterOfCard(tester, card), 'moved again');
    });

    testWidgets('the lit poster is on the card\'s own on a shelf caught moving', (tester) async {
      tester.view.physicalSize = const Size(1366, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      forgetShelves();
      final shelf = data.Shelf(
        title: 'Moving',
        href: null,
        id: 'moving',
        rows: [
          for (var i = 0; i < 30; i++)
            data.Title(
              slug: 'm$i',
              title: 'M $i',
              year: 2000,
              type: 'movie',
              genres: const [],
              runtime: 90,
              episodes: null,
              director: const ['Someone'],
              cast: const [],
              poster: null,
            ),
        ],
      );
      await tester.pumpWidget(
        MaterialApp(
          home: RouterScope(
            router: AppRouter(),
            child: CustomScrollView(
              slivers: [
                MovingShelves(
                  head: const SizedBox(height: 120),
                  router: AppRouter(),
                  shelves: [shelf],
                ),
              ],
            ),
          ),
        ),
      );
      // Under way: a few seconds of sliding, so its cards sit part way between steps.
      for (var i = 0; i < 150; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      final cards = find.byType(PosterCard);
      final card = cards.at(2);
      final was = tester.getRect(card);
      expect(was.left % 1, isNot(0), reason: 'caught between whole points');
      showPosterOptions(
        tester.element(card),
        shelf.rows.first,
        given: options(),
        poster: const ColoredBox(key: Key('poster'), color: Color(0xFF884422)),
      );
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      // It stood still under them, and the lit copy is over its poster.
      expect(tester.getRect(card).left, closeTo(was.left, 1));
      onCard(tester, posterOfCard(tester, card), 'moving shelf');
      Navigator.of(tester.element(find.byKey(const Key('poster')))).pop();
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('holding OK opens them on the first, and picks nothing until OK again', (
      tester,
    ) async {
      picked = [];
      final at = await card(tester, const Size(1366, 768), 1);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
      showPosterOptions(at, movie, given: options());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      // The held key repeats, then comes up: nothing is picked.
      for (var i = 0; i < 5; i++) {
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.enter);
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(picked, isEmpty);
      expect(find.text('Play'), findsOneWidget, reason: 'still open');
      // A fresh press picks the first, which has the focus.
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(picked, ['Play']);
    });

    testWidgets('a right click doesn\'t light the first option', (tester) async {
      picked = [];
      final at = await card(tester, const Size(1366, 768), 1);
      FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
      addTearDown(() => FocusManager.instance.highlightStrategy = FocusHighlightStrategy.automatic);
      showPosterOptions(at, movie, given: options());
      await tester.pumpAndSettle();
      final focused = FocusManager.instance.primaryFocus?.context;
      expect(focused?.findAncestorWidgetOfExactType<Tap>(), isNull);
    });

    testWidgets('a switch is read out as what it is, on or off', (tester) async {
      final semantics = tester.ensureSemantics();
      final at = await card(tester, const Size(1366, 768), 1);
      showPosterOptions(at, movie, given: options());
      await tester.pumpAndSettle();
      expect(
        tester.getSemantics(find.bySemanticsLabel('My list')),
        isSemantics(label: 'My list', isButton: true, hasToggledState: true, isToggled: true),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel('Not for me')),
        isSemantics(hasToggledState: true, isToggled: false),
      );
      semantics.dispose();
    });
  });
}
