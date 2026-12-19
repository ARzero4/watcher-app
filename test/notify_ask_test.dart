// Notifications on an Android phone (android/notify_ask.dart): never asked for at the start, only
// right after a bell, following a person or a download, once a short sheet has said why; never
// again once answered on this device; and Settings shows a line while they're off.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watcher/android/notify_ask.dart';
import 'package:watcher/shell/settings_page.dart' show NotificationsOffRow;

class FakeAndroid {
  bool on = false;
  bool canAsk = true;
  String answer = 'denied';
  int asks = 0;
  int opened = 0;

  NotifyAsk ask(File memory, {bool offered = true, DateTime Function()? clock}) => NotifyAsk(
    memory: () async => memory,
    clock: clock,
    state: () async => (on: on, canAsk: canAsk),
    ask: () async {
      asks++;
      if (answer == 'granted') on = true;
      // As a person would take to answer Android's question.
      if (answer != 'blocked') await Future<void>.delayed(const Duration(seconds: 1));
      return answer;
    },
    openSettings: () async {
      opened++;
      return true;
    },
    offered: () => offered,
  );
}

void main() {
  late Directory dir;
  late File memory;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('watcher-notify-');
    memory = File('${dir.path}/notifications-asked');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  // A button standing in for the bell, Follow or Download, which asks right after.
  Future<void> show(WidgetTester tester, NotifyAsk ask, NotifyWhy why) => tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) =>
              TextButton(onPressed: () => ask.after(context, why), child: const Text('do it')),
        ),
      ),
    ),
  );

  testWidgets('nothing is asked at the start or while watching', (tester) async {
    final android = FakeAndroid();
    final ask = android.ask(memory);
    await tester.pumpWidget(const SizedBox());
    ask.watch();
    await tester.pumpAndSettle();
    await ask.refresh();
    expect(android.asks, 0);
    expect(memory.existsSync(), isFalse);
    expect(ask.on.value, isFalse);
    // The start no longer asks Android itself.
    final host = File('lib/android/host.dart').readAsStringSync();
    expect(host.contains("_call<void>('askNotifications')"), isFalse);
  });

  testWidgets('the bell says why, and Allow brings Android’s question', (tester) async {
    final android = FakeAndroid()..answer = 'granted';
    final ask = android.ask(memory);
    await show(tester, ask, NotifyWhy.series);
    await tester.tap(find.text('do it'));
    await tester.pumpAndSettle();
    expect(
      find.text('Allow notifications so Watcher can tell you when a new episode is out.'),
      findsOneWidget,
    );
    expect(android.asks, 0);
    await tester.tap(find.text('Allow'));
    await tester.pumpAndSettle(const Duration(seconds: 2));
    expect(android.asks, 1);
    expect(ask.on.value, isTrue);
    expect(memory.existsSync(), isTrue);
  });

  testWidgets('a first download says its own why', (tester) async {
    final again = FakeAndroid();
    await show(tester, again.ask(memory), NotifyWhy.download);
    await tester.tap(find.text('do it'));
    await tester.pumpAndSettle();
    expect(find.textContaining('when a download finishes'), findsOneWidget);
    await tester.tap(find.text('Allow'));
    await tester.pumpAndSettle(const Duration(seconds: 2));
    expect(again.asks, 1);
  });

  testWidgets('once declined, or Not now, it isn’t asked again on this device', (tester) async {
    final android = FakeAndroid();
    final ask = android.ask(memory);
    await show(tester, ask, NotifyWhy.series);
    await tester.tap(find.text('do it'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Allow'));
    await tester.pumpAndSettle(const Duration(seconds: 2));
    expect(android.asks, 1);
    // Another bell, a download: no sheet, no question.
    for (final why in NotifyWhy.values) {
      await show(tester, ask, why);
      await tester.tap(find.text('do it'));
      await tester.pumpAndSettle();
      expect(find.text('Allow'), findsNothing);
    }
    // Remembered across starts.
    await show(tester, android.ask(memory), NotifyWhy.download);
    await tester.tap(find.text('do it'));
    await tester.pumpAndSettle();
    expect(find.text('Allow'), findsNothing);
    expect(android.asks, 1);

    // Not now counts as an answer too.
    memory.deleteSync();
    final other = FakeAndroid();
    final second = other.ask(memory);
    await show(tester, second, NotifyWhy.download);
    await tester.tap(find.text('do it'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();
    expect(other.asks, 0);
    await tester.tap(find.text('do it'));
    await tester.pumpAndSettle();
    expect(find.text('Not now'), findsNothing);
  });

  testWidgets('no sheet when they’re on, Android can’t ask, or on a TV', (tester) async {
    for (final (on, canAsk, offered) in [
      (true, false, true),
      (false, false, true),
      (false, true, false),
    ]) {
      final android = FakeAndroid()
        ..on = on
        ..canAsk = canAsk;
      await show(tester, android.ask(memory, offered: offered), NotifyWhy.series);
      await tester.tap(find.text('do it'));
      await tester.pumpAndSettle();
      expect(find.text('Allow'), findsNothing);
      expect(android.asks, 0);
      expect(memory.existsSync(), isFalse);
    }
  });

  testWidgets('Allow when Android won’t ask any more opens its settings page', (tester) async {
    final android = FakeAndroid()..answer = 'blocked';
    await show(tester, android.ask(memory), NotifyWhy.series);
    await tester.tap(find.text('do it'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Allow'));
    await tester.pumpAndSettle();
    expect(android.asks, 1);
    expect(android.opened, 1);
  });

  testWidgets('Settings shows a line while they’re off, which opens Android’s page', (
    tester,
  ) async {
    final android = FakeAndroid();
    final ask = android.ask(memory);
    expect(ask.offLine, isFalse, reason: 'not known yet');
    await ask.refresh();
    expect(ask.offLine, isTrue);
    expect(android.ask(memory, offered: false).offLine, isFalse, reason: 'not on a TV');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: NotificationsOffRow(ask: ask)),
      ),
    );
    expect(find.text('Notifications are off'), findsOneWidget);
    await tester.tap(find.text('Notifications are off'));
    await tester.pumpAndSettle();
    expect(android.opened, 1);
    android.on = true;
    await ask.refresh();
    expect(ask.offLine, isFalse);
  });

  testWidgets('Not now holds for a month, then the sheet may come once more; Allow never does', (
    tester,
  ) async {
    var now = DateTime(2026, 12, 1);
    final android = FakeAndroid();
    final ask = android.ask(memory, clock: () => now);
    await show(tester, ask, NotifyWhy.series);
    await tester.tap(find.text('do it'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();
    now = now.add(const Duration(days: 29));
    await tester.tap(find.text('do it'));
    await tester.pumpAndSettle();
    expect(find.text('Not now'), findsNothing);
    // Read from the file at a new start too.
    now = now.add(const Duration(days: 2));
    await show(tester, android.ask(memory, clock: () => now), NotifyWhy.series);
    await tester.tap(find.text('do it'));
    await tester.pumpAndSettle();
    expect(find.text('Not now'), findsOneWidget);
    await tester.tap(find.text('Allow'));
    await tester.pumpAndSettle(const Duration(seconds: 2));
    expect(android.asks, 1);
    // Android remembers its own answer: Watcher's sheet doesn't come again, a year on either.
    now = now.add(const Duration(days: 365));
    await show(tester, android.ask(memory, clock: () => now), NotifyWhy.series);
    await tester.tap(find.text('do it'));
    await tester.pumpAndSettle();
    expect(find.text('Allow'), findsNothing);
  });

  testWidgets('a file from before Not now was told apart counts as Not now, by its date', (
    tester,
  ) async {
    memory.writeAsStringSync('2026-10-01T10:00:00.000\n');
    final android = FakeAndroid();
    await show(tester, android.ask(memory, clock: () => DateTime(2026, 10, 20)), NotifyWhy.series);
    await tester.tap(find.text('do it'));
    await tester.pumpAndSettle();
    expect(find.text('Allow'), findsNothing);
    await show(tester, android.ask(memory, clock: () => DateTime(2026, 11, 5)), NotifyWhy.series);
    await tester.tap(find.text('do it'));
    await tester.pumpAndSettle();
    expect(find.text('Allow'), findsOneWidget);
  });
}
