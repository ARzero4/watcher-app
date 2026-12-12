// Every list's controls on one toolbar row: Browse (type chips | what's chosen with its x, and
// Clear | Filter, Sort, the view), search (kind chips with counts | Filter, Sort, the view), My
// list (no chips: Sort, the view and Select at the right; in Select mode Done once, with the
// actions) and a franchise folder (My list and the view). At a phone's sizes and text sizes, a
// laptop's, a big screen's and a TV's: one row 44 (40 on a phone, 48 on a TV) high, nothing over
// the page's edge, nothing overflowing, and Sort never cut short. A TV's poster grid fits inside
// the edges it keeps clear of.
import 'dart:io';

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watcher/browse/chosen_filters.dart';
import 'package:watcher/browse/dropdown.dart';
import 'package:watcher/browse/list_toolbar.dart';
import 'package:watcher/browse/my_list_page.dart';
import 'package:watcher/design/chip_row.dart';
import 'package:watcher/browse/results_view.dart';
import 'package:watcher/data/catalogue.dart' as data;
import 'package:watcher/data/filters.dart';
import 'package:watcher/data/library.dart';
import 'package:watcher/data/store.dart';
import 'package:watcher/data/view_choice.dart';
import 'package:watcher/design/tap.dart';
import 'package:watcher/design/tokens.dart';
import 'package:watcher/main.dart' show tvOverscan;
import 'package:watcher/shell/router.dart';

Future<void> load(String family, String file) async {
  final loader = FontLoader(family)
    ..addFont(Future.value(ByteData.sublistView(File(file).readAsBytesSync())));
  await loader.load();
}

data.Title title(String slug, {String type = 'movie', List<String> genres = const ['Comedy']}) =>
    data.Title(
      slug: slug,
      title: slug,
      year: 2014,
      type: type,
      genres: genres,
      runtime: 120,
      episodes: type == 'movie' ? null : 10,
      director: const ['Christopher Nolan'],
      cast: const ['Michael Caine'],
      poster: null,
      votes: -1,
      key: sortKey(slug),
      fold: fold(slug),
      language: 'hi',
      countries: const ['IN'],
    );

// (name, logical size, pixel ratio, text size, phone, TV)
const sizes = [
  ('360 text 1.0', Size(360, 780), 3.0, 1.0, true, false),
  ('360 text 1.3', Size(360, 780), 3.0, 1.3, true, false),
  ('360 text 1.6', Size(360, 780), 3.0, 1.6, true, false),
  ('412', Size(412, 915), 2.6, 1.0, true, false),
  ('1366', Size(1366, 768), 1.0, 1.0, false, false),
  ('1920', Size(1920, 1080), 1.0, 1.0, false, false),
  ('TV', Size(960, 540), 2.0, 1.0, false, true),
];

var _version = 9000;

