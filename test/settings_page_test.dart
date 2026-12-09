// Settings: on a phone, a TV and a narrow window, a short main page whose rows open a page each,
// every setting reachable through one, Back to the main page with the focus on the row that was
// opened, and a narrower column in the middle, its text starting at the left. On a computer's
// wide window, two panes: the kinds on the left, the chosen one's settings on the right, with
// switches for what's on or off. Nothing here reaches the internet.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watcher/data/store.dart';
import 'package:watcher/data/ui_memory.dart';
import 'package:watcher/design/tokens.dart';
import 'package:watcher/downloads/downloads.dart';
import 'package:watcher/player/player_menu.dart' show LastInput;
import 'package:watcher/player/prefs.dart';
import 'package:watcher/shell/router.dart';
import 'package:watcher/shell/settings_page.dart';
import 'package:watcher/shell/update_check.dart';

class _NoUpdates implements UpdateSource {
  @override
  Future<Map<String, dynamic>?> latest() async => null;

  @override
  Future<void> fetch(String name, File to, void Function(int have) progress) async {}
}

// The settings each page holds on a computer (phones add Direct to screen and Mobile data; a
// controller that vibrates adds its switch), with the year in review as in December.
const _holds = {
  SettingsSection.watching: [
    'Country',
    'Top of Home',
    'Display size',
    'Intros',
    'Open films in fullscreen',
  ],
  SettingsSection.data: ['Next episodes by themselves', 'Speed limit', 'Download folder'],
  SettingsSection.notifications: ['New episodes'],
  SettingsSection.account: ['Change password', 'Requests', 'Your 2026 in review', 'Sign out'],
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
  var today = DateTime(2026, 12, 9);

  setUp(() => folder = Directory.systemTemp.createTempSync('watcher-settings-'));
  tearDown(() => folder.deleteSync(recursive: true));

  // 1000 wide: a computer's window too narrow for two panes.
  Future<AppRouter> show(WidgetTester tester, {double width = 1000, double height = 1600}) async {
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
      now: () => today,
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
    expect(find.text('No speed limit'), findsOneWidget);
    expect(find.text('New episodes on'), findsOneWidget);
    expect(find.text('Password, requests, your 2026 in review, sign out'), findsOneWidget);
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

  testWidgets('the year in review is offered in December and January only', (tester) async {
    today = DateTime(2027, 2, 3);
    addTearDown(() => today = DateTime(2026, 12, 9));
    final router = await show(tester);
    expect(find.text('Password, requests, sign out'), findsOneWidget);
    router.go('/settings/account');
    await tester.pumpAndSettle();
    expect(find.textContaining('in review'), findsNothing);
    expect(find.text('Sign out'), findsOneWidget);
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
        ('/settings/data', 'Downloads & data', 'Speed limit'),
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
}
