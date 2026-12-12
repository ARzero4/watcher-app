// A friend's review of the Windows app (8 Dec): bigger shelf headings, the hero's title kept in
// proportion, the header on the page's edges, one height for controls side by side, keys drawn as
// keys, a wheel that glides, and Home's shelves and the filters doing less work.
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/browse/dropdown.dart';
import 'package:watcher/design/chip_row.dart';
import 'package:watcher/browse/person_page.dart' show PersonButton;
import 'package:watcher/browse/results_view.dart';
import 'package:watcher/data/catalogue.dart' as data;
import 'package:watcher/data/filters.dart';
import 'package:watcher/data/library.dart';
import 'package:watcher/data/store.dart';
import 'package:watcher/data/view_choice.dart';
import 'package:watcher/design/smooth_wheel.dart';
import 'package:watcher/design/tap.dart';
import 'package:watcher/design/tokens.dart';
import 'package:watcher/home/conveyor.dart';
import 'package:watcher/home/shelves.dart';
import 'package:watcher/home/widgets.dart';
import 'package:watcher/shell/controls_page.dart';
import 'package:watcher/shell/header.dart';
import 'package:watcher/shell/router.dart';
import 'package:watcher/shell/window_bar.dart';

data.Title film(int i, {List<String> genres = const ['Drama']}) => data.Title(
  slug: 'film-$i',
  title: 'Film $i',
  year: 1990 + i % 30,
  type: 'movie',
  genres: genres,
  runtime: 90,
  episodes: null,
  director: const ['Someone'],
  cast: const [],
  poster: null,
  rank: i,
  key: sortKey('Film $i'),
  fold: fold('Film $i'),
);

