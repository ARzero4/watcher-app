// What a remote, a keyboard and a small screen meet away from the player (audit of 19 Dec 2026):
// the focus ring thick enough to see from a sofa, the search box and text boxes a remote can
// move past, dropdown lists that open where there's room and close as the focus leaves, the focus
// kept near a chip that goes, filter counts worked out between frames, and the code boxes on a
// narrow phone.
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/access/code_field.dart';
import 'package:watcher/android/back.dart';
import 'package:watcher/browse/dropdown.dart';
import 'package:watcher/data/catalogue.dart' as data;
import 'package:watcher/data/filters.dart';
import 'package:watcher/data/library.dart';
import 'package:watcher/data/store.dart';
import 'package:watcher/design/tap.dart';
import 'package:watcher/design/tokens.dart';
import 'package:watcher/shell/header.dart';
import 'package:watcher/shell/router.dart';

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

void main() {
  void tv(bool on) {
    onTv = on;
    addTearDown(() => onTv = false);
  }

  // The keyboard in use, as a remote's arrows put it: the focus ring shows.
  Future<void> keyboard(WidgetTester tester) async {
    await tester.sendKeyEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
  }

  group('the focus ring', () {
    for (final (onTvNow, width) in [(false, 2.0), (true, 3.5)]) {
      testWidgets('is ${width}pt ${onTvNow ? 'on a TV' : 'elsewhere'}', (tester) async {
        tv(onTvNow);
        await tester.pumpWidget(
          MaterialApp(
            home: Center(
              child: Tap(
                autofocus: true,
                onTap: () {},
                builder: (_, _) => const SizedBox(width: 100, height: 40),
              ),
            ),
          ),
        );
        await keyboard(tester);
        final ringed = find.descendant(
          of: find.byType(Tap),
          matching: find.byWidgetPredicate((w) => w is CustomPaint && w.foregroundPainter != null),
        );
        expect(ringed, findsOneWidget);
        // Its outer edge where the gap ends (2 outside the box), the stroke inside that.
        expect(
          tester.renderObject(ringed),
          paints..rect(
            rect: const Rect.fromLTWH(0, 0, 100, 40).inflate(2 - width / 2),
            strokeWidth: width,
            style: PaintingStyle.stroke,
          ),
        );
      });
    }
  });

  group('the search box on a TV', () {
    Widget page(AppRouter router) => MaterialApp(
      home: Material(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(width: 300, child: SearchBox(router: router)),
            const SizedBox(height: 200),
            Tap(
              onTap: () {},
              label: 'Below',
              builder: (_, _) => const SizedBox(width: 80, height: 40),
            ),
          ],
        ),
      ),
    );

    String? focused() => FocusManager.instance.primaryFocus?.debugLabel;

    testWidgets('Down past the last suggestion leaves the box; Back puts them away first', (
      tester,
    ) async {
      tv(true);
      final router = AppRouter();
      // One recent search, shown under the empty box.
      searchAgain('dune', router);
      await tester.pumpWidget(page(router));
      await tester.enterText(find.byType(TextField), '');
      await tester.pump(searchPause);
      await tester.tap(find.byType(TextField));
      await tester.pump();
      expect(focused(), 'search');
      expect(find.text('dune'), findsOneWidget);

      // Onto the suggestion, then on past it to what's below.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(focused(), 'search', reason: 'the first Down goes onto the suggestion');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(focused(), isNot('search'), reason: 'the next goes on out of the box');
      expect(find.text('dune'), findsNothing, reason: 'the suggestions go with the focus');

      // Back in the box, Back closes the suggestions before anything else.
      await tester.tap(find.byType(TextField));
      await tester.pump();
      expect(find.text('dune'), findsOneWidget);
      expect(BackSteps.closeOne(), isTrue);
      await tester.pump();
      expect(find.text('dune'), findsNothing);
      expect(focused(), 'search');
      expect(BackSteps.closeOne(), isFalse, reason: 'nothing more of the box to close');

      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
    });

    testWidgets('a keyboard stays on the last suggestion', (tester) async {
      final router = AppRouter();
      searchAgain('dune', router);
      await tester.pumpWidget(page(router));
      await tester.enterText(find.byType(TextField), '');
      await tester.pump(searchPause);
      await tester.tap(find.byType(TextField));
      await tester.pump();
      for (var i = 0; i < 3; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
      }
      expect(focused(), 'search');
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
    });
  });

  group('a text box a remote moves past', () {
    Widget page() => MaterialApp(
      home: Material(
        child: Column(
          children: [
            Tap(
              autofocus: true,
              onTap: () {},
              label: 'Above',
              builder: (_, _) => const SizedBox(width: 80, height: 40),
            ),
            SizedBox(
              width: 200,
              child: ArrowsLeave(
                child: OkToType(
                  builder: (focus, readOnly) => TextField(focusNode: focus, readOnly: readOnly),
                ),
              ),
            ),
          ],
        ),
      ),
    );

    bool readOnly(WidgetTester tester) =>
        tester.widget<EditableText>(find.byType(EditableText)).readOnly;

    testWidgets('on a TV brings no keyboard up until OK is pressed in it', (tester) async {
      tv(true);
      await tester.pumpWidget(page());
      await keyboard(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(FocusManager.instance.primaryFocus?.context?.widget, isA<Focus>());
      expect(readOnly(tester), isTrue, reason: 'passing over it opens no keyboard');
      expect(tester.testTextInput.isVisible, isFalse);

      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pump();
      await tester.pump();
      expect(readOnly(tester), isFalse);
      expect(tester.testTextInput.isVisible, isTrue, reason: 'OK brings the keyboard up');

      // Leaving it makes it read-only again.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(readOnly(tester), isTrue);
    });

    testWidgets('elsewhere is an ordinary box', (tester) async {
      await tester.pumpWidget(page());
      expect(readOnly(tester), isFalse);
    });
  });

  group('a floating dropdown', () {
    Widget page({required double top, required List<String> picked}) => MaterialApp(
      home: Material(
        child: Stack(
          children: [
            Positioned(
              left: 20,
              top: top,
              width: 200,
              child: Row(
                children: [
                  Expanded(
                    child: Dropdown(
                      label: 'Season',
                      floating: true,
                      panelWidth: 200,
                      options: [for (var i = 1; i <= 5; i++) Option('$i', 'Season $i', -1)],
                      chosen: const ['1'],
                      onToggle: picked.add,
                    ),
                  ),
                  Tap(
                    onTap: () {},
                    label: 'Beside',
                    builder: (_, _) => const SizedBox(width: 40, height: 40),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );

    testWidgets('opens upward near the screen\'s bottom', (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(page(top: 640, picked: []));
      final field = tester.getRect(find.byType(Dropdown));
      await tester.tap(find.text('Season 1'));
      await tester.pumpAndSettle();
      final row = tester.getRect(find.text('Season 5').last);
      expect(row.bottom, lessThan(field.top), reason: 'the list hangs above the field');
      expect(row.top, greaterThanOrEqualTo(0));
    });

    testWidgets('opens downward with room below', (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(page(top: 40, picked: []));
      final field = tester.getRect(find.byType(Dropdown));
      await tester.tap(find.text('Season 1'));
      await tester.pumpAndSettle();
      expect(tester.getRect(find.text('Season 2')).top, greaterThan(field.bottom));
    });

    testWidgets('closes when the remote moves on from it', (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(page(top: 40, picked: []));
      await keyboard(tester);
      await tester.tap(find.text('Season 1'));
      await tester.pumpAndSettle();
      expect(find.text('Season 2'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(find.text('Season 2'), findsNothing, reason: 'the list closed as the focus left');
      expect(BackSteps.closeOne(), isFalse, reason: 'and its Back step went with it');
    });
  });

  testWidgets('the focus stays near a chip that goes', (tester) async {
    final shown = ['a', 'b', 'c', 'd'];
    await tester.pumpWidget(
      MaterialApp(
        home: Material(
          child: StatefulBuilder(
            builder: (context, setState) => Column(
              children: [
                const SizedBox(height: 300),
                Row(
                  children: [
                    for (final s in shown)
                      Tap(
                        key: ValueKey(s),
                        label: s,
                        // Reached with nothing before it, as after a list of chips was redrawn:
                        // the focus has nowhere of its own to fall back to.
                        autofocus: s == 'c',
                        onTap: () {
                          focusNearOnceGone();
                          setState(() => shown.remove(s));
                        },
                        builder: (_, _) => SizedBox(width: 60, height: 40, child: Text(s)),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await keyboard(tester);
    expect(
      FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<Tap>()?.label,
      'c',
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.pump();
    final now = FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<Tap>();
    expect(shown, ['a', 'b', 'd']);
    expect(now?.label, isIn(['b', 'd']), reason: 'a neighbour, not the page\'s top');
  });

  test(
    'a big list\'s filter counts are worked out between frames, the old ones shown meanwhile',
    () async {
      final folder = Directory.systemTemp.createTempSync('watcher-facets-soon-');
      addTearDown(() => folder.deleteSync(recursive: true));
      final store = Store(File('${folder.path}/watcher.json'));
      final was = aheadFrom;
      aheadFrom = 100;
      addTearDown(() => aheadFrom = was);
      final rows = [
        for (var i = 0; i < 400; i++)
          film(i, genres: [if (i.isEven) 'Drama' else 'Comedy', if (i % 4 == 0) 'Horror']),
      ];
      Map<String, int> genres(List<Facet> f) => {
        for (final o in f.firstWhere((f) => f.group.key == 'genre').options) o.value: o.count,
      };
      final view = browse('all', const {'list': '1'}, store, rows, 9300);
      // The panel opening counts at once.
      final first = facetsSoon('all', view.state, view.found, store);
      expect(genres(first)['horror'], 100);
      expect(identical(facetsSoon('all', view.state, view.found, store), first), isTrue);

      // A pick: the chip is chosen at once, the counts are the earlier ones until they're in.
      final picked = {
        ...view.state,
        'decade': const <String>[],
        'genre': const ['comedy'],
      };
      final ticked = facetsCounted.value;
      final soon = facetsSoon('all', picked, view.found, store);
      expect(soon.firstWhere((f) => f.group.key == 'genre').chosen, ['comedy']);
      final viewing = soon.where((f) => f.group.key != 'genre');
      expect(viewing, isNotEmpty);
      for (var i = 0; i < 100 && facetsCounted.value == ticked; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(facetsCounted.value, ticked + 1);
      final counted = facetsSoon('all', picked, view.found, store);
      expect(counted, isNot(same(soon)));
      // As counted at once, choice for choice.
      final now = facets('all', picked, view.found, store);
      expect(genres(counted), genres(now));
      for (final f in counted) {
        final at = now.firstWhere((n) => n.group.key == f.group.key);
        expect(
          {for (final o in f.options) o.value: o.count},
          {for (final o in at.options) o.value: o.count},
        );
      }
    },
  );

  testWidgets('the code boxes fit a narrow phone at its largest text', (tester) async {
    tester.view.physicalSize = const Size(280, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final code = TextEditingController(text: 'ABCDEFGHJKMNPQRS');
    addTearDown(code.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(size: Size(280, 600), textScaler: TextScaler.linear(2)),
          child: Material(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: CodeField(controller: code, label: 'Invite code'),
            ),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(tester.getRect(find.byType(CodeField)).right, lessThanOrEqualTo(264));
  });
}
