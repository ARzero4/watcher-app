// Home's moving shelves, as fixed on 19 Dec (docs/audit-2026-12-19.md): the trail keeps the
// posters that just went, reaches past what may slide into view, is drawn again as the window's
// width changes and as a fling nears its band's end, and moves with the cards in the same frame;
// a TV's shelves fetch their posters once, at their own width; a title shows on one shelf only
// after Back; a card going off-screen moves nothing in view; a shelf going round fetches its next
// posters ahead; and a focused first card comes out of the fade.
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watcher/data/catalogue.dart' as data;
import 'package:watcher/home/conveyor.dart';
import 'package:watcher/home/for_you.dart' show eachInPieces;
import 'package:watcher/home/poster_options.dart' show posterOptionsOpen;
import 'package:watcher/home/shelves.dart';
import 'package:watcher/home/widgets.dart' show PosterCard, posterPixels;
import 'package:watcher/shell/router.dart';

data.Title film(int i, {bool poster = true}) => data.Title(
  slug: 'film-$i',
  title: 'Film $i',
  year: 2000,
  type: 'movie',
  genres: const [],
  runtime: 90,
  episodes: null,
  director: const ['Someone'],
  cast: const [],
  poster: poster ? 'poster$i' : null,
);

ui.Image picture() {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawRect(const Rect.fromLTWH(0, 0, 4, 6), Paint()..color = Colors.orange);
  final p = recorder.endRecording();
  final image = p.toImageSync(4, 6);
  p.dispose();
  return image;
}

Object keyOf(int i, int pixels) {
  late Object key;
  TrailPosters.providerOf(
    film(i).poster!,
    pixels,
  ).obtainKey(ImageConfiguration.empty).then((k) => key = k);
  return key;
}

// The posters of films [from] to [to] at [pixels] wide, decoded now, as the image cache holds a
// card's picture.
void posters(int from, int to, int pixels) {
  for (var i = from; i < to; i++) {
    final image = picture();
    PaintingBinding.instance.imageCache.putIfAbsent(
      keyOf(i, pixels),
      () => OneFrameImageStreamCompleter(SynchronousFuture(ImageInfo(image: image))),
    );
  }
}

void sized(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Future<void> run(WidgetTester tester, int frames) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

Widget shelfOf(
  List<data.Title> rows,
  Trail trail, {
  bool bleed = false,
  int direction = 1,
  double side = 0,
  bool Function(String)? hide,
}) => MaterialApp(
  home: Scaffold(
    body: SingleChildScrollView(
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: side),
        child: Conveyor(
          shelf: data.Shelf(title: 'Shelf', href: null, rows: rows, id: 'shelf'),
          seen: {},
          hide: hide,
          direction: direction,
          bleed: bleed,
          trail: trail,
          onOpen: (_) {},
          onHead: null,
        ),
      ),
    ),
  ),
);

// Every card on the shelf by its title, where it is now.
Map<String, double> places(WidgetTester tester) => {
  for (final e in find.byType(PosterCard).evaluate())
    (e.widget as PosterCard).movie.slug: tester.getTopLeft(find.byWidget(e.widget)).dx,
};

Future<Uint8List> bytesOf(WidgetTester tester, ui.Image image) async {
  late Uint8List out;
  await tester.runAsync(() async {
    out = (await image.toByteData())!.buffer.asUint8List();
  });
  return out;
}