Future<void> sized(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

void main() {
  tearDown(() => onTv = false);

  group('shelf headings', () {
    test('the arrow hangs in the margin of a wide window, and sits in the row of a narrow one', () {
      if (macButtonsWidth > 0) return;
      expect(Header.edgesFor(1920).inline, isFalse);
      expect(Header.edgesFor(1366).inline, isFalse);
      expect(Header.edgesFor(1000).inline, isTrue);
    });

    test('about 30 on a computer, smaller in a narrow window, 20 on a phone', () {
      expect(headingSize(1920), 30);
      expect(headingSize(1366), inInclusiveRange(28, 30));
      expect(headingSize(900), 24);
      expect(headingSize(400), 20);
      onTv = true;
      expect(headingSize(960), 28);
    });

    testWidgets('bold, a heading for a screen reader, and as tall as the shelves allow for', (
      tester,
    ) async {
      await sized(tester, const Size(1366, 768));
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(
        const MaterialApp(
          home: Align(
            alignment: Alignment.topLeft,
            child: ShelfHeading(title: 'New on Watcher'),
          ),
        ),
      );
      final text = tester.widget<Text>(find.text('New on Watcher'));
      expect(text.style!.fontSize, headingSize(1366));
      expect(text.style!.fontVariations, [const FontVariation.weight(700)]);
      expect(
        tester.getSemantics(find.text('New on Watcher')),
        matchesSemantics(label: 'New on Watcher', isHeader: true),
      );
      // The moving shelves' trails are placed by this sum.
      expect(
        tester.getSize(find.text('New on Watcher')).height + shelfHeadGap(1366),
        moreOrLessEquals(shelfHeadHeight(1366), epsilon: 1),
      );
      semantics.dispose();
    });
  });

  testWidgets('the hero\'s title stops well short of the title page\'s', (tester) async {
    await sized(tester, const Size(1920, 1080));
    double size() => tester.widget<Text>(find.text('Heat')).style!.fontSize!;
    await tester.pumpWidget(const MaterialApp(home: FilmTitle('Heat')));
    expect(size(), 160);
    await tester.pumpWidget(MaterialApp(home: FilmTitle('Heat', most: heroTitleMost(4))));
    expect(size(), 96);
    expect(heroTitleMost(40), lessThan(heroTitleMost(12)));
  });

  group('the header', () {
    const widths = [721.0, 850.0, 1000.0, 1200.0, 1366.0, 1400.0, 1401.0, 1600.0, 1920.0, 2560.0];

    test('the wordmark starts and the last icon ends at the window\'s edge margin', () {
      for (final w in widths) {
        final e = Header.edgesFor(w);
        // The window's own margin, as Home's shelves have, not the page's 1600 column: the
        // header sits the same on every page however wide the window.
        final g = edge(w);
        if (e.inline) {
          // No room in the margin: the arrow in the row, on the page's edge.
          expect(e.left, moreOrLessEquals(g), reason: 'at $w');
        } else {
          // Back arrow in the margin, gap, then the wordmark, at the page's left edge.
          expect(e.left + e.arrow + e.gap, moreOrLessEquals(g), reason: 'at $w');
        }
        // A whole target, and about 24 between its glyph and the wordmark either way.
        expect(e.arrow, greaterThanOrEqualTo(44), reason: 'at $w');
        expect(e.gap + (e.arrow - 24) / 2, inInclusiveRange(20, 26), reason: 'the gap at $w');
        expect(e.left, greaterThanOrEqualTo(0));
        // Settings' glyph at the right edge.
        expect(e.right + Header.iconInset, moreOrLessEquals(g), reason: 'at $w');
      }
    });

    test('its controls start below the window\'s buttons, and fullscreen takes the room away', () {
      if (buttonsWidth == 0) return; // Only Windows and Linux draw their own buttons.
      addTearDown(() => fullscreen.value = false);
      for (final w in widths) {
        final top = Header.edgesFor(w).top;
        // Both layouts centre 44 high controls in a first row 64 high.
        final controls = top + (64 - 44) / 2;
        expect(controls, greaterThanOrEqualTo(buttonsHeight), reason: 'at $w');
      }
      expect(Header.heightFor(const Size(1500, 900)), 88);
      fullscreen.value = true;
      expect(Header.edgesFor(1500).top, 0);
      expect(Header.heightFor(const Size(1500, 900)), 72);
      expect(Header.layoutFor(const Size(1500, 900)), 'one row, fullscreen');
    });
  });

  testWidgets('chips, dropdowns, buttons and the view switch share one height', (tester) async {
    await sized(tester, const Size(1366, 768));
    final folder = Directory.systemTemp.createTempSync('watcher-views-');
    addTearDown(() => folder.deleteSync(recursive: true));
    final choice = ViewChoice(File('${folder.path}/views.json'));
    await tester.pumpWidget(
      MaterialApp(
        home: Material(
          child: Wrap(
            children: [
              ListChip(label: 'All', on: true, onTap: () {}),
              SizedBox(
                width: 210,
                child: Dropdown(
                  label: 'Sort by',
                  options: const [Option('a', 'A to Z', -1)],
                  chosen: const ['a'],
                  onToggle: (_) {},
                ),
              ),
              FilterButton(label: 'Select', onTap: () {}),
              ViewSwitch(choice: choice),
              PersonButton(label: 'Movies', onTap: () {}),
            ],
          ),
        ),
      ),
    );
    for (final kind in [ListChip, Dropdown, FilterButton, ViewSwitch, PersonButton]) {
      expect(tester.getSize(find.byType(kind)).height, controlHeight, reason: '$kind');
    }
    expect(controlHeight, 44);
    onTv = true;
    expect(controlHeight, 48);
  });

  group('keys on the Controls page', () {
    test('keys and the words between them', () {
      String drawn(String keys) =>
          keyParts(keys).map((p) => p.key ? '[${p.text}]' : p.text).join(' ');
      expect(drawn('Space or K'), '[Space] or [K]');
      expect(drawn('Alt + Left, Right'), '[Alt] + [Left] , [Right]');
      expect(drawn(', and . or W and E'), '[,] and [.] or [W] and [E]');
      expect(drawn('[ and ], < and >'), '[[] and []] , [<] and [>]');
      expect(drawn('- and +'), '[-] and [+]');
      expect(drawn('Right click'), 'Right click');
    });

    testWidgets('drawn as caps, arrows as glyphs, read out as the plain words', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(const MaterialApp(home: Material(child: Keys('Alt + Left, Right'))));
      expect(find.byType(KeyCap), findsNWidgets(3));
      expect(find.byIcon(Icons.arrow_back), findsOneWidget);
      expect(find.byIcon(Icons.arrow_forward), findsOneWidget);
      expect(find.bySemanticsLabel('Alt + Left, Right'), findsOneWidget);
      semantics.dispose();
    });
  });

  group('the wheel', () {
    late ScrollController scroll;

    Future<void> page(WidgetTester tester) async {
      await sized(tester, const Size(800, 600));
      scroll = SmoothWheelController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: ListView(
            controller: scroll,
            children: [for (var i = 0; i < 100; i++) SizedBox(height: 100, child: Text('$i'))],
          ),
        ),
      );
    }

    Future<void> notch(WidgetTester tester, double dy) async {
      final at = tester.getCenter(find.byType(ListView));
      await tester.sendEventToBinding(
        PointerScrollEvent(position: at, scrollDelta: Offset(0, dy), kind: PointerDeviceKind.mouse),
      );
    }

    setUp(() => smoothWheel = true);
    tearDown(() => smoothWheel = Platform.isWindows || Platform.isLinux);

    testWidgets('a notch glides as far as it jumped, and notches add up', (tester) async {
      await page(tester);
      await notch(tester, 100);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      expect(scroll.offset, inExclusiveRange(0, 100), reason: 'on its way');
      await notch(tester, 100);
      await tester.pump();
      await tester.pump(wheelGlide + const Duration(milliseconds: 20));
      expect(scroll.offset, 200);
      await notch(tester, -100);
      await tester.pumpAndSettle();
      expect(scroll.offset, 100);
    });

    testWidgets('fine steps, and less motion, move at once', (tester) async {
      await page(tester);
      await notch(tester, 12);
      await tester.pump();
      expect(scroll.offset, 12);
      tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
        disableAnimations: true,
      );
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      await tester.pump();
      await notch(tester, 100);
      await tester.pump();
      expect(scroll.offset, 112);
    });
  });

  testWidgets('scrolling Home draws the moving shelves again only where they move', (tester) async {
    await sized(tester, const Size(1366, 768));
    forgetShelves();
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: CustomScrollView(
          controller: scroll,
          slivers: [
            MovingShelves(
              head: const SizedBox(height: 600),
              router: AppRouter(),
              shelves: [
                for (var s = 0; s < 6; s++)
                  data.Shelf(
                    title: 'Shelf $s',
                    href: null,
                    id: 'shelf-$s',
                    rows: [for (var i = 0; i < 30; i++) film(s * 100 + i)],
                  ),
              ],
            ),
          ],
        ),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    var paints = 0;
    debugOnProfilePaint = (_) => paints++;
    for (var i = 0; i < 30; i++) {
      scroll.jumpTo(scroll.offset + 12);
      await tester.pump(const Duration(milliseconds: 16));
    }
    debugOnProfilePaint = null;
    // Each frame had drawn the whole page again, some 230 parts, for shelves that never stop.
    expect(paints / 30, lessThan(60));
    await tester.pumpWidget(const SizedBox());
  });

  test('the filters\' counts are kept while the choices stay the same', () {
    final folder = Directory.systemTemp.createTempSync('watcher-facets-');
    addTearDown(() => folder.deleteSync(recursive: true));
    final store = Store(File('${folder.path}/watcher.json'));
    final rows = [
      for (var i = 0; i < 50; i++) film(i, genres: [i.isEven ? 'Drama' : 'Comedy']),
    ];
    final view = browse('all', const {'list': '1'}, store, rows, 9100);
    final once = facets('all', view.state, view.found, store);
    expect(identical(facets('all', view.state, view.found, store), once), isTrue);
    // A pick filters the list already in order, and gives the same as sorting afresh.
    final picked = browse('all', const {'list': '1', 'genre': 'drama'}, store, rows, 9100);
    expect(picked.results.map((m) => m.slug), [for (var i = 0; i < 50; i += 2) 'film-$i']);
    final counts = facets('all', picked.state, picked.found, store);
    expect(identical(counts, once), isFalse);
    final genre = counts.firstWhere((f) => f.group.key == 'genre');
    expect({for (final o in genre.options) o.value: o.count}, {'drama': 25, 'comedy': 25});
  });
}
