// Settings: on a phone, a TV and a narrow window, a short main page whose rows open a page each,
// every setting reachable through one, Back to the main page with the focus on the row that was
// opened, and a narrower column in the middle, its text starting at the left. On a computer's
// wide window, two panes: the kinds on the left, the chosen one's settings on the right, with
// switches for what's on or off. Nothing here reaches the internet.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watcher/data/catalogue.dart' as data;
import 'package:watcher/data/store.dart';
import 'package:watcher/data/ui_memory.dart';
import 'package:watcher/design/tokens.dart';
import 'package:watcher/downloads/downloads.dart';
import 'package:watcher/player/player_menu.dart' show LastInput;
import 'package:watcher/player/prefs.dart';
import 'package:watcher/player/torrents.dart';
import 'package:watcher/shell/router.dart';
import 'package:watcher/shell/settings_page.dart';
import 'package:watcher/shell/update_check.dart';

class _NoUpdates implements UpdateSource {
  @override
  Future<Map<String, dynamic>?> latest() async => null;

  @override
  Future<void> fetch(String name, File to, void Function(int have) progress) async {}
}

// The settings each page holds on a computer (phones add Mobile data).
const _holds = {
  SettingsSection.watching: [
    'Country',
    'Top of Home',
    'Choose the film',
    'Display size',
    'Intros',
    'Open films in fullscreen',
  ],
  SettingsSection.data: ['Download folder', 'More torrent peers'],
  SettingsSection.notifications: ['New episodes'],
  SettingsSection.account: ['Change password', 'Sign out'],
  SettingsSection.about: ['Updates', 'Version 1.2.3', 'Controls', 'Licences'],
};

// Settings' pages as the app shows them, by the router's address.
class _Pages extends StatelessWidget {
  const _Pages({required this.router});

  final AppRouter router;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: router,
    builder: (context, _) => SingleChildScrollView(
      child: switch (SettingsSection.at(router.path)) {
        final section? => SettingsSectionPage(
          key: ValueKey(router.path),
          section: section,
          router: router,
        ),
        null when router.path == '/settings' => SettingsPage(router: router),
        null => Text('Elsewhere: ${router.path}'),
      },
    ),
  );
}

