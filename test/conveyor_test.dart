// A moving shelf can be pushed by hand, forwards and back, without losing or repeating titles.
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/access/access_screen.dart';
import 'package:watcher/data/catalogue.dart' as data;
import 'package:watcher/home/conveyor.dart';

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

Widget shelfOf(int count, Trail trail, {ValueChanged<data.Title>? onOpen}) => MaterialApp(
  home: Scaffold(
    body: SingleChildScrollView(
      child: Conveyor(
        shelf: data.Shelf(
          title: 'Shelf',
          href: null,
          rows: [for (var i = 0; i < count; i++) film(i)],
        ),
        seen: {},
        direction: 1,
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

  testWidgets('the trail drawn less often takes the steps it missed, and looks the same', (
    tester,
  ) async {
    ui.Image poster(Color color) {
      final r = ui.PictureRecorder();
      Canvas(r).drawRect(const Rect.fromLTWH(0, 0, 40, 60), Paint()..color = color);
      return r.endRecording().toImageSync(40, 60);
    }

    final posters = [poster(Colors.red), poster(Colors.teal)];
    const band = Size(800, 400);
    List<(ui.Image, Rect)> at(int step) => [
      for (final (i, p) in posters.indexed) (p, Rect.fromLTWH(i * 300 + step * 0.9, 120, 160, 240)),
    ];
    // Every step drawn, as at 30 draws a second, and every other step drawn twice over.
    final each = Trail(), paired = Trail();
    addTearDown(each.dispose);
    addTearDown(paired.dispose);
    for (var step = 0; step < 200; step += 2) {
      each.draw(band, at(step + 1));
      each.draw(band, at(step + 1));
      paired.draw(band, at(step + 1), steps: 2);
    }
    late List<int> a, b, shown;
    await tester.runAsync(() async {
      a = (await each.image!.toByteData())!.buffer.asUint8List();
      b = (await paired.image!.toByteData())!.buffer.asUint8List();
      shown = (await paired.shown!.toByteData())!.buffer.asUint8List();
    });
    expect(b, a);
    expect(paired.shown!.width, paired.image!.width);
    // Blurred and faded at its top and bottom: nothing at the very top, colour in the middle.
    final w = paired.shown!.width, h = paired.shown!.height;
    expect(shown[3], 0);
    expect(shown[((h ~/ 2) * w + w ~/ 4) * 4 + 3], greaterThan(0));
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
}
