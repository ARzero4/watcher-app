import 'dart:math';

// A moving shelf can be pushed by hand, forwards and back, without losing or repeating titles.
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/access/access_screen.dart';
import 'package:watcher/data/catalogue.dart' as data;
import 'package:watcher/design/tap.dart' show touchDevice;
import 'package:watcher/home/conveyor.dart';
import 'package:watcher/home/poster_options.dart' show posterOptionsOpen;
import 'package:watcher/home/shelves.dart';
import 'package:watcher/home/widgets.dart' show PosterCard;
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
  poster: null,
);

Widget shelfOf(
  int count,
  Trail trail, {
  ValueChanged<data.Title>? onOpen,
  bool bleed = false,
  int direction = 1,
}) => MaterialApp(
  home: Scaffold(
    body: SingleChildScrollView(
      child: Conveyor(
        shelf: data.Shelf(
          title: 'Shelf',
          href: null,
          rows: [for (var i = 0; i < count; i++) film(i)],
        ),
        seen: {},
        direction: direction,
        bleed: bleed,
        trail: trail,
        onOpen: onOpen ?? (_) {},
        onHead: null,
      ),
    ),
  ),
);

Set<String> shownTitles(WidgetTester tester) => tester
    .widgetList<Text>(find.byType(Text))
    .map((t) => t.data)
    .whereType<String>()
    .where((t) => t.startsWith('Film'))
    .toSet();