void main() {
  late Directory folder;
  late ViewChoice views;
  late Store store;
  final rows = [
    for (var i = 0; i < 6; i++) title('film-$i'),
    for (var i = 0; i < 3; i++) title('show-$i', type: 'series'),
    title('anime-0', type: 'anime'),
  ];

  setUpAll(() async {
    await load(Face.text, 'assets/fonts/LibreFranklin.ttf');
    await load(Face.display, 'assets/fonts/BigShouldersDisplay.ttf');
    const mf = 'C:/Users/admin/flutter/bin/cache/artifacts/material_fonts';
    if (File('$mf/materialicons-regular.otf').existsSync()) {
      await load('MaterialIcons', '$mf/materialicons-regular.otf');
    }
  });
  setUp(() {
    folder = Directory.systemTemp.createTempSync('watcher-toolbar-');
    views = ViewChoice(File('${folder.path}/views.json'));
    store = Store(File('${folder.path}/watcher.json'));
  });
  tearDown(() {
    onTv = false;
    handheld = false;
    try {
      folder.deleteSync(recursive: true);
    } on FileSystemException {
      // Still held on Windows: left for the system.
    }
  });

  Future<void> sized(WidgetTester tester, Size size, double ratio, double text) async {
    tester.view.physicalSize = size * ratio;
    tester.view.devicePixelRatio = ratio;
    tester.platformDispatcher.textScaleFactorTestValue = text;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }

  // The page as the app has it: a TV's inside the edges it keeps clear of.
  Widget page(Widget child) => MaterialApp(
    home: Scaffold(
      body: Padding(
        padding: onTv ? tvOverscan : EdgeInsets.zero,
        child: Align(alignment: Alignment.topLeft, child: child),
      ),
    ),
  );

  Widget sort(BuildContext context, String chosen, List<Option> options) =>
      sortTool(context, options: options, chosen: chosen, onChoose: (_) {});

  final listSorts = [
    const Option('added', 'Recently added', -1),
    const Option('title', 'Title, A to Z', -1),
    const Option('lead', 'Lead actor, A to Z', -1),
  ];
  final browseSorts = [
    const Option('popular', 'Popular in India', -1),
    const Option('rating', 'Highest rated', -1),
  ];

  List<Widget> kindChips(String lit) => [
    ListChip(label: 'All', count: 432, on: lit == 'All', onTap: () {}),
    ListChip(label: 'Movies', count: 352, on: lit == 'Movies', onTap: () {}),
    ListChip(label: 'Series', count: 80, on: lit == 'Series', onTap: () {}),
  ];

  // Each page's toolbar, built from the same parts its page uses.
  final pages = <String, Widget Function(BuildContext context, bool phone)>{
    'Browse': (context, phone) {
      final router = AppRouter()..go('/movies?genre=comedy&country=in&from=1980&to=1989');
      final view = browse('movies', router.here.queryParameters, store, rows, _version++);
      return ListToolbar(
        chips: chosenChips(router: router, kind: 'movies', view: view),
        tools: [
          ToolButton(
            label: 'Filter',
            icon: Icons.tune,
            iconOnly: phone,
            count: chosenOf('movies', view).length,
            onTap: () {},
          ),
          sort(context, 'popular', browseSorts),
          viewTool(context, choice: views),
        ],
      );
    },
    'search': (context, phone) {
      final router = AppRouter()..go('/all?q=nolan&type=movie&genre=comedy');
      final view = browse('all', router.here.queryParameters, store, rows, _version++);
      return ListToolbar(
        chips: [
          ...kindChips('Movies'),
          const ChipDivider(),
          ...chosenChips(router: router, kind: 'all', view: view),
        ],
        tools: [
          ToolButton(
            label: 'Filter',
            icon: Icons.tune,
            iconOnly: phone,
            count: chosenOf('all', view).length,
            onTap: () {},
          ),
          sort(context, 'rating', browseSorts),
          viewTool(context, choice: views),
        ],
      );
    },
    'My list': (context, phone) => ListToolbar(
      tools: [
        sort(context, 'added', listSorts),
        viewTool(context, choice: views),
        ToolButton(label: 'Select', icon: Icons.checklist, iconOnly: phone, onTap: () {}),
      ],
    ),
    'My list, selecting': (context, phone) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ListToolbar(
          tools: [
            sort(context, 'lead', listSorts),
            viewTool(context, choice: views),
            ToolButton(
              label: 'Select',
              icon: Icons.checklist,
              iconOnly: phone,
              on: true,
              onTap: () {},
            ),
          ],
        ),
        // The actions: a phone's under the row, a computer's in its bar along the bottom.
        if (phone)
          SelectActions(chosen: 2, onRemove: () {}, onDone: () {})
        else
          SelectBar(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(child: SelectActions(chosen: 2, onRemove: () {})),
                FilterButton(label: 'Done', onTap: () {}),
              ],
            ),
          ),
      ],
    ),
    'franchise': (context, phone) => ListToolbar(
      tools: [
        ToolButton(label: 'My list', icon: Icons.bookmark_border, withIcon: true, onTap: () {}),
        viewTool(context, choice: views),
      ],
    ),
  };

  for (final (name, size, ratio, text, phone, tv) in sizes) {
    group('at $name', () {
      for (final MapEntry(key: what, value: build) in pages.entries) {
        testWidgets('$what: one toolbar row, inside the page, Sort whole', (tester) async {
          onTv = tv;
          handheld = phone;
          await sized(tester, size, ratio, text);
          await tester.pumpWidget(page(Builder(builder: (context) => build(context, phone))));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);

          final bar = find.byType(ListToolbar);
          expect(tester.getSize(bar).height, controlHeight + 2 * ListToolbar.ring);
          final row = tester.getRect(bar);
          // Inside the page: the window less a TV's kept edges, less the page's margins.
          final room = onTv ? size.width - tvOverscan.horizontal : size.width;
          final right = (onTv ? tvOverscan.left : 0) + room - gutter(size.width);
          final tools = [
            ...find.descendant(of: bar, matching: find.byType(ToolButton)).evaluate(),
            ...find.descendant(of: bar, matching: find.byType(Dropdown)).evaluate(),
            ...find.descendant(of: bar, matching: find.byType(ViewSwitch)).evaluate(),
          ];
          expect(tools, isNotEmpty);
          for (final e in tools) {
            final r = tester.getRect(find.byElementPredicate((x) => x == e));
            // All on the one line.
            expect(r.center.dy, moreOrLessEquals(row.center.dy, epsilon: 1), reason: '$e');
            expect(r.right, lessThanOrEqualTo(right + 0.5), reason: '$e');
            expect(r.left, greaterThanOrEqualTo(row.left), reason: '$e');
          }
          // Every word on the tools whole, never cut short ("Recently add…").
          for (final p
              in find
                  .descendant(of: bar, matching: find.byType(RichText))
                  .evaluate()
                  .map((e) => e.renderObject! as RenderParagraph)) {
            final inChips = find
                .ancestor(
                  of: find.byElementPredicate((x) => x.renderObject == p),
                  matching: find.byType(ChipRow),
                )
                .evaluate()
                .isNotEmpty;
            if (!inChips) expect(p.didExceedMaxLines, isFalse, reason: p.text.toPlainText());
          }
          // A phone's Sort is its icon, which opens the choices from the bottom.
          if (what != 'franchise') {
            if (phone) {
              expect(find.descendant(of: bar, matching: find.byIcon(Icons.sort)), findsOneWidget);
            } else {
              final label = what == 'Browse'
                  ? 'Popular in India'
                  : what == 'search'
                  ? 'Highest rated'
                  : what == 'My list'
                  ? 'Recently added'
                  : 'Lead actor, A to Z';
              expect(find.text(label), findsOneWidget);
            }
          }
          // The lit chip whole in view, clear of the tools; the first, when it's lit, starting on
          // the page's left edge.
          final chips = find.descendant(of: bar, matching: find.byType(ListChip));
          final firstTool = tools
              .map((e) => tester.getRect(find.byElementPredicate((x) => x == e)).left)
              .reduce((a, b) => a < b ? a : b);
          for (final (i, e) in chips.evaluate().indexed) {
            if (!(e.widget as ListChip).on) continue;
            final r = tester.getRect(find.byElementPredicate((x) => x == e));
            expect(r.left, greaterThanOrEqualTo(row.left));
            // Whole, or when it's wider than the room between the fades, starting at the left.
            if (r.width < firstTool - row.left - gutter(size.width) - 24) {
              expect(r.right, lessThanOrEqualTo(firstTool));
            } else {
              expect(r.left, lessThanOrEqualTo(row.left + gutter(size.width) + 24));
            }
            if (i == 0) {
              expect(r.left, moreOrLessEquals(row.left + gutter(size.width), epsilon: 0.5));
            }
          }
          // Done once in Select mode, with the actions; the row's Select is lit instead.
          if (what == 'My list, selecting') {
            expect(find.text('Done'), findsOneWidget);
            expect(tester.widget<ToolButton>(find.byType(ToolButton)).on, isTrue);
          }
        });
      }
    });
  }

  testWidgets('My list shows how far each was watched on its poster: none, part, all with a tick', (
    tester,
  ) async {
    await sized(tester, const Size(1366, 768), 1, 1);
    double fill(Finder bar) =>
        tester.getSize(find.descendant(of: bar, matching: find.byType(ColoredBox)).last).width;
    for (final (part, seen, filled, tick) in [
      (0.0, false, 0.0, false),
      (0.4, false, 72.0, false),
      (1.0, true, 180.0, true),
    ]) {
      await tester.pumpWidget(
        page(
          SizedBox(
            width: 180,
            child: PosterFace(
              movie: title('heat'),
              width: 180,
              watched: part,
              seen: seen,
              always: true,
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      final bar = find.byType(WatchedBar);
      expect(bar, findsOneWidget, reason: 'the bar shows before it\'s started too');
      expect(tester.getSize(bar).width, 180);
      expect(fill(bar), moreOrLessEquals(filled, epsilon: 0.5));
      expect(find.byIcon(Icons.check_circle), tick ? findsOneWidget : findsNothing);
    }
  });

  testWidgets('a TV\'s poster grid fits inside the edges it keeps clear of', (tester) async {
    onTv = true;
    await sized(tester, const Size(960, 540), 2, 1);
    final films = [for (var i = 0; i < 7; i++) title('film-$i')];
    for (final trails in [false, true]) {
      await tester.pumpWidget(
        page(
          CustomScrollView(
            slivers: [
              PosterGrid(
                movies: films,
                kind: 'movies',
                router: AppRouter(),
                trails: trails,
                tileBuilder: (m, width) => SizedBox(width: width, child: Text(m.slug)),
              ),
            ],
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull, reason: 'trails: $trails');
      // Five across, the last ending on the page's right margin, inside the kept edge.
      final last = tester.getRect(
        find.ancestor(of: find.text('film-4'), matching: find.byType(SizedBox)).first,
      );
      expect(last.right, moreOrLessEquals(960 - tvOverscan.right - gutter(960), epsilon: 1));
    }
  });

  group('ChipRow', () {
    List<Widget> many(int lit) => [
      for (var i = 0; i < 12; i++) ListChip(label: 'Chip $i', on: i == lit, onTap: () {}),
    ];
    Widget row(List<Widget> chips) => page(SizedBox(width: 300, child: ChipRow(children: chips)));
    ScrollPosition position(WidgetTester tester) => tester
        .state<ScrollableState>(
          find.descendant(of: find.byType(ChipRow), matching: find.byType(Scrollable)),
        )
        .position;

    testWidgets('built again with the same chip lit, it stays where it was moved to', (
      tester,
    ) async {
      await sized(tester, const Size(800, 600), 1, 1);
      await tester.pumpWidget(row(many(0)));
      await tester.pumpAndSettle();
      expect(position(tester).pixels, 0);
      // Moved by hand to the far end, then the page around it built again (a download's tick).
      position(tester).jumpTo(position(tester).maxScrollExtent);
      await tester.pump();
      final moved = position(tester).pixels;
      expect(moved, greaterThan(0));
      await tester.pumpWidget(row(many(0)));
      await tester.pumpAndSettle();
      expect(position(tester).pixels, moved);
      // Another chip lit: that one is brought into view.
      await tester.pumpWidget(row(many(1)));
      await tester.pumpAndSettle();
      expect(position(tester).pixels, lessThan(moved));
    });

    testWidgets('the focused chip taken away: the focus stays in the row, on what took its place', (
      tester,
    ) async {
      await sized(tester, const Size(800, 600), 1, 1);
      Widget clear() => Tap(
        onTap: () {},
        label: 'Clear filters',
        builder: (_, _) => const SizedBox(width: 60, height: 40),
      );
      await tester.pumpWidget(
        row([
          ListChip(label: 'Drama', on: false, onTap: () {}),
          ListChip(label: '2010s', on: false, onTap: () {}),
          clear(),
        ]),
      );
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      String? focusedLabel() =>
          FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<Tap>()?.label;
      expect(focusedLabel(), '2010s');
      // 2010s taken off: Clear is where it was.
      await tester.pumpWidget(row([ListChip(label: 'Drama', on: false, onTap: () {}), clear()]));
      await tester.pumpAndSettle();
      expect(focusedLabel(), 'Clear filters');
    });

    testWidgets('a chip says it is chosen, not that it is a ticked box', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(row(many(0)));
      await tester.pumpAndSettle();
      expect(
        tester.getSemantics(find.byType(ListChip).first),
        isSemantics(isSelected: true, hasCheckedState: false),
      );
      handle.dispose();
    });

    testWidgets('a toolbar leaves room around its chips for the focus ring', (tester) async {
      await sized(tester, const Size(1366, 768), 1, 1);
      await tester.pumpWidget(
        page(
          ListToolbar(
            chips: kindChips('All'),
            tools: [ToolButton(label: 'Filter', onTap: () {})],
          ),
        ),
      );
      await tester.pumpAndSettle();
      final bar = tester.getRect(find.byType(ListToolbar));
      final chip = tester.getRect(find.byType(ListChip).first);
      expect(chip.top - bar.top, greaterThanOrEqualTo(ListToolbar.ring));
      expect(bar.bottom - chip.bottom, greaterThanOrEqualTo(ListToolbar.ring));
    });
  });
}
