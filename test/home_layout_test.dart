// Home's layout on a computer and a TV (1366x768, 1920x1080, a TV's 960x540 at 2x): moving
// shelves start on their headings' left edge whichever way they move, a short window keeps 72
// between shelves, a poster pointed at grows a little with a soft ring, the first arrow press
// lands on the page rather than the window's buttons, and a still row's trail draws nothing once
// the row has gone. Stars: far apart, never under text, half as many on a TV, none on phones,
// still with less motion asked for.
import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watcher/data/catalogue.dart' as data;
import 'package:watcher/design/empty_state.dart';
import 'package:watcher/design/stars.dart';
import 'package:watcher/design/tap.dart';
import 'package:watcher/design/tokens.dart';
import 'package:watcher/home/conveyor.dart';
import 'package:watcher/home/home_page.dart' show heroMargins;
import 'package:watcher/home/shelves.dart';
import 'package:watcher/home/widgets.dart';
import 'package:watcher/input/moves.dart';
import 'package:watcher/shell/router.dart';

data.Title film(int i, {String? poster, String? title, int year = 2000, String? released}) =>
    data.Title(
      slug: 'film-$i',
      title: title ?? 'Film $i',
      year: year,
      record: released == null ? null : {'released': released},
      type: 'movie',
      genres: const [],
      runtime: 90,
      episodes: null,
      director: const ['Someone'],
      cast: const [],
      poster: poster,
    );

List<data.Title> films(int from, [int count = 30, bool long = false]) => [
  for (var i = from; i < from + count; i++)
    film(i, title: long ? 'A film called $i, long enough for two lines' : null),
];

data.Shelf shelf(String id, int from, {bool long = false}) =>
    data.Shelf(title: 'Shelf $id', href: null, id: id, rows: films(from, 30, long));

