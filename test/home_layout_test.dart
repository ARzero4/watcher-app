// Home's layout on a computer and a TV (1366x768, 1920x1080, a TV's 960x540 at 2x): moving
// shelves start on their headings' left edge whichever way they move, a short window keeps 72
// between shelves, a poster pointed at grows a little with a soft ring, the first arrow press
// lands on the page rather than the window's buttons, and a still row's trail draws nothing once
// the row has gone. Stars: far apart, never under text, half as many on a TV, none on phones,
// still with less motion asked for.
import 'dart:async';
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

data.Title film(int i, {String? poster}) => data.Title(
  slug: 'film-$i',
  title: 'Film $i',
  year: 2000,
  type: 'movie',
  genres: const [],
  runtime: 90,
  episodes: null,
  director: const ['Someone'],
  cast: const [],
  poster: poster,
);

List<data.Title> films(int from, [int count = 30]) => [
  for (var i = from; i < from + count; i++) film(i),
];

data.Shelf shelf(String id, int from) =>
    data.Shelf(title: 'Shelf $id', href: null, id: id, rows: films(from));

// Still, as with less motion asked for, so the shelves stay where they start.
Widget page(List<data.Shelf> shelves, {int? sky, bool still = true}) => MaterialApp(
  home: Builder(
    builder: (context) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: still),
      child: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: MovingShelves(
              head: const SizedBox(height: 40),
              router: AppRouter(),
              shelves: shelves,
              sky: sky,
            ),
          ),
        ],
      ),
    ),
  ),
);

const screens = [
  ('laptop', Size(1366, 768), 1.0, false),
  ('desktop', Size(1920, 1080), 1.0, false),
  ('TV', Size(960, 540), 2.0, true),
];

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

  for (final (name, size, dpr, tv) in screens) {
    testWidgets('on a $name, the space between shelves', (tester) async {
      sized(tester, size, dpr, tv);
      await tester.pumpWidget(page([shelf('a', 0), shelf('b', 30)]));
      await tester.pump();
      // The lowest line under the first shelf's posters, and the next heading's top.
      final under = [
        for (final e
            in find.descendant(of: conveyorOf('a'), matching: find.byType(Text)).evaluate())
          if ((e.widget as Text).data != 'Shelf a')
            tester.getBottomLeft(find.byWidget(e.widget)).dy,
      ].reduce((a, b) => a > b ? a : b);
      final next = tester.getTopLeft(find.text('Shelf b')).dy;
      if (size.height <= 800) {
        expect(next - under, moreOrLessEquals(72, epsilon: 1));
      } else {
        expect(next - under, greaterThan(96));
      }
      expect(shelfGap(size), size.height <= 800 ? 72 : Space.s24);
    });
  }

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
