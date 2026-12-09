// Home's shelves and their colour trails: every shelf but Continue watching moves, on a phone and
// a computer alike, and every shelf (Continue watching too) has a trail drawn from its posters,
// laid under the page where the shelf is, shelves that arrive late included.
import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watcher/data/catalogue.dart' as data;
import 'package:watcher/design/tokens.dart';
import 'package:watcher/home/conveyor.dart';
import 'package:watcher/home/home_page.dart' show homeShelves;
import 'package:watcher/home/shelves.dart';
import 'package:watcher/home/widgets.dart' show PosterCard;
import 'package:watcher/player/mini_player.dart';
import 'package:watcher/shell/router.dart';

data.Title film(int i) => data.Title(
  slug: 'film-$i',
  title: 'Film $i',
  year: 2000,
  type: 'movie',
  genres: const [],
  runtime: 90,
  episodes: null,
  director: const ['Someone'],
  cast: const [],
  poster: 'poster$i',
);

ui.Image picture() {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawRect(const Rect.fromLTWH(0, 0, 4, 6), Paint()..color = Colors.orange);
  final p = recorder.endRecording();
  final image = p.toImageSync(4, 6);
  p.dispose();
  return image;
}

// The posters of films [from] to [to] at [pixels] wide, decoded now, or once [later] completes:
// the same picture a card shows, as the image cache holds it.
void posters(int from, int to, int pixels, {Completer<void>? later}) {
  for (var i = from; i < to; i++) {
    late Object key;
    TrailPosters.providerOf(
      film(i).poster!,
      pixels,
    ).obtainKey(ImageConfiguration.empty).then((k) => key = k);
    final image = picture();
    PaintingBinding.instance.imageCache.putIfAbsent(
      key,
      () => OneFrameImageStreamCompleter(
        later == null
            ? SynchronousFuture(ImageInfo(image: image))
            : later.future.then((_) => ImageInfo(image: image)),
      ),
    );
  }
}

List<data.Title> films(int from, [int count = 30]) => [
  for (var i = from; i < from + count; i++) film(i),
];

data.Shelf shelf(String id, int from) =>
    data.Shelf(title: id, href: null, id: id, rows: films(from));

// Home's shelves, as Home makes them: your own first, then the catalogue's.
List<data.Shelf> home() => homeShelves(
  seed: film(999),
  like: films(0),
  fresh: films(30),
  directors: films(60),
  home: data.HomePageData([shelf('popular', 100)], [shelf('drama', 130), shelf('comedy', 160)]),
);

const stillWidth = 120.0;