void main() {
  late Directory folder;
  late Downloads downloads;

  // As an Android phone or tablet, where Notifications are; computers and TVs have none
  // (tested on their own below).
  setUp(() {
    folder = Directory.systemTemp.createTempSync('watcher-settings-');
    notifiesHere = true;
    Torrents.morePeers = false;
  });
  tearDown(() {
    notifiesHere = null;
    folder.deleteSync(recursive: true);
  });

  // 1000 wide: a computer's window too narrow for two panes.
  Future<AppRouter> show(
    WidgetTester tester, {
    double width = 1000,
    double height = 1600,
    List<data.Title> titles = const [],
  }) async {
    tester.view.physicalSize = Size(width, height);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    downloads = (await tester.runAsync(
      () async => Downloads(File('${folder.path}/downloads.json')),
    ))!;
    addTearDown(downloads.dispose);
    final data = SettingsData(
      store: Store(File('${folder.path}/watcher.json')),
      memory: UiMemory(File('${folder.path}/ui.json')),
      prefs: PlayerPrefs(File('${folder.path}/player.json')),
      downloads: downloads,
      updates: Updater(source: _NoUpdates(), kind: null),
      username: 'sam',
      version: '1.2.3',
      titles: () async => titles,
      nameOf: (slug) => titles.where((m) => m.slug == slug).firstOrNull?.title,
    );
    settingsData = () => data;
    final router = AppRouter()..go('/settings');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: _Pages(router: router)),
      ),
    );
    await tester.pump();
    return router;
  }

  group('the router', () {
    test('a Settings page steps back to Settings, however it was reached', () {
      final r = AppRouter()..go('/settings');
      r.go('/settings/watching');
      expect(r.place, '/settings');
      r.back();
      expect(r.path, '/settings');
      expect(r.ahead?.path, '/settings/watching');
      // Opened straight from a title's page, Back is still Settings.
      r
        ..go('/title/heat')
        ..go('/settings/about');
      expect(r.place, '/settings');
      r.back();
      expect(r.path, '/settings');
      r.back();
      expect(r.path, '/');
      // A page opened from one of them steps back to it.
      r
        ..go('/settings/about')
        ..go('/controls');
      expect(r.place, '/settings');
      r.back();
      expect(r.path, '/settings/about');
    });

    test('an address of no Settings page is none', () {
      expect(SettingsSection.at('/settings/watching'), SettingsSection.watching);
      expect(SettingsSection.at('/settings/nothing'), isNull);
      expect(SettingsSection.at('/settings'), isNull);
      for (final s in SettingsSection.values) {
        expect(SettingsSection.at(s.path), s);
      }
    });
  });

  testWidgets('the main page is short: who is signed in, then a row for each kind', (tester) async {
    await show(tester);
    expect(find.text('Signed in as sam'), findsOneWidget);
    for (final s in SettingsSection.values) {
      expect(find.text(s.title), findsOneWidget);
    }
    expect(find.text('Add-ons'), findsOneWidget);
    // The settings themselves are a page further in.
    for (final title in _holds.values.expand((t) => t)) {
      expect(find.text(title), findsNothing, reason: title);
    }
    // Each kind says what it's set to, in a line.
    // Every summary in a sentence's case.
    expect(find.text('India, recommended size, skip button for intros'), findsOneWidget);
    expect(find.text('Where they’re saved'), findsOneWidget);
    expect(find.text('New episodes on'), findsOneWidget);
    expect(find.text('Password, sign out'), findsOneWidget);
  });

  testWidgets('every setting is reachable through its kind, and Back returns', (tester) async {
    final router = await show(tester);
    for (final e in _holds.entries) {
      await tester.tap(find.text(e.key.title));
      await tester.pumpAndSettle();
      expect(router.path, e.key.path);
      for (final title in e.value) {
        expect(find.text(title), findsOneWidget, reason: '$title in ${e.key.title}');
      }
      router.back();
      await tester.pumpAndSettle();
      expect(router.path, '/settings');
      expect(find.text('Signed in as sam'), findsOneWidget);
    }
    await tester.tap(find.text('Add-ons'));
    await tester.pump();
    expect(router.path, '/addons');
    router.back();
    expect(router.path, '/settings');
  });

  testWidgets('Top of Home: One film, Interstellar until another is chosen from a search', (
    tester,
  ) async {
    data.Title t(String slug, String name, int rank) => data.Title(
      slug: slug,
      title: name,
      year: 2000,
      type: 'movie',
      genres: const [],
      runtime: 100,
      episodes: null,
      director: const [],
      cast: const [],
      poster: null,
      rank: rank,
      fold: name.toLowerCase(),
    );
    final router = await show(
      tester,
      titles: [
        t('interstellar-2014', 'Interstellar', 0),
        t('heat-1995', 'Heat', 1),
        t('alien-1979', 'Alien', 2),
      ],
    );
    final d = settingsData();
    router.go('/settings/watching');
    await tester.pumpAndSettle();
    expect(find.text('One film'), findsOneWidget);
    expect(find.text('Interstellar'), findsOneWidget);
    // The three choices, each said in a line.
    await tester.tap(find.text('Top of Home'));
    await tester.pumpAndSettle();
    expect(find.text('A new pick each day'), findsOneWidget);
    expect(find.text('Random'), findsOneWidget);
    expect(find.text('Interstellar, until you choose another'), findsOneWidget);
    expect(find.textContaining('a day each'), findsNothing);
    await tester.tap(find.text('Random'));
    await tester.pumpAndSettle();
    expect(heroChoiceIn(d.memory), HeroChoice.random);
    // Choosing the film is for One film only.
    expect(find.text('Choose the film'), findsNothing);
    d.memory.set('hero', HeroChoice.film.name);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Choose the film'));
    await tester.pumpAndSettle();
    // Before anything is typed: the film now, ticked, and the most popular.
    expect(find.text('Heat'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'hea');
    await tester.pumpAndSettle();
    expect(find.text('Alien'), findsNothing);
    await tester.tap(find.text('Heat'));
    await tester.pumpAndSettle();
    expect(d.store.homeFilm, 'heat-1995');
    expect(d.store.list, isEmpty);
    expect(heroChoiceIn(d.memory), HeroChoice.film);
    // The row says the film chosen.
    expect(find.text('Heat'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets('extra torrent trackers are opt-in and the choice is saved', (tester) async {
    final router = await show(tester);
    router.go('/settings/data');
    await tester.pumpAndSettle();
    final row = tester.widget<SettingsRow>(find.widgetWithText(SettingsRow, 'More torrent peers'));
    expect(row.on, isFalse);
    expect(find.textContaining('trackers see your IP'), findsOneWidget);

    await tester.tap(find.text('More torrent peers'));
    await tester.pumpAndSettle();

    expect(settingsData().prefs.get<bool>('morePeers'), isTrue);
    expect(Torrents.morePeers, isTrue);
  });

  testWidgets('keys: the first row has the focus, and Back puts it on the one opened', (
    tester,
  ) async {
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
    addTearDown(() => FocusManager.instance.highlightStrategy = FocusHighlightStrategy.automatic);
    LastInput.pointer = false;
    final router = await show(tester);
    await tester.pump();
    String? focused() => FocusManager.instance.primaryFocus?.context
        ?.findAncestorWidgetOfExactType<SettingsRow>()
        ?.title;
    expect(focused(), 'Watching');
    // Down to Notifications, and OK opens it with the focus on its first row.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(focused(), 'Notifications');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(router.path, '/settings/notifications');
    expect(focused(), 'New episodes');
    router.back();
    await tester.pumpAndSettle();
    expect(focused(), 'Notifications');
    // Opened afresh, it starts at the top again.
    router.go('/');
    await tester.pumpAndSettle();
    router.go('/settings');
    await tester.pumpAndSettle();
    expect(focused(), 'Watching');
  });

  testWidgets('a click puts no focus anywhere', (tester) async {
    LastInput.pointer = true;
    addTearDown(() => LastInput.pointer = false);
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
    addTearDown(() => FocusManager.instance.highlightStrategy = FocusHighlightStrategy.automatic);
    await show(tester);
    await tester.pump();
    expect(
      FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<SettingsRow>(),
      isNull,
    );
  });

  testWidgets(
    'a window too narrow for two panes: a narrow column in the middle, its text at the left',
    (tester) async {
      final router = await show(tester);
      for (final path in ['/settings', '/settings/watching']) {
        router.go(path);
        await tester.pumpAndSettle();
        final card = tester.getRect(find.byType(SettingsCard).first);
        expect(card.width, settingsColumnWidth);
        expect(card.center.dx, 500, reason: 'in the middle of the window');
        // The heading and every row's title start at the left, not centred.
        final heading = path == '/settings' ? 'Settings' : 'Watching';
        expect(tester.getTopLeft(find.text(heading).first).dx, card.left);
        for (final row in tester.widgetList<SettingsRow>(find.byType(SettingsRow))) {
          final at = find.byWidget(row);
          final box = tester.getRect(at);
          final title = tester.getTopLeft(find.descendant(of: at, matching: find.text(row.title)));
          // Past the row's padding, the icon and the gap after it.
          expect(title.dx, box.left + Space.s4 + 24 + Space.s4, reason: row.title);
          final icon = tester.getTopLeft(find.descendant(of: at, matching: find.byIcon(row.icon)));
          expect(icon.dx, lessThan(box.left + Space.s4 + 24));
          expect(icon.dx, greaterThanOrEqualTo(box.left + Space.s4));
          // Rows with room: not squeezed thin.
          expect(box.height, greaterThanOrEqualTo(60), reason: row.title);
        }
      }
    },
  );

  testWidgets('a phone: the whole width, less the margins', (tester) async {
    final router = await show(tester, width: 412, height: 915);
    for (final path in ['/settings', '/settings/about']) {
      router.go(path);
      await tester.pumpAndSettle();
      final card = tester.getRect(find.byType(SettingsCard).first);
      expect(card.left, gutter(412));
      expect(card.width, 412 - 2 * gutter(412));
    }
  });

  group('two panes on a computer', () {
    for (final (w, h) in [(1366.0, 768.0), (1920.0, 1080.0)]) {
      testWidgets('at ${w.toInt()}x${h.toInt()}: the kinds on the left, the rows on the right', (
        tester,
      ) async {
        final router = await show(tester, width: w, height: h);
        expect(find.byType(SettingsPanes), findsOneWidget);
        // Notifications, a single switch, is folded into Watching.
        final tabs = tester.widgetList<SectionTab>(find.byType(SectionTab)).toList();
        expect(
          [for (final t in tabs) t.section.title],
          ['Watching', 'Downloads & data', 'Add-ons', 'Account', 'About'],
        );
        expect(tabs.first.chosen, isTrue);
        final list = tester.getRect(find.byType(SectionTab).first);
        final card = tester.getRect(find.byType(SettingsCard).first);
        expect(list.width, settingsListWidth);
        expect(card.width, settingsRowsWidth);
        // Together the one column of a single-column page, in the middle, the heading at its
        // left.
        expect(card.right - list.left, 960);
        expect((list.left + card.right) / 2, w / 2);
        expect(tester.getTopLeft(find.text('Settings')).dx, list.left);
        // Watching holds its own rows and New episodes.
        for (final title in [..._holds[SettingsSection.watching]!, 'New episodes']) {
          expect(find.text(title), findsOneWidget, reason: title);
        }
        // Another kind is chosen in place: the address changes, but Back still leaves Settings.
        router.go('/');
        router.go('/settings');
        await tester.pumpAndSettle();
        await tester.tap(find.text('About'));
        await tester.pumpAndSettle();
        expect(router.path, '/settings/about');
        expect(find.text('Version 1.2.3'), findsOneWidget);
        expect(find.text('Country'), findsNothing);
        router.back();
        expect(router.path, '/');
      });
    }

    testWidgets('an address of a kind chooses it; a folded one chooses its neighbour', (
      tester,
    ) async {
      final router = await show(tester, width: 1366, height: 768);
      for (final (path, chosen, holds) in [
        ('/settings/account', 'Account', 'Signed in as sam'),
        ('/settings/data', 'Downloads & data', 'Download folder'),
        ('/settings/notifications', 'Watching', 'New episodes'),
      ]) {
        router.go(path);
        await tester.pumpAndSettle();
        final lit = tester.widgetList<SectionTab>(find.byType(SectionTab)).where((t) => t.chosen);
        expect([for (final t in lit) t.section.title], [chosen], reason: path);
        expect(find.text(holds), findsOneWidget, reason: path);
      }
    });

    testWidgets('on and off settings are switches in their rows, without an arrow', (tester) async {
      await show(tester, width: 1366, height: 768);
      SettingsRow row(String title) => tester.widget<SettingsRow>(
        find.ancestor(of: find.text(title), matching: find.byType(SettingsRow)),
      );
      Finder inRow(String title, Finder what) => find.descendant(
        of: find.ancestor(of: find.text(title), matching: find.byType(SettingsRow)),
        matching: what,
      );
      for (final title in ['Open films in fullscreen', 'New episodes']) {
        expect(row(title).on, isNotNull, reason: title);
        expect(inRow(title, find.byType(SettingSwitch)), findsOneWidget);
        expect(inRow(title, find.byIcon(Icons.chevron_right)), findsNothing);
      }
      // A choice still opens one, with its arrow.
      expect(inRow('Country', find.byIcon(Icons.chevron_right)), findsOneWidget);
      expect(inRow('Country', find.byType(SettingSwitch)), findsNothing);
      // A press turns it over.
      expect(row('Open films in fullscreen').on, isFalse);
      await tester.tap(find.text('Open films in fullscreen'));
      await tester.pumpAndSettle();
      expect(row('Open films in fullscreen').on, isTrue);
      expect(
        tester.getSemantics(inRow('Open films in fullscreen', find.byType(SettingSwitch)).first),
        isNotNull,
      );
    });

    testWidgets('keys: the chosen kind keeps the focus as the page is drawn afresh', (
      tester,
    ) async {
      FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
      addTearDown(() => FocusManager.instance.highlightStrategy = FocusHighlightStrategy.automatic);
      LastInput.pointer = false;
      final router = await show(tester, width: 1366, height: 768);
      await tester.pump();
      String? focused() => FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<SectionTab>()
          ?.section
          .title;
      expect(focused(), 'Watching');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(focused(), 'Downloads & data');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(router.path, '/settings/data');
      expect(focused(), 'Downloads & data');
    });

    testWidgets('a TV keeps the list and its pages', (tester) async {
      onTv = true;
      addTearDown(() => onTv = false);
      await show(tester, width: 960, height: 540);
      expect(find.byType(SettingsPanes), findsNothing);
      expect(find.text('Signed in as sam'), findsOneWidget);
      expect(find.byIcon(Icons.chevron_right), findsWidgets);
    });
  });

  group('where nothing notifies (a computer, a TV)', () {
    setUp(() => notifiesHere = false);

    test('Notifications is no page: its address is Watching', () {
      expect(SettingsSection.shown, isNot(contains(SettingsSection.notifications)));
      expect(SettingsSection.at('/settings/notifications'), SettingsSection.watching);
    });

    testWidgets('no Notifications row, nor New episodes beside Watching', (tester) async {
      await show(tester);
      expect(find.text('Notifications'), findsNothing);
      expect(find.text('New episodes on'), findsNothing);
      for (final s in SettingsSection.shown) {
        expect(find.text(s.title), findsOneWidget);
      }
      await show(tester, width: 1366, height: 768);
      expect(find.text('New episodes'), findsNothing);
      expect(find.text('Country'), findsOneWidget);
    });
  });

  testWidgets('a screen reader hears what each setting is set to, with its name', (tester) async {
    final semantics = tester.ensureSemantics();
    final router = await show(tester);
    router.go('/settings/watching');
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Country, India'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp(r'^Intros, ')), findsOneWidget);
    // In a short list of choices, which one is chosen.
    await tester.tap(find.text('Intros'));
    await tester.pumpAndSettle();
    final prefs = settingsData().prefs;
    final chosen = introChoices[prefs.intros]!;
    expect(
      tester.getSemantics(find.bySemanticsLabel(chosen).last),
      isSemantics(label: chosen, isSelected: true),
    );
    final other = introChoices.entries.firstWhere((e) => e.key != prefs.intros).value;
    expect(
      tester.getSemantics(find.bySemanticsLabel(other).last),
      isSemantics(label: other, isSelected: false),
    );
    semantics.dispose();
  });

  testWidgets('the film search leaves out titles marked Not for me, which Home never shows', (
    tester,
  ) async {
    data.Title t(String slug, String name, int rank) => data.Title(
      slug: slug,
      title: name,
      year: 2000,
      type: 'movie',
      genres: const [],
      runtime: 100,
      episodes: null,
      director: const [],
      cast: const [],
      poster: null,
      rank: rank,
      fold: name.toLowerCase(),
    );
    final router = await show(
      tester,
      titles: [t('heat-1995', 'Heat', 1), t('alien-1979', 'Alien', 2)],
    );
    final d = settingsData();
    d.store.setRating('alien-1979', -1);
    d.memory.set('hero', HeroChoice.film.name);
    router.go('/settings/watching');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Choose the film'));
    await tester.pumpAndSettle();
    expect(find.text('Heat'), findsOneWidget);
    expect(find.text('Alien'), findsNothing);
    // A computer's box has the focus at once, to type straight away.
    expect(tester.widget<TextField>(find.byType(TextField)).autofocus, isTrue);
  });

  testWidgets('on a TV, the searches don\'t bring up the keyboard as they open', (tester) async {
    onTv = true;
    addTearDown(() => onTv = false);
    final router = await show(tester, width: 960, height: 540);
    settingsData().memory.set('hero', HeroChoice.film.name);
    router.go('/settings/watching');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Choose the film'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).autofocus, isFalse);
  });
}