void main() {
  setUp(() {
    forgetShelves();
    PaintingBinding.instance.imageCache.clear();
  });

  testWidgets('the posters of cards that just went stay in the trail until out of its reach', (
    tester,
  ) async {
    sized(tester, const Size(1280, 720));
    posters(0, 60, posterPixels(cardWidth(1280), 1));
    final trail = Trail();
    addTearDown(trail.dispose);
    await tester.pumpWidget(shelfOf([for (var i = 0; i < 60; i++) film(i)], trail));
    await run(tester, 2);
    final first = places(tester).keys.toSet();
    expect(trail.inked, first.length, reason: 'nothing gone yet');
    // Until the first card has gone and the trail is drawn again.
    for (var n = 0; n < 2000 && places(tester).keys.toSet().containsAll(first); n++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await run(tester, 30);
    final gone = first.difference(places(tester).keys.toSet());
    expect(gone, isNotEmpty);
    expect(trail.inked, greaterThan(places(tester).length), reason: 'the card that went is in it');
    final state = tester.state<State<Conveyor>>(find.byType(Conveyor));
    expect(postersOf(state).held, containsAll(gone), reason: 'its poster kept');
    // A minute on: only the few nearest the end are kept, not every card that went.
    for (var n = 0; n < 1200; n++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(trail.inked - places(tester).length, inInclusiveRange(1, 5));
    expect(postersOf(state).held.length, lessThanOrEqualTo(places(tester).length + 5 + 2));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a still poster glow does not fill the empty side of the row', (
    tester,
  ) async {
    final trail = Trail();
    addTearDown(trail.dispose);
    final image = picture();
    addTearDown(image.dispose);
    trail.draw(const Size(800, 400), [
      (image, const Rect.fromLTWH(100, 80, 120, 180)),
    ], still: true);
    final shown = trail.shown!;
    final bytes = await bytesOf(tester, shown);
    int alpha(int x, int y) => bytes[(y * shown.width + x) * 4 + 3];
    expect(
      alpha(8, 17),
      greaterThan(20),
      reason: 'visible halo left of poster',
    );
    expect(
      alpha(23, 17),
      greaterThan(20),
      reason: 'visible halo right of poster',
    );
    expect(alpha(30, 17), lessThan(4), reason: 'glow stays near poster');
    expect(alpha(45, 17), lessThan(4), reason: 'no long red trail');
  });

  testWidgets('a moving poster keeps a visible but short directional trail', (
    tester,
  ) async {
    final trail = Trail();
    addTearDown(trail.dispose);
    final image = picture();
    addTearDown(image.dispose);
    trail.draw(const Size(800, 400), [
      (image, const Rect.fromLTWH(100, 80, 120, 180)),
    ]);
    final shown = trail.shown!;
    final bytes = await bytesOf(tester, shown);
    int alpha(int x, int y) => bytes[(y * shown.width + x) * 4 + 3];
    expect(
      alpha(23, 17),
      greaterThan(20),
      reason: 'visible trail beyond poster',
    );
    expect(alpha(35, 17), lessThan(4), reason: 'no distant glow');
    trail.draw(const Size(800, 400), [
      (image, const Rect.fromLTWH(100, 80, 120, 180)),
    ], direction: -1);
    final reversed = trail.shown!;
    final reversedBytes = await bytesOf(tester, reversed);
    int reversedAlpha(int x, int y) => reversedBytes[(y * reversed.width + x) * 4 + 3];
    expect(reversedAlpha(8, 17), greaterThan(20), reason: 'visible when moving the other way');
    // This sample is 100px from the poster, but only 70px from the last copy:
    // check farther away in the reverse direction with enough room on the band.
    trail.draw(const Size(800, 400), [
      (image, const Rect.fromLTWH(300, 80, 120, 180)),
    ], direction: -1);
    final centered = trail.shown!;
    final centeredBytes = await bytesOf(tester, centered);
    int centeredAlpha(int x, int y) => centeredBytes[(y * centered.width + x) * 4 + 3];
    expect(centeredAlpha(15, 17), lessThan(4), reason: 'no distant glow in reverse');
  });

  testWidgets('the band reaches past what may slide into view, its blurred end out of sight', (
    tester,
  ) async {
    sized(tester, const Size(1280, 720));
    final shelf = Trail();
    addTearDown(shelf.dispose);
    await tester.pumpWidget(shelfOf([for (var i = 0; i < 40; i++) film(i, poster: false)], shelf));
    await run(tester, 2);
    final pad = shelf.pad, room = shelf.room;
    expect(room, greaterThan(cardWidth(1280)), reason: 'slides at least a card');
    // A band as the shelf's, laid all along with posters: what may come into view is as strong
    // as its middle, though the band's very ends fade.
    final size = Size(1280 + 2 * pad, 400);
    final trail = Trail();
    addTearDown(trail.dispose);
    final image = picture();
    addTearDown(image.dispose);
    trail.draw(
      size,
      [
        for (var x = -400.0; x < size.width + 400; x += 60)
          (image, Rect.fromLTWH(x, 100, 120, 180)),
      ],
      pad: pad,
      room: room,
    );
    final shown = trail.shown!;
    final bytes = await bytesOf(tester, shown);
    final row = (shown.height * 0.4).round();
    int alpha(int column) => bytes[(row * shown.width + column) * 4 + 3];
    final middle = alpha(shown.width ~/ 2);
    expect(middle, greaterThan(50));
    // The blur (22 points' spread) fades the band's very ends where it's clipped (as drawn on a
    // device; the test's renderer leaves the composed blur unclipped): the band reaches well
    // past the room it slides in, so that fade never comes into view.
    expect(pad - room, greaterThanOrEqualTo(2 * 22));
    // The outermost columns that can slide into view, either side.
    final reach = ((pad - room) / 10).floor();
    for (final column in [reach, shown.width - 1 - reach]) {
      expect(alpha(column), greaterThanOrEqualTo(middle * 0.9), reason: 'column $column');
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a fast fling never outruns the trail, which moves with the cards each frame', (
    tester,
  ) async {
    sized(tester, const Size(412, 900));
    final trail = Trail();
    addTearDown(trail.dispose);
    await tester.pumpWidget(shelfOf([for (var i = 0; i < 200; i++) film(i, poster: false)], trail));
    await run(tester, 4);
    await tester.fling(find.byType(Conveyor), const Offset(-300, 0), 6000);
    final title = find.byType(PosterCard);
    var lagged = 0, checked = 0;
    for (var i = 0; i < 60; i++) {
      final slug = (tester.widget<PosterCard>(title.at(3))).movie.slug;
      final before = places(tester)[slug]!;
      final shift = trail.shift.value, draws = trail.draws;
      await tester.pump(const Duration(milliseconds: 16));
      expect(trail.shift.value.abs(), lessThanOrEqualTo(trail.room), reason: 'bare at $i');
      final now = places(tester)[slug];
      if (now == null || trail.draws != draws) continue;
      checked++;
      if (((now - before) - (trail.shift.value - shift)).abs() > 0.01) lagged++;
    }
    expect(checked, greaterThan(10));
    expect(lagged, 0, reason: 'the trail a frame behind the cards');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the trail is drawn again when the width changes, the cards\' size the same', (
    tester,
  ) async {
    sized(tester, const Size(400, 900));
    final trail = Trail();
    addTearDown(trail.dispose);
    await tester.pumpWidget(shelfOf([for (var i = 0; i < 40; i++) film(i, poster: false)], trail));
    await run(tester, 30);
    expect(cardWidth(400), cardWidth(480));
    final draws = trail.draws;
    sized(tester, const Size(480, 900));
    await run(tester, 30);
    expect(trail.draws, greaterThan(draws));
    expect(trail.shown!.width, ((480 + 2 * trail.pad) / 10).round());
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a shelf inside a TV\'s margin fetches its posters once, at its own width', (
    tester,
  ) async {
    sized(tester, const Size(1600, 720));
    const side = 64.0;
    final inner = posterPixels(cardWidth(1600 - 2 * side), 1);
    final outer = posterPixels(cardWidth(1600), 1);
    expect(inner, isNot(outer));
    posters(0, 40, inner);
    final trail = Trail();
    addTearDown(trail.dispose);
    await tester.pumpWidget(shelfOf([for (var i = 0; i < 40; i++) film(i)], trail, side: side));
    await run(tester, 2);
    final cache = PaintingBinding.instance.imageCache;
    for (var i = 0; i < 40; i++) {
      expect(cache.containsKey(keyOf(i, outer)), isFalse, reason: 'film $i at the screen\'s width');
    }
    expect(trail.inked, greaterThan(0));
    await tester.pumpWidget(const SizedBox());
  });

  test('posters are decoded at widths in steps, not at every width a window passes through', () {
    expect(posterPixels(150, 1), 192);
    expect(posterPixels(128, 1), 128);
    expect(posterPixels(129, 1), 192);
    expect({for (var w = 130.0; w <= 191; w += 0.5) posterPixels(w, 1)}, {192});
    expect(posterPixels(147, 2.75), 448);
  });

  test('the catalogue read in pieces still reads every title, in order', () async {
    final seen = <String>[];
    final rows = [for (var i = 0; i < 1000; i++) film(i)];
    expect(await eachInPieces(rows, (m) => seen.add(m.slug)), isTrue);
    expect(seen, [for (final m in rows) m.slug]);
  });

  testWidgets('back on Home, a title shows on one shelf only', (tester) async {
    sized(tester, const Size(1280, 2400));
    data.Shelf shelf(String id, Iterable<int> films) => data.Shelf(
      title: id,
      href: null,
      id: id,
      rows: [for (final i in films) film(i, poster: false)],
    );
    Widget page(List<data.Shelf> shelves) => MaterialApp(
      home: CustomScrollView(
        slivers: [
          MovingShelves(head: const SizedBox(height: 10), router: AppRouter(), shelves: shelves),
        ],
      ),
    );
    final a = shelf('a', [for (var i = 0; i < 30; i++) i]);
    final c = shelf('c', [for (var i = 100; i < 130; i++) i]);
    await tester.pumpWidget(page([a, c]));
    await run(tester, 2);
    await tester.pumpWidget(const SizedBox());
    // Back: a new shelf between them, with the titles the lower one shows among its own.
    final b = shelf('b', [for (var i = 100; i < 160; i++) i]);
    await tester.pumpWidget(page([a, b, c]));
    await run(tester, 2);
    final on = <String, String>{};
    for (final conveyor in find.byType(Conveyor).evaluate()) {
      final id = (conveyor.widget as Conveyor).shelf.id!;
      for (final card
          in find
              .descendant(of: find.byWidget(conveyor.widget), matching: find.byType(PosterCard))
              .evaluate()) {
        final slug = (card.widget as PosterCard).movie.slug;
        expect(on[slug], isNull, reason: '$slug on ${on[slug]} and $id');
        on[slug] = id;
      }
    }
    expect(on.values.toSet(), {'a', 'b', 'c'});
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a card going from before the first in view moves none of those in view', (
    tester,
  ) async {
    sized(tester, const Size(1280, 720));
    final trail = Trail();
    addTearDown(trail.dispose);
    addTearDown(() => posterOptionsOpen.value = false);
    final down = <String>{};
    final rows = [for (var i = 0; i < 40; i++) film(i, poster: false)];
    Widget shelf() => shelfOf(rows, trail, bleed: true, hide: down.contains);
    await tester.pumpWidget(shelf());
    final w = cardWidth(1280);
    // Until the first card is wholly off the window's edge.
    for (var n = 0; n < 2000; n++) {
      await tester.pump(const Duration(milliseconds: 16));
      if (places(tester).values.reduce(min) + w <= -1) break;
    }
    posterOptionsOpen.value = true;
    await run(tester, 2);
    final before = places(tester);
    final off = before.entries.firstWhere((e) => e.value + w <= 0).key;
    down.add(off);
    await tester.pumpWidget(shelf());
    await tester.pump(const Duration(milliseconds: 16));
    final after = places(tester);
    expect(after.containsKey(off), isFalse);
    for (final MapEntry(:key, :value) in before.entries) {
      if (key == off || value + w <= 0 || value >= 1280) continue;
      expect(after[key], closeTo(value, 0.01), reason: key);
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a shelf going round its titles fetches the next ones\' posters ahead', (
    tester,
  ) async {
    sized(tester, const Size(1280, 720));
    posters(0, 14, posterPixels(cardWidth(1280), 1));
    final trail = Trail();
    addTearDown(trail.dispose);
    await tester.pumpWidget(shelfOf([for (var i = 0; i < 14; i++) film(i)], trail));
    // Two minutes at its own speed: far past the end of 14 titles.
    for (var n = 0; n < 1200; n++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    final state = tester.state<State<Conveyor>>(find.byType(Conveyor));
    final (:ahead, :held) = postersOf(state);
    expect(ahead, isNotEmpty, reason: 'nothing fetched ahead once going round');
    expect(held, containsAll(ahead), reason: 'fetched ahead, then let go');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a focused first card on an edge-to-edge shelf comes out onto the margin', (
    tester,
  ) async {
    sized(tester, const Size(1280, 720));
    final trail = Trail();
    addTearDown(trail.dispose);
    await tester.pumpWidget(
      shelfOf([for (var i = 0; i < 40; i++) film(i, poster: false)], trail, bleed: true),
    );
    await run(tester, 2);
    final first = places(tester).entries.reduce((a, b) => a.value < b.value ? a : b).key;
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await run(tester, 60);
    final focus = FocusManager.instance.primaryFocus!;
    final card = find.ancestor(
      of: find.byWidget(focus.context!.widget),
      matching: find.byType(PosterCard),
    );
    expect(tester.widget<PosterCard>(card.first).movie.slug, first);
    expect(focus.rect.left, greaterThanOrEqualTo(shelfMargin(1280) - 0.5));
    await tester.pumpWidget(const SizedBox());
  });
}