// Continue watching's still row, as ContinueShelf lays it out: a heading, then cards in a row a
// finger scrolls sideways.
Widget continueRow(List<data.Title> movies) => Trailed(
  id: 'continue',
  builder: (trail) => StillTrail(
    trail: trail,
    movies: movies,
    pixels: stillWidth.round(),
    builder: (context, keyOf) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Continue watching'),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              for (final (i, m) in movies.indexed) ...[
                if (i > 0) const SizedBox(width: Space.s5),
                SizedBox(
                  key: keyOf(i),
                  width: stillWidth,
                  child: Column(
                    children: [
                      const AspectRatio(
                        aspectRatio: 2 / 3,
                        child: ColoredBox(color: Colors.grey),
                      ),
                      Text(m.title),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    ),
  ),
);

Widget page(List<data.Shelf> shelves, {List<data.Title>? watching}) => MaterialApp(
  home: CustomScrollView(
    slivers: [
      SliverToBoxAdapter(
        child: MovingShelves(
          head: const SizedBox(height: 40),
          router: AppRouter(),
          shelves: shelves,
          between: [if (watching != null) continueRow(watching)],
        ),
      ),
    ],
  ),
);

Future<void> sized(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Future<void> frames(WidgetTester tester, [int n = 6]) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

// Each trail's band, where it's laid under the page.
Rect bandOf(WidgetTester tester, Trail trail) =>
    tester.getRect(find.byWidgetPredicate((w) => w is TrailView && identical(w.trail, trail)));

// A trail drawn from its posters, laid over [part]: from 0.8 of its height above it to 1.8 below.
void drawnAt(WidgetTester tester, Trail trail, Finder part, String what) {
  expect(trail.draws, greaterThan(0), reason: '$what: no trail drawn');
  expect(trail.shown, isNotNull, reason: '$what: nothing shown');
  expect(trail.inked, greaterThan(0), reason: '$what: drawn without its posters');
  final at = tester.getRect(part);
  final band = bandOf(tester, trail);
  expect(band.top, closeTo(at.top - at.height * 0.8, 0.5), reason: '$what: trail not at it');
  expect(band.height, closeTo(at.height * 2.6, 0.5), reason: '$what: trail not its height');
}

Finder conveyorOf(String id) =>
    find.byWidgetPredicate((w) => w is Conveyor && (w.shelf.id ?? w.shelf.title) == id);

void main() {
  setUp(() {
    forgetShelves();
    PaintingBinding.instance.imageCache.clear();
  });
  tearDown(MiniPlayer.shared.close);

  for (final (name, size) in [
    ('a phone', const Size(412, 2400)),
    ('a computer', const Size(1366, 3200)),
  ]) {
    testWidgets('on $name every Home shelf but Continue watching moves, each with its trail', (
      tester,
    ) async {
      await sized(tester, size);
      posters(0, 200, cardWidth(size.width).round());
      posters(500, 505, stillWidth.round());
      final shelves = home();
      await tester.pumpWidget(page(shelves, watching: films(500, 5)));
      await frames(tester);
      // Your own shelves too, first: Because you watched, New on Watcher, directors you like.
      final moving = tester.widgetList<Conveyor>(find.byType(Conveyor)).toList();
      expect([for (final c in moving) c.shelf.title], [for (final s in shelves) s.title]);
      expect(moving.first.shelf.title, 'Because you watched Film 999');
      expect(
        find.ancestor(of: find.text('Continue watching'), matching: find.byType(Conveyor)),
        findsNothing,
        reason: 'Continue watching stays still',
      );
      for (final c in moving) {
        drawnAt(tester, c.trail, find.byWidget(c), c.shelf.title);
      }
      final still = tester.widget<StillTrail>(find.byType(StillTrail));
      drawnAt(tester, still.trail!, find.byType(StillTrail), 'Continue watching');
      expect(still.trail!.inked, 5);
      if (size.width <= phoneWidth) {
        // One card size for every moving shelf, the first card whole at the page's edge: the
        // fade at the shelf's end stops where the cards start.
        expect(shelfFade(size) * size.width, lessThanOrEqualTo(gutter(size.width) + 0.01));
        expect(edge(size.width), gutter(size.width));
        for (final c in moving) {
          final cards = find.descendant(of: find.byWidget(c), matching: find.byType(PosterCard));
          expect(tester.getSize(cards.first).width, cardWidth(size.width));
          final left = [
            for (final e in cards.evaluate()) tester.getTopLeft(find.byWidget(e.widget)).dx,
          ];
          final firstOnScreen = left.where((x) => x >= 0).reduce((a, b) => a < b ? a : b);
          if (c.direction > 0) {
            expect(firstOnScreen, closeTo(gutter(size.width), 5), reason: c.shelf.title);
          }
        }
      }
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('shelves that arrive after the first frame get their trails where they are', (
    tester,
  ) async {
    await sized(tester, const Size(1366, 2400));
    final px = cardWidth(1366).round();
    final later = Completer<void>();
    // Your own shelves' posters still on their way; the catalogue's already decoded.
    posters(0, 60, px, later: later);
    posters(100, 300, px);
    final theirs = [shelf('popular', 100), shelf('drama', 130), shelf('comedy', 160)];
    await tester.pumpWidget(page(theirs));
    await frames(tester);
    // The whole catalogue read: your own arrive above the catalogue's, Continue watching too.
    posters(500, 503, stillWidth.round(), later: later);
    await tester.pumpWidget(
      page([shelf('like', 0), shelf('new', 30), ...theirs], watching: films(500, 3)),
    );
    await frames(tester);
    later.complete();
    await frames(tester);
    for (final id in ['like', 'new', 'popular', 'drama', 'comedy']) {
      final c = tester.widget<Conveyor>(conveyorOf(id));
      drawnAt(tester, c.trail, conveyorOf(id), id);
    }
    drawnAt(
      tester,
      tester.widget<StillTrail>(find.byType(StillTrail)).trail!,
      find.byType(StillTrail),
      'Continue watching',
    );

    // A film in the mini player: Because you watched now starts from it, a new shelf, which
    // draws its trail though the shelves stand still under the box.
    MiniPlayer.shared.dock(Uri.parse('/watch/film-200'));
    await tester.pump();
    await tester.pumpWidget(
      page([shelf('like:film-200', 200), shelf('new', 30), ...theirs], watching: films(500, 3)),
    );
    await frames(tester);
    final fresh = tester.widget<Conveyor>(conveyorOf('like:film-200'));
    drawnAt(tester, fresh.trail, conveyorOf('like:film-200'), 'a shelf under the mini player');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Continue watching\'s trail is drawn again as its cards change, and scrolls along', (
    tester,
  ) async {
    await sized(tester, const Size(412, 1600));
    posters(500, 510, stillWidth.round());
    await tester.pumpWidget(page(const [], watching: films(500, 3)));
    await frames(tester);
    final trail = tester.widget<StillTrail>(find.byType(StillTrail)).trail!;
    expect(trail.inked, 3);
    final drawn = trail.draws;
    // Nothing changed: nothing drawn again.
    await tester.pumpWidget(page(const [], watching: films(500, 3)));
    await frames(tester);
    expect(trail.draws, drawn);
    // A film started: one card more.
    await tester.pumpWidget(page(const [], watching: films(500, 6)));
    await frames(tester);
    expect(trail.draws, greaterThan(drawn));
    expect(trail.inked, 6);
    drawnAt(tester, trail, find.byType(StillTrail), 'Continue watching');
    // Scrolled sideways by a finger, the trail goes with the cards.
    await tester.drag(find.text('Film 501'), const Offset(-200, 0));
    await tester.pump();
    expect(trail.shift.value, lessThan(-100));
    await tester.pumpWidget(const SizedBox());
  });
}