void main() {
  setUp(forgetShelves);

  testWidgets('the eye shows and hides a password', (tester) async {
    final text = TextEditingController(text: 'correct horse');
    addTearDown(text.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AccessField(
            label: 'Password',
            controller: text,
            limit: 200,
            secret: true,
            onSubmit: () {},
          ),
        ),
      ),
    );
    bool hidden() => tester.widget<TextField>(find.byType(TextField)).obscureText;
    expect(hidden(), isTrue);
    await tester.tap(find.bySemanticsLabel('Show password'));
    await tester.pump();
    expect(hidden(), isFalse);
    await tester.tap(find.bySemanticsLabel('Hide password'));
    await tester.pump();
    expect(hidden(), isTrue);
  });

  testWidgets('dragging moves a shelf both ways, and a tap still opens a card', (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final trail = Trail();
    addTearDown(trail.dispose);
    data.Title? opened;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: Conveyor(
              shelf: data.Shelf(
                title: 'Shelf',
                href: null,
                rows: [for (var i = 0; i < 40; i++) film(i)],
              ),
              seen: {},
              direction: 1,
              trail: trail,
              onOpen: (m) => opened = m,
              onHead: null,
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 16));

    final shelf = find.byType(Conveyor);
    double xOf(Finder f) => tester.getTopLeft(f).dx;
    final titles = find.byType(Text);
    final first = tester.widgetList<Text>(titles).map((t) => t.data).whereType<String>().toSet();

    await tester.drag(shelf, const Offset(-900, 0));
    await tester.pump(const Duration(milliseconds: 16));
    final moved = tester.widgetList<Text>(titles).map((t) => t.data).whereType<String>().toSet();
    expect(moved.difference(first), isNotEmpty, reason: 'new titles came in');

    final names = moved.where((t) => t.startsWith('Film')).toList();
    final card = find.text(names[names.length ~/ 2]).first;
    final before = xOf(card);
    await tester.drag(shelf, const Offset(120, 0));
    await tester.pump(const Duration(milliseconds: 16));
    expect(xOf(card), greaterThan(before), reason: 'dragging right moves it back');

    await tester.drag(shelf, const Offset(1600, 0));
    await tester.pump(const Duration(milliseconds: 16));
    final back = tester.widgetList<Text>(titles).map((t) => t.data).whereType<String>().toSet();
    expect(back.intersection(first), isNotEmpty, reason: 'earlier titles came back');

    final shown = back.where((t) => t.startsWith('Film')).toList();
    await tester.tap(find.text(shown[shown.length ~/ 2]).first);
    await tester.pump(const Duration(milliseconds: 16));
    expect(opened?.title, shown[shown.length ~/ 2], reason: 'a click still opens a card');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the trail is drawn once as the cards change, and slides along in between', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final trail = Trail();
    addTearDown(trail.dispose);
    await tester.pumpWidget(shelfOf(40, trail));
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 16));
    final first = trail.draws;
    expect(first, greaterThan(0));
    // Two seconds moving at its own speed: no card has left yet, so nothing is drawn again; the
    // picture only moves, with the posters.
    for (var i = 0; i < 120; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(trail.draws, first);
    expect(trail.shift.value, lessThan(-30));
    // Blurred and faded at its top and bottom: nothing at the very top, a band wider than the
    // window so the slide never shows its end.
    expect(trail.pad, greaterThan(100));
    late List<int> shown;
    await tester.runAsync(() async {
      shown = (await trail.shown!.toByteData())!.buffer.asUint8List();
    });
    expect(shown[3], 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a shelf with nothing to show asks for no frames', (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final trail = Trail();
    addTearDown(trail.dispose);
    await tester.pumpWidget(shelfOf(0, trail));
    await tester.pump(const Duration(milliseconds: 16));
    expect(tester.binding.hasScheduledFrame, isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a title given a thumbs down, or gone from the list, leaves the shelf at once', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final trail = Trail();
    addTearDown(trail.dispose);
    final down = <String>{};
    var rows = [for (var i = 0; i < 40; i++) film(i)];
    Widget shelf() => MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: Conveyor(
            shelf: data.Shelf(title: 'Shelf', href: null, rows: rows),
            seen: {},
            hide: (slug) => down.contains(slug),
            direction: 1,
            trail: trail,
            onOpen: (_) {},
            onHead: null,
          ),
        ),
      ),
    );
    await tester.pumpWidget(shelf());
    await tester.pump(const Duration(milliseconds: 16));
    final shown = shownTitles(tester).toList();
    down.add('film-${shown.first.split(' ').last}');
    await tester.pumpWidget(shelf());
    await tester.pump(const Duration(milliseconds: 16));
    expect(shownTitles(tester), isNot(contains(shown.first)));
    // Its list changed: a title no longer in it goes too, and the shelf fills up again.
    final gone = shown[1];
    rows = [
      for (final m in rows)
        if (m.title != gone) m,
    ];
    await tester.pumpWidget(shelf());
    await tester.pump(const Duration(milliseconds: 16));
    expect(shownTitles(tester), isNot(contains(gone)));
    expect(shownTitles(tester).length, greaterThanOrEqualTo(shown.length - 2));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('shelves keep their way of moving and their trails as shelves arrive above them', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1366, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    data.Shelf shelf(String id) => data.Shelf(
      title: id,
      href: null,
      id: id,
      rows: [for (var i = 0; i < 20; i++) film(id.hashCode % 1000 * 100 + i)],
    );
    Widget page(List<String> ids) => MaterialApp(
      home: CustomScrollView(
        slivers: [
          MovingShelves(
            head: const SizedBox(height: 10),
            router: AppRouter(),
            shelves: [for (final id in ids) shelf(id)],
          ),
        ],
      ),
    );
    Map<String, (int, Trail)> ways() => {
      for (final c in tester.widgetList<Conveyor>(find.byType(Conveyor)))
        c.shelf.id!: (c.direction, c.trail),
    };
    await tester.pumpWidget(page(['a', 'b', 'c']));
    await tester.pump(const Duration(milliseconds: 16));
    final before = ways();
    expect(before['a']!.$1, isNot(before['b']!.$1), reason: 'neighbours move apart');
    // Home's own shelves arrive above: the catalogue's keep their way and their trails.
    await tester.pumpWidget(page(['mine', 'new', 'a', 'b', 'c']));
    await tester.pump(const Duration(milliseconds: 16));
    final after = ways();
    for (final id in ['a', 'b', 'c']) {
      expect(after[id]!.$1, before[id]!.$1, reason: '$id turned round');
      expect(identical(after[id]!.$2, before[id]!.$2), isTrue, reason: '$id took another trail');
    }
    expect(after['new']!.$1, isNot(after['a']!.$1));
    // A shelf that goes takes its trail with it.
    await tester.pumpWidget(page(['a', 'c']));
    await tester.pump(const Duration(milliseconds: 16));
    expect(ways().keys, ['a', 'c']);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a card glides at an even pace, also as cards go out and come in', (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final trail = Trail();
    addTearDown(trail.dispose);
    await tester.pumpWidget(shelfOf(40, trail));
    // Up to speed first (it eases in).
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    // Followed frame by frame across several cards leaving: never a jump, never a stop.
    final steps = <double>[];
    for (final name in ['Film 2', 'Film 3', 'Film 4']) {
      final card = find.text(name);
      if (card.evaluate().isEmpty) continue;
      var x = tester.getTopLeft(card.last).dx;
      for (var i = 0; i < 400; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        if (card.evaluate().isEmpty) break;
        final now = tester.getTopLeft(card.last).dx;
        steps.add(now - x);
        x = now;
      }
    }
    expect(steps.length, greaterThan(300));
    // 26 px a second at 16 ms a frame: about 0.42 px, every frame, the same way.
    final pace = steps.map((s) => s.abs()).reduce(max);
    expect(pace, lessThan(1.0), reason: 'largest step ${steps.map((s) => s.abs()).reduce(max)}');
    expect(steps.where((s) => s == 0).length, lessThan(steps.length ~/ 20), reason: 'stood still');
    await tester.pumpWidget(const SizedBox());
  });

  // Home's shelves reach out to the window's edges, their first card's lead before 0: a card going
  // out once jumped every card on by that lead.
  for (final direction in [1, -1]) {
    testWidgets('an edge-to-edge shelf glides on as a card goes out (direction $direction)', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final trail = Trail();
      addTearDown(trail.dispose);
      await tester.pumpWidget(shelfOf(40, trail, bleed: true, direction: direction));
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      // Every card on the shelf, frame by frame, by its title: none ever leaps.
      Map<String, double> places() => {
        for (final e in find.byType(PosterCard).evaluate())
          (e.widget as PosterCard).movie.slug: tester.getTopLeft(find.byWidget(e.widget)).dx,
      };
      final steps = <double>[];
      var was = places();
      // Long enough for two cards to go out.
      for (var i = 0; i < 1000; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        final now = places();
        for (final slug in now.keys) {
          if (was[slug] case final x?) steps.add(now[slug]! - x);
        }
        was = now;
      }
      expect(steps.length, greaterThan(5000));
      final largest = steps.map((s) => s.abs()).reduce(max);
      expect(largest, lessThan(1.0), reason: 'largest step $largest');
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('a card sliding out rebuilds no other card on the shelf', (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final trail = Trail();
    addTearDown(trail.dispose);
    await tester.pumpWidget(shelfOf(40, trail));
    await tester.pump(const Duration(milliseconds: 16));
    Map<String, PosterCard> cards() => {
      for (final c in tester.widgetList<PosterCard>(find.byType(PosterCard))) c.movie.slug: c,
    };
    final before = cards();
    // Moving at its own speed until a card has gone and another come.
    for (var n = 0; n < 200 && cards().keys.toSet().containsAll(before.keys); n++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    final after = cards();
    final kept = before.keys.where(after.containsKey).toList();
    expect(kept.length, lessThan(before.length));
    expect(kept, isNotEmpty);
    for (final slug in kept) {
      expect(identical(before[slug], after[slug]), isTrue, reason: slug);
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a shelf that runs out of titles goes round them again, and never stops', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final trail = Trail();
    addTearDown(trail.dispose);
    await tester.pumpWidget(shelfOf(14, trail));
    await tester.pump(const Duration(milliseconds: 16));
    // Two minutes at its own speed: far past the end of 14 titles.
    for (var n = 0; n < 1200; n++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(shownTitles(tester), isNotEmpty);
    // Still moving by itself: a card shown now moves along.
    await tester.pump(const Duration(seconds: 3));
    final card = find.text(shownTitles(tester).first).first;
    final before = tester.getTopLeft(card).dx;
    for (var n = 0; n < 30; n++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(tester.getTopLeft(card).dx, lessThan(before));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a shelf with fewer titles than fit the screen still keeps moving', (tester) async {
    tester.view.physicalSize = const Size(1920, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final trail = Trail();
    addTearDown(trail.dispose);
    await tester.pumpWidget(shelfOf(4, trail));
    await tester.pump(const Duration(milliseconds: 16));
    final shelf = find.byType(Conveyor);
    await tester.drag(shelf, const Offset(-3000, 0));
    await tester.pump(const Duration(seconds: 1));
    expect(shownTitles(tester), hasLength(4));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a card reached with the keyboard slides into view, all along the shelf', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final trail = Trail();
    addTearDown(trail.dispose);
    await tester.pumpWidget(shelfOf(40, trail));
    await tester.pump(const Duration(milliseconds: 16));
    final first = shownTitles(tester);
    final reached = <String>{};
    for (var n = 0; n < 16; n++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      for (var f = 0; f < 40; f++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      final focus = FocusManager.instance.primaryFocus!;
      final rect = focus.rect;
      expect(rect.left, greaterThanOrEqualTo(0), reason: 'card ${n + 1} in view');
      expect(rect.right, lessThanOrEqualTo(1280), reason: 'card ${n + 1} in view');
      final title = tester
          .widgetList<Text>(
            find.descendant(of: find.byWidget(focus.context!.widget), matching: find.byType(Text)),
          )
          .map((t) => t.data)
          .whereType<String>()
          .firstWhere((t) => t.startsWith('Film'));
      reached.add(title);
    }
    expect(reached, hasLength(16));
    expect(reached.difference(first), isNotEmpty, reason: 'past the first screenful');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a shelf held still stops drawing once its trail has settled', (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final trail = Trail();
    addTearDown(trail.dispose);
    await tester.pumpWidget(shelfOf(40, trail));
    await tester.pump(const Duration(milliseconds: 16));
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    for (var f = 0; f < 20 * 15; f++) {
      await tester.pump(const Duration(milliseconds: 66));
    }
    expect(tester.binding.hasScheduledFrame, isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a shelf comes back where it was left, as Back finds it', (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final trail = Trail();
    addTearDown(trail.dispose);
    await tester.pumpWidget(shelfOf(40, trail));
    await tester.pump(const Duration(milliseconds: 16));
    await tester.drag(find.byType(Conveyor), const Offset(-900, 0));
    await tester.pump(const Duration(milliseconds: 16));
    final left = shownTitles(tester);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(shelfOf(40, trail));
    await tester.pump(const Duration(milliseconds: 16));
    expect(shownTitles(tester).intersection(left), hasLength(greaterThan(left.length - 2)));
    await tester.pumpWidget(const SizedBox());
  });

  group('a shelf brought back', () {
    Widget shelf(List<data.Title> rows, Set<String> seen, Trail trail, {int direction = 1}) =>
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: Conveyor(
                shelf: data.Shelf(title: 'Shelf', href: null, rows: rows, id: 'shelf'),
                seen: seen,
                direction: direction,
                trail: trail,
                onOpen: (_) {},
                onHead: null,
              ),
            ),
          ),
        );

    Future<Trail> setUpScreen(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final trail = Trail();
      addTearDown(trail.dispose);
      return trail;
    }

    testWidgets('with its list changed, it starts afresh with its own titles, not blank', (
      tester,
    ) async {
      final trail = await setUpScreen(tester);
      final seen = <String>{};
      final rows = [for (var i = 0; i < 5; i++) film(i)];
      await tester.pumpWidget(shelf(rows, seen, trail));
      await tester.pump(const Duration(milliseconds: 16));
      expect(shownTitles(tester), isNotEmpty);
      await tester.pumpWidget(const SizedBox());
      // A title gone from it (hidden, or a newer catalogue): it can't come back as it was.
      await tester.pumpWidget(shelf(rows.sublist(0, 4), seen, trail));
      await tester.pump(const Duration(milliseconds: 16));
      expect(shownTitles(tester), isNotEmpty);
      expect(shownTitles(tester).every((t) => t != 'Film 4'), isTrue);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('with other titles in a list as long (another country), it shows those', (
      tester,
    ) async {
      final trail = await setUpScreen(tester);
      final seen = <String>{};
      await tester.pumpWidget(shelf([for (var i = 0; i < 8; i++) film(i)], seen, trail));
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(shelf([for (var i = 20; i < 28; i++) film(i)], seen, trail));
      await tester.pump(const Duration(milliseconds: 16));
      final shown = shownTitles(tester);
      expect(shown, isNotEmpty);
      for (final t in shown) {
        expect(int.parse(t.split(' ').last), greaterThanOrEqualTo(20), reason: t);
      }
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('turned round by a shelf above it, it still comes back as it was', (tester) async {
      final trail = await setUpScreen(tester);
      final seen = <String>{};
      final rows = [for (var i = 0; i < 40; i++) film(i)];
      await tester.pumpWidget(shelf(rows, seen, trail));
      await tester.pump(const Duration(milliseconds: 16));
      await tester.drag(find.byType(Conveyor), const Offset(-900, 0));
      await tester.pump(const Duration(milliseconds: 16));
      final left = shownTitles(tester);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(shelf(rows, seen, trail, direction: -1));
      await tester.pump(const Duration(milliseconds: 16));
      expect(shownTitles(tester).intersection(left), hasLength(greaterThan(left.length - 2)));
      await tester.pumpWidget(const SizedBox());
    });
  });

  // The left edge of a card now on the shelf, by its title.
  double leftOf(WidgetTester tester, String title) => tester.getTopLeft(find.text(title).first).dx;

  Future<void> run(WidgetTester tester, int frames) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
  }

  testWidgets('a finger scrolling the page past a shelf lets it go on; a tap holds it', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // A phone: nothing hovers.
    touchDevice.value = true;
    addTearDown(() => touchDevice.value = false);
    final trail = Trail();
    addTearDown(trail.dispose);
    await tester.pumpWidget(shelfOf(40, trail));
    await run(tester, 40);
    final title = shownTitles(tester).first;
    final finger = await tester.startGesture(
      tester.getCenter(find.byType(Conveyor)),
      kind: PointerDeviceKind.touch,
    );
    // Down, perhaps a tap: held.
    var x = leftOf(tester, title);
    await run(tester, 20);
    expect(leftOf(tester, title), x, reason: 'a finger resting holds it');
    // Off upright past the slop: scrolling the page, so it goes on, the finger still down.
    await finger.moveBy(const Offset(0, 40));
    await run(tester, 40);
    expect(leftOf(tester, title), lessThan(x), reason: 'a page scroll lets it go');
    // Lifted: no rest after a scroll.
    await finger.up();
    x = leftOf(tester, title);
    await run(tester, 20);
    expect(leftOf(tester, title), lessThan(x), reason: 'no rest after a scroll');
    // A tap: it rests a moment after the finger lifts.
    await tester.tapAt(tester.getCenter(find.byType(Conveyor)), kind: PointerDeviceKind.touch);
    x = leftOf(tester, title);
    await run(tester, 20);
    expect(leftOf(tester, title), x, reason: 'resting after a tap');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('after standing still a shelf comes back up to speed gently', (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final trail = Trail();
    addTearDown(trail.dispose);
    await tester.pumpWidget(shelfOf(40, trail));
    await run(tester, 60);
    final title = shownTitles(tester).first;
    var x = leftOf(tester, title);
    await run(tester, 6);
    final full = x - leftOf(tester, title);
    expect(full, greaterThan(0));
    posterOptionsOpen.value = true;
    await run(tester, 10);
    posterOptionsOpen.value = false;
    await tester.pump();
    x = leftOf(tester, title);
    await run(tester, 6);
    final first = x - leftOf(tester, title);
    expect(first, lessThan(full * 0.5), reason: 'not straight back to full speed');
    await run(tester, 30);
    x = leftOf(tester, title);
    await run(tester, 6);
    expect(x - leftOf(tester, title), closeTo(full, 0.5), reason: 'back to its own speed');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'the trail is drawn at most every 300 ms, and while dragged only as its band runs out',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final trail = Trail();
      addTearDown(trail.dispose);
      await tester.pumpWidget(shelfOf(200, trail));
      await run(tester, 2);
      var draws = trail.draws;
      expect(draws, greaterThan(0));
      // Dragged a little way past a card's edge: the old trail slides, nothing is drawn.
      final finger = await tester.startGesture(
        tester.getCenter(find.byType(Conveyor)),
        kind: PointerDeviceKind.touch,
      );
      for (var i = 1; i <= 5; i++) {
        await finger.moveBy(const Offset(-12, 0), timeStamp: Duration(milliseconds: 16 * i));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(trail.draws, draws, reason: 'not for a short drag');
      // Dragged along many cards: drawn again only as its band runs out, not at every card.
      for (var i = 6; i <= 35; i++) {
        await finger.moveBy(const Offset(-60, 0), timeStamp: Duration(milliseconds: 16 * i));
        await tester.pump(const Duration(milliseconds: 16));
      }
      final dragged = trail.draws - draws;
      expect(dragged, inInclusiveRange(1, 15), reason: 'a band at a time over 1800 px');
      // Let go fast: it flings on, then is drawn once it's come to rest.
      draws = trail.draws;
      await finger.up(timeStamp: const Duration(milliseconds: 16 * 36));
      await run(tester, 200);
      expect(trail.draws, greaterThan(draws), reason: 'drawn after');
      // A card coming every few frames (a sideways wheel): drawn as the band runs out, not at
      // every card, and never slid past its room.
      draws = trail.draws;
      final wheel = TestPointer(9, PointerDeviceKind.mouse)
        ..hover(tester.getCenter(find.byType(Conveyor)));
      for (var i = 0; i < 60; i++) {
        await tester.sendEventToBinding(wheel.scroll(const Offset(40, 0)));
        await tester.pump(const Duration(milliseconds: 16));
        expect(trail.shift.value.abs(), lessThanOrEqualTo(trail.room), reason: 'bare at $i');
      }
      expect(trail.draws - draws, inInclusiveRange(2, 15), reason: 'about a second of cards');
      // Faster than a card a frame: drawn as often as it must be, the band never outrun.
      for (var i = 0; i < 30; i++) {
        await tester.sendEventToBinding(wheel.scroll(const Offset(200, 0)));
        await tester.pump(const Duration(milliseconds: 16));
        expect(trail.shift.value.abs(), lessThanOrEqualTo(trail.room), reason: 'bare at $i');
      }
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets("a moving shelf is counted as moving, and let go when it goes", (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final trail = Trail();
    addTearDown(trail.dispose);
    await tester.pumpWidget(shelfOf(40, trail));
    await run(tester, 30);
    expect(shelvesPacing, 1);
    await tester.pumpWidget(const SizedBox());
    expect(shelvesPacing, 0);
  });

  for (final keep in [true, false]) {
    testWidgets('a title page\'s head ${keep ? 'is kept' : 'is let go'} well out of sight', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(800, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: CustomScrollView(
            controller: scroll,
            slivers: [
              MovingShelves(
                head: const _Counter(),
                keepHead: keep,
                router: AppRouter(),
                between: [
                  for (var i = 0; i < 3; i++) SizedBox(key: ValueKey('part-$i'), height: 3000),
                ],
                shelves: const [],
              ),
            ],
          ),
        ),
      );
      await tester.tap(find.text('0'));
      await tester.pump();
      expect(find.text('1'), findsOneWidget);
      scroll.jumpTo(8000);
      await tester.pump();
      scroll.jumpTo(0);
      await tester.pump();
      expect(find.text(keep ? '1' : '0'), findsOneWidget);
    });
  }
}

// A head with something of its own to lose: a count, a tap adding one.
class _Counter extends StatefulWidget {
  const _Counter();

  @override
  State<_Counter> createState() => _CounterState();
}

class _CounterState extends State<_Counter> {
  int n = 0;

  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: () => setState(() => n++),
    child: SizedBox(height: 100, child: Text('$n')),
  );
}