// Still, as with less motion asked for, so the shelves stay where they start. [bleed]: Home's.
Widget page(List<data.Shelf> shelves, {int? sky, bool still = true, bool bleed = false}) =>
    MaterialApp(
      home: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: still),
          // Every shelf built and on screen: a page taller than the window, as they're built only
          // near it.
          child: SingleChildScrollView(
            child: SizedBox(
              height: 6000,
              child: CustomScrollView(
                slivers: [
                  MovingShelves(
                    head: const SizedBox(height: 40),
                    router: AppRouter(),
                    shelves: shelves,
                    sky: sky,
                    bleed: bleed,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

const screens = [
  ('laptop', Size(1366, 768), 1.0, false),
  ('desktop', Size(1920, 1080), 1.0, false),
  ('TV', Size(960, 540), 2.0, true),
];

// Every size Home is drawn at: phones (text at 1 and 1.6), computers, a wide one and a TV.
const allScreens = [
  ('phone 360', Size(360, 780), 3.0, false, 1.0),
  ('phone 360, text 1.6', Size(360, 780), 3.0, false, 1.6),
  ('phone 412', Size(412, 915), 2.6, false, 1.0),
  ('laptop', Size(1366, 768), 1.0, false, 1.0),
  ('desktop', Size(1920, 1080), 1.0, false, 1.0),
  ('wide 2560', Size(2560, 1440), 1.0, false, 1.0),
  ('TV', Size(960, 540), 2.0, true, 1.0),
];

// The way each shelf moves, top to bottom.
List<int> waysOf(WidgetTester tester) => [
  for (final c in tester.widgetList<Conveyor>(find.byType(Conveyor))) c.direction,
];

// The shelves that show anything, top to bottom, and their ways.
List<int> shownWays(WidgetTester tester) => [
  for (final e in find.byType(Conveyor).evaluate())
    if (find
        .descendant(of: find.byWidget(e.widget), matching: find.byType(PosterCard))
        .evaluate()
        .isNotEmpty)
      (e.widget as Conveyor).direction,
];

void alternate(List<int> ways, String what) {
  for (var i = 1; i < ways.length; i++) {
    expect(
      ways[i],
      -ways[i - 1],
      reason: '$what: shelves ${i - 1} and $i move the same way, $ways',
    );
  }
}

void sized(WidgetTester tester, Size size, double dpr, bool tv) {
  onTv = tv;
  tester.view.physicalSize = size * dpr;
  tester.view.devicePixelRatio = dpr;
  addTearDown(tester.view.reset);
}

Finder conveyorOf(String id) =>
    find.byWidgetPredicate((w) => w is Conveyor && (w.shelf.id ?? w.shelf.title) == id);

Finder cardsOf(String id) => find.descendant(of: conveyorOf(id), matching: find.byType(PosterCard));

// Every star a field draws, where it shows in the window.
List<Offset> starsIn(WidgetTester tester) => [
  for (final e in find.byType(Sky).evaluate())
    for (final s in (e.renderObject! as RenderSky).stars)
      (e.renderObject! as RenderSky).localToGlobal(s.at),
];

// Where any text is drawn.
List<Rect> textRects(WidgetTester tester) => [
  for (final e in find.byType(RichText).evaluate())
    if ((e.renderObject! as RenderBox).hasSize) tester.getRect(find.byWidget(e.widget)),
];

void main() {
  setUp(forgetShelves);
  tearDown(() {
    onTv = false;
    handheld = false;
  });

  for (final (name, size, dpr, tv) in screens) {
    testWidgets('on a $name, shelves moving either way start on their headings\' edge', (
      tester,
    ) async {
      sized(tester, size, dpr, tv);
      await tester.pumpWidget(page([shelf('a', 0), shelf('b', 30), shelf('c', 60)]));
      await tester.pump();
      final g = gutter(size.width);
      final ways = <int>{};
      for (final id in ['a', 'b', 'c']) {
        final c = tester.widget<Conveyor>(conveyorOf(id));
        ways.add(c.direction);
        final heading = tester.getTopLeft(find.text('Shelf $id')).dx;
        expect(heading, moreOrLessEquals(g), reason: id);
        final lefts = [
          for (final e in cardsOf(id).evaluate()) tester.getTopLeft(find.byWidget(e.widget)).dx,
        ];
        expect(
          lefts.any((x) => (x - heading).abs() < 0.5),
          isTrue,
          reason: '$id (moving ${c.direction}): no card on the heading\'s edge, $lefts',
        );
      }
      expect(ways, {1, -1});
    });
  }

  for (final (name, size, dpr, tv, text) in allScreens) {
    testWidgets('on a $name, Home\'s headings and rows share the window\'s edge margin', (
      tester,
    ) async {
      sized(tester, size, dpr, tv);
      tester.platformDispatcher.textScaleFactorTestValue = text;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(page([shelf('a', 0), shelf('b', 30), shelf('c', 60)], bleed: true));
      await tester.pump();
      expect(tester.takeException(), isNull);
      final e = edge(size.width);
      final w = cardWidth(size.width);
      for (final id in ['a', 'b', 'c']) {
        final c = tester.widget<Conveyor>(conveyorOf(id));
        final heading = tester.getTopLeft(find.text('Shelf $id')).dx;
        // Never further in than 64, however wide the window.
        expect(heading, moreOrLessEquals(e), reason: id);
        expect(heading, lessThanOrEqualTo(64));
        final cards = [
          for (final el in cardsOf(id).evaluate()) tester.getRect(find.byWidget(el.widget)),
        ];
        // A card at rest on the heading's edge, and the row running on to the window's edge:
        // a card ends on the right margin too, so the window looks centred.
        expect(cards.any((r) => (r.left - heading).abs() < 0.5), isTrue, reason: '$id: $cards');
        if (!phoneLayout(size)) {
          expect(
            cards.any((r) => (r.right - (size.width - e)).abs() < 0.5),
            isTrue,
            reason: '$id (moving ${c.direction}): no card on the right margin',
          );
        }
        // And on past the margin, into the fade, on the side it comes in from.
        expect(
          cards.map((r) => r.left).reduce(min) < e - 0.5 ||
              cards.map((r) => r.right).reduce(max) > size.width - e + 0.5,
          isTrue,
          reason: '$id: $cards',
        );
        expect(cards.every((r) => (r.width - w).abs() < 0.01), isTrue);
      }
      // The fade: from nothing at the window's very edge to whole on the margin, both sides.
      expect(shelfFadeFrom(size, bleed: true), 0);
      expect(shelfFade(size, bleed: true) * size.width, moreOrLessEquals(e));
      // Painted over the band's ends, not masked out of a layer of its own.
      expect(find.descendant(of: conveyorOf('a'), matching: find.byType(ShaderMask)), findsNothing);
      final fade =
          tester
                  .widget<CustomPaint>(
                    find.descendant(
                      of: conveyorOf('a'),
                      matching: find.byWidgetPredicate(
                        (w) => w is CustomPaint && w.painter is EdgeFade,
                      ),
                    ),
                  )
                  .painter!
              as EdgeFade;
      expect(fade.from, 0);
      expect(fade.fade * size.width, moreOrLessEquals(e));
      alternate(waysOf(tester), name);
    });
  }

  for (final (name, size, dpr, tv, text) in allScreens) {
    testWidgets('on a $name, the same space under every shelf, one line of title or two', (
      tester,
    ) async {
      sized(tester, size, dpr, tv);
      tester.platformDispatcher.textScaleFactorTestValue = text;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(
        page([shelf('a', 0), shelf('b', 30, long: true), shelf('c', 60)], bleed: true),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      // The lowest line under a shelf's posters, and the next heading's top.
      double under(String id) => [
        for (final e in find.descendant(of: conveyorOf(id), matching: find.byType(Text)).evaluate())
          if ((e.widget as Text).data != 'Shelf $id')
            tester.getBottomLeft(find.byWidget(e.widget)).dy,
      ].reduce(max);
      double top(String id) => tester.getTopLeft(find.text('Shelf $id')).dy;
      // Each shelf as tall as the next, whatever its titles.
      expect(
        tester.getSize(conveyorOf('a')).height,
        moreOrLessEquals(tester.getSize(conveyorOf('b')).height),
      );
      final oneLine = top('b') - under('a');
      final twoLines = top('c') - under('b');
      if (phoneLayout(size)) {
        // A phone's pages keep their own, tighter spacing.
        expect(twoLines, inInclusiveRange(Space.s6, Space.s16));
      } else {
        // 48 under two lines of title, 19.5 more under one: never the 100-odd of before.
        expect(twoLines, moreOrLessEquals(shelfAfter, epsilon: 2));
        expect(oneLine, moreOrLessEquals(shelfAfter + 19.5 * text, epsilon: 2));
        expect(oneLine, inInclusiveRange(48, 72));
      }
    });
  }

  testWidgets('neighbouring shelves move apart, whatever comes, goes or changes places', (
    tester,
  ) async {
    sized(tester, const Size(1366, 4000), 1, false);
    final sequences = [
      ['a', 'b', 'c'],
      // One arriving between two (New on Watcher, once the catalogue is read).
      ['a', 'x', 'b', 'c'],
      // Two above, one between.
      ['m', 'n', 'a', 'x', 'y', 'b', 'c'],
      // One going from between two.
      ['m', 'n', 'a', 'y', 'b', 'c'],
      ['m', 'a', 'b', 'c'],
      // Places changed.
      ['c', 'a', 'm', 'b'],
      ['b', 'c'],
      ['z', 'b', 'q', 'c', 'r'],
    ];
    final start = {for (final (i, id) in 'abcmnxyzqr'.split('').indexed) id: i * 30};
    for (final ids in sequences) {
      await tester.pumpWidget(page([for (final id in ids) shelf(id, start[id]!)]));
      await tester.pump();
      await tester.pump();
      alternate(waysOf(tester), ids.join());
    }
  });

  testWidgets('a shelf with nothing to show takes no place: those either side move apart', (
    tester,
  ) async {
    sized(tester, const Size(1366, 4000), 1, false);
    // 'b' has only titles 'a' shows already: nothing left for it.
    await tester.pumpWidget(
      page([
        data.Shelf(title: 'Shelf a', href: null, id: 'a', rows: films(0, 3)),
        data.Shelf(title: 'Shelf b', href: null, id: 'b', rows: films(0, 3)),
        shelf('c', 60),
        shelf('d', 90),
      ]),
    );
    await tester.pump();
    await tester.pump();
    expect(cardsOf('b'), findsNothing);
    expect(shownWays(tester), hasLength(3));
    alternate(shownWays(tester), 'a, c, d');
    // No gap of its own either: a's foot to c's heading as between any two.
    final under = tester.getBottomLeft(conveyorOf('a')).dy;
    final next = tester.getTopLeft(conveyorOf('c')).dy;
    expect(next - under, moreOrLessEquals(shelfAfter - conveyorFoot));
  });

  testWidgets('Coming soon\'s posters say when each comes out, under the name', (tester) async {
    sized(tester, const Size(1920, 1080), 1, false);
    final soon = [
      for (var i = 0; i < 40; i++)
        film(700 + i, year: DateTime.now().year + 1, released: '${DateTime.now().year + 1}-03-14'),
    ];
    await tester.pumpWidget(
      page([
        shelf('a', 0),
        data.Shelf(title: 'Coming soon', href: null, id: 'soon', rows: soon),
      ], bleed: true),
    );
    await tester.pump();
    final cards = cardsOf('soon');
    expect(cards, findsWidgets);
    for (final e in cards.evaluate().take(4)) {
      final card = find.byWidget(e.widget);
      final m = (e.widget as PosterCard).movie;
      expect(find.descendant(of: card, matching: find.text(m.title)), findsWidgets);
      expect(
        find.descendant(
          of: card,
          matching: find.text('Comes out 14 Mar ${DateTime.now().year + 1}'),
        ),
        findsOneWidget,
      );
    }
    // Other shelves keep their credit.
    expect(
      find.descendant(of: cardsOf('a').first, matching: find.text('Someone, 2000')),
      findsOneWidget,
    );
  });

  testWidgets('a poster pointed at grows 3% with a 1 point ring at 40%, on a computer only', (
    tester,
  ) async {
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
    addTearDown(() => FocusManager.instance.highlightStrategy = FocusHighlightStrategy.automatic);
    final mouse = await tester.createGesture(kind: ui.PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    for (final tv in [false, true]) {
      sized(tester, const Size(1366, 768), 1, tv);
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: SizedBox(
              width: 160,
              child: PosterCard(movie: film(1), width: 160, onTap: () {}, options: false),
            ),
          ),
        ),
      );
      await mouse.moveTo(tester.getCenter(find.byType(Intertitle)));
      await tester.pumpAndSettle();
      final lift = tester.widget<PosterLift>(find.byType(PosterLift));
      final scale = tester.widget<AnimatedScale>(
        find.descendant(of: find.byType(PosterLift), matching: find.byType(AnimatedScale)),
      );
      final ring = tester.widget<DecoratedBox>(
        find.descendant(of: find.byType(PosterLift), matching: find.byType(DecoratedBox)).first,
      );
      final border = (ring.decoration as BoxDecoration).border! as Border;
      if (tv) {
        expect(lift.on, isFalse);
        expect(scale.scale, 1);
      } else {
        expect(lift.on, isTrue);
        expect(scale.scale, 1.03);
        expect(border.top.width, 1);
        expect(border.top.color, Tone.print.withValues(alpha: 0.4));
      }
      await mouse.moveTo(Offset.zero);
      await tester.pumpAndSettle();
      expect(tester.widget<AnimatedScale>(find.byType(AnimatedScale)).scale, 1);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('the first arrow press lands on the page, not the header or the window\'s buttons', (
    tester,
  ) async {
    sized(tester, const Size(1366, 768), 1, false);
    final tapped = <String>[];
    Widget button(String label) => Tap(
      label: label,
      onTap: () => tapped.add(label),
      builder: (_, _) => SizedBox(width: 80, height: 40, child: Text(label)),
    );
    await tester.pumpWidget(
      MaterialApp(
        builder: (_, child) => MovesScope(child: child!),
        home: Stack(
          children: [
            // The pages as a whole, with the focus and nothing on them chosen yet.
            Positioned.fill(
              child: Focus(
                autofocus: true,
                child: Stack(
                  children: [
                    Positioned(
                      top: 80,
                      left: 60,
                      child: SkipFirstMove(child: button('Hero picture')),
                    ),
                    Positioned(top: 300, left: 200, child: button('Add to my list')),
                    Positioned(top: 296, left: 60, child: button('Play')),
                    Positioned(top: 500, left: 60, child: button('A poster')),
                    // The header, over the page.
                    Positioned(
                      top: 20,
                      left: 60,
                      right: 0,
                      child: SkipFirstMove(
                        child: Row(children: [button('Home'), button('Movies')]),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            // The window's own buttons, beside the pages rather than in them.
            Positioned(top: 0, right: 0, child: button('Maximize')),
          ],
        ),
      ),
    );
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(tapped, ['Play']);
    // From there the header is still reached by moving onto it.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(tapped.last, isNot('Play'));
  });

  testWidgets('a still row\'s trail draws nothing once the row has gone', (tester) async {
    sized(tester, const Size(1366, 1600), 1, false);
    const pixels = 120;
    final later = Completer<void>();
    final m = film(500, poster: 'poster500');
    late Object key;
    TrailPosters.providerOf(
      m.poster!,
      pixels,
    ).obtainKey(ImageConfiguration.empty).then((k) => key = k);
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawRect(const Rect.fromLTWH(0, 0, 4, 6), Paint()..color = Colors.orange);
    final p = recorder.endRecording();
    final image = p.toImageSync(4, 6);
    p.dispose();
    PaintingBinding.instance.imageCache.putIfAbsent(
      key,
      () => OneFrameImageStreamCompleter(later.future.then((_) => ImageInfo(image: image))),
    );
    final trail = Trail();
    addTearDown(trail.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: StillTrail(
          trail: trail,
          movies: [m],
          pixels: pixels,
          builder: (context, keyOf) => SizedBox(key: keyOf(0), width: 120, height: 180),
        ),
      ),
    );
    await tester.pump();
    // The poster arrives just as Home is left.
    later.complete();
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(tester.takeException(), isNull);
    PaintingBinding.instance.imageCache.clear();
  });

  group('stars', () {
    test('about one per 90,000 square points, at least 140 apart, small and faint', () {
      const size = Size(1920, 900);
      final stars = skyFor(size, 1, 1);
      expect(stars.length, (size.width * size.height / starArea).round());
      for (final (i, s) in stars.indexed) {
        expect(s.radius, inInclusiveRange(0.6, 1.3));
        expect(s.alpha, inInclusiveRange(0.18, 0.45));
        expect(s.period, inInclusiveRange(6, 11));
        for (final t in [0.0, 1.7, 4.2]) {
          expect(s.alphaAt(t), inInclusiveRange(s.alpha * 0.7 - 1e-9, s.alpha * 1.3 + 1e-9));
        }
        for (final o in stars.take(i)) {
          expect((s.at - o.at).distance, greaterThanOrEqualTo(starsApart));
        }
      }
      // Seeded: the same sky each time, another for another seed.
      expect([for (final s in skyFor(size, 1, 1)) s.at], [for (final s in stars) s.at]);
      expect([for (final s in skyFor(size, 2, 1)) s.at], isNot([for (final s in stars) s.at]));
    });

    for (final (name, size, dpr, tv) in screens) {
      testWidgets('on a $name, under Home\'s last shelf and never under text', (tester) async {
        sized(tester, size, dpr, tv);
        await tester.pumpWidget(page([shelf('a', 0), shelf('b', 30)], sky: 1));
        await tester.pump();
        final sky = tester.getRect(find.byType(Sky));
        expect(sky.top, greaterThanOrEqualTo(tester.getRect(conveyorOf('b')).bottom - 0.5));
        final stars = starsIn(tester);
        expect(stars, isNotEmpty);
        for (final star in stars) {
          for (final r in textRects(tester)) {
            expect(r.inflate(starGlow + 2).contains(star), isFalse, reason: '$star under $r');
          }
        }
        // Half as many on a TV.
        final sky2 = tester.renderObject<RenderSky>(find.byType(Sky));
        final full = skyFor(sky2.size, 1, 1).length;
        expect(
          sky2.stars.length,
          tv ? (sky2.size.width * sky2.size.height / starArea * 0.5).round() : full,
        );
        await tester.pumpWidget(const SizedBox());
      });
    }

    testWidgets('an empty state keeps its stars clear of its words and button', (tester) async {
      sized(tester, const Size(1366, 768), 1, false);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                Expanded(
                  child: EmptyState(
                    icon: Icons.bookmark_border,
                    text: 'Nothing in My list yet.',
                    action: 'Browse films',
                    onAction: () {},
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Nothing in My list yet.'), findsOneWidget);
      expect(find.text('Browse films'), findsOneWidget);
      final stars = starsIn(tester);
      expect(stars.length, greaterThan(3));
      final content = [
        ...textRects(tester),
        tester.getRect(find.byType(Icon)),
        tester.getRect(find.byType(FilterButton)),
      ];
      for (final star in stars) {
        for (final r in content) {
          expect(r.inflate(starGlow + 2).contains(star), isFalse, reason: '$star under $r');
        }
      }
      await tester.tap(find.text('Browse films'));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('none on a phone, a tablet or a phone-narrow window', (tester) async {
      for (final (size, hand) in [
        (const Size(412, 915), true),
        (const Size(1280, 800), true),
        (const Size(600, 900), false),
      ]) {
        handheld = hand;
        sized(tester, size, 1, false);
        await tester.pumpWidget(
          MaterialApp(
            home: Column(
              children: [
                const Expanded(child: StarField(seed: 3, twinkle: true)),
                Expanded(
                  child: EmptyState(icon: Icons.search, text: 'Nothing found.'),
                ),
              ],
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));
        expect(starsIn(tester), isEmpty, reason: '$size');
        // The empty state's words still show.
        expect(find.text('Nothing found.'), findsOneWidget);
        await tester.pumpWidget(page([shelf('a', 0)], sky: 1));
        expect(find.byType(Sky), findsNothing);
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('a slow twinkle, still with less motion asked for', (tester) async {
      sized(tester, const Size(1366, 768), 1, false);
      for (final still in [false, true]) {
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => MediaQuery(
                data: MediaQuery.of(context).copyWith(disableAnimations: still),
                child: const StarField(seed: 4, twinkle: true),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 350));
        final sky = tester.renderObject<RenderSky>(find.byType(Sky));
        if (still) {
          expect(sky.time, isNull);
        } else {
          expect(sky.time, isNotNull);
          final t = sky.time!;
          await tester.pump(const Duration(milliseconds: 100));
          expect(sky.time, greaterThan(t));
        }
        await tester.pumpWidget(const SizedBox());
      }
    });

    test('beside a hero only where the window is wider than the page', () {
      expect(heroMargins(const Size(1366, 768)), isEmpty);
      expect(heroMargins(const Size(1728, 1080)), isEmpty);
      const wide = Size(2560, 1080);
      final margins = heroMargins(wide);
      expect(margins, hasLength(2));
      final g = gutter(wide.width);
      for (final (left, width) in margins) {
        // Clear of the hero's poster and words, which run from g to the width less g.
        expect(
          left + width <= g - Space.s6 + 0.01 || left >= wide.width - g + Space.s6 - 0.01,
          isTrue,
        );
      }
    });
  });
}
