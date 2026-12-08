// Where a poster's options float: never more than four, a curve beside the poster on the side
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
import 'package:watcher/home/poster_options.dart';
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
    _o('Details'),
    _o('Not for me', on: true),
  ],
  'series not out yet': [
    _o('Comes out 30 September 2027'),
    _o('Stop notifying me', on: true),
    _o('Remove from my list', on: true),
  ],
  'series not started': [_o('Details'), _o('Add to my list'), _o('Not for me')],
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

  test('no more than four options on any card', () {
    for (final s in sets.values) {
      expect(s.length, lessThanOrEqualTo(4));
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
    expect(angle(3) * 180 / pi, closeTo(50, 1));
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
        expect(rects, hasLength(4));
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
