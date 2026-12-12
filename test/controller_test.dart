// Game controllers (input/controller.dart, moves.dart): Android turns a controller into the app's
// own keys, so B closes dialogs, sheets and lists and goes back, and the focus moves with the
// D-pad; a controller seen is remembered, and the Controls page shows its buttons only then (on
// Android and a TV).
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watcher/android/back.dart';
import 'package:watcher/browse/dropdown.dart';
import 'package:watcher/data/filters.dart' show Option;
import 'package:watcher/data/ui_memory.dart';
import 'package:watcher/design/tap.dart';
import 'package:watcher/input/controller.dart';
import 'package:watcher/input/moves.dart';
import 'package:watcher/player/mini_player.dart';
import 'package:watcher/shell/controls_page.dart';
import 'package:watcher/shell/router.dart';

void main() {
  group('the app', () {
    // A controller's button, as Android hands it over: a key down and up.
    Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
      await tester.sendKeyDownEvent(key);
      await tester.pump();
      await tester.sendKeyUpEvent(key);
      await tester.pump();
    }

    String? focused() =>
        FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<Tap>()?.label;

    Widget tap(String label, {bool autofocus = false}) => Tap(
      label: label,
      autofocus: autofocus,
      onTap: () {},
      builder: (_, _) => SizedBox(width: 100, height: 60, child: Text(label)),
    );

    Widget app(Widget home) => MaterialApp(
      builder: (_, child) => MovesScope(child: child!),
      home: Scaffold(body: home),
    );

    testWidgets('B closes a dialog, a sheet and a floating menu', (tester) async {
      late BuildContext at;
      await tester.pumpWidget(
        app(
          Builder(
            builder: (context) {
              at = context;
              return tap('page', autofocus: true);
            },
          ),
        ),
      );
      final opens = <Future<void> Function()>[
        () => showDialog<void>(
          context: at,
          builder: (_) => const AlertDialog(content: Text('in')),
        ),
        () => showModalBottomSheet<void>(context: at, builder: (_) => const Text('in')),
        // As a poster's options are opened (home/poster_options.dart).
        () => showGeneralDialog<void>(
          context: at,
          barrierDismissible: true,
          barrierLabel: 'Close',
          pageBuilder: (_, _, _) => const Center(child: Text('in')),
        ),
      ];
      for (final open in opens) {
        open();
        await tester.pumpAndSettle();
        expect(find.text('in'), findsOneWidget);
        await press(tester, LogicalKeyboardKey.gameButtonB);
        await tester.pumpAndSettle();
        expect(find.text('in'), findsNothing);
      }
    });

    testWidgets('B closes an open list', (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        app(
          Center(
            child: SizedBox(
              width: 300,
              child: Dropdown(
                label: 'Sort',
                options: const [Option('a', 'First', -1), Option('b', 'Second', -1)],
                chosen: const ['a'],
                onToggle: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('First'));
      await tester.pumpAndSettle();
      expect(find.text('Second'), findsOneWidget);
      await press(tester, LogicalKeyboardKey.gameButtonB);
      await tester.pumpAndSettle();
      expect(find.text('Second'), findsNothing);
    });

    test('B goes back: what\'s open first, then the way back, then Home', () {
      final router = AppRouter()
        ..go('/movies')
        ..go('/title/a');
      var open = true;
      bool closeIt() {
        final was = open;
        open = false;
        return was;
      }

      BackSteps.add(closeIt);
      addTearDown(() => BackSteps.remove(closeIt));
      expect(BackSteps.back(router), isTrue);
      expect(router.path, '/title/a', reason: 'the open thing closed first');
      expect(BackSteps.back(router), isTrue);
      expect(router.path, '/movies');
      expect(BackSteps.back(router), isTrue);
      expect(router.path, '/');
      expect(BackSteps.back(router), isFalse, reason: 'a computer stays on Home');
      var left = false;
      expect(BackSteps.back(router, leave: () => left = true), isTrue);
      expect(left, isTrue, reason: 'a phone or TV leaves, as Back does');
    });

    test('B goes back: what\'s open first, then the way back, then Home', () {
      final router = AppRouter()
        ..go('/movies')
        ..go('/title/a');
      var open = true;
      bool closeIt() {
        final was = open;
        open = false;
        return was;
      }

      BackSteps.add(closeIt);
      addTearDown(() => BackSteps.remove(closeIt));
      expect(BackSteps.back(router), isTrue);
      expect(router.path, '/title/a', reason: 'the open thing closed first');
      expect(BackSteps.back(router), isTrue);
      expect(router.path, '/movies');
      expect(BackSteps.back(router), isTrue);
      expect(router.path, '/');
      expect(BackSteps.back(router), isFalse, reason: 'a computer stays on Home');
      var left = false;
      expect(BackSteps.back(router, leave: () => left = true), isTrue);
      expect(left, isTrue, reason: 'a phone or TV leaves, as Back does');
    });

    test('a controller seen is remembered', () {
      final memory = UiMemory();
      final c = Controllers(android: false)..start(memory: memory);
      expect(c.seen, isFalse);
      c.saw();
      expect(c.seen, isTrue);
      expect(memory.get<bool>('controllerSeen'), isTrue);
      expect((Controllers(android: false)..start(memory: memory)).seen, isTrue);
    });

    test('an older copy\'s vibration and maker are let go', () {
      final dir = Directory.systemTemp.createTempSync('watcher-ui-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/ui.json')
        ..writeAsStringSync(
          '{"controllerSeen":true,"controllerVibration":false,"controllerFamily":"xbox"}',
        );
      final memory = UiMemory(file);
      expect(memory.get<bool>('controllerSeen'), isTrue);
      expect(memory.get<bool>('controllerVibration'), isNull);
      expect(memory.get<String>('controllerFamily'), isNull);
    });

    testWidgets('the mini player\'s buttons are reached with keys, and show as they are', (
      tester,
    ) async {
      var played = 0;
      await tester.pumpWidget(
        app(
          Column(
            children: [
              tap('page', autofocus: true),
              SizedBox(
                width: 360,
                height: 202,
                child: MiniFrame(
                  picture: const SizedBox.expand(),
                  progress: const SizedBox.shrink(),
                  playing: true,
                  loading: false,
                  onPlay: () => played++,
                  onExpand: () {},
                  onClose: () {},
                ),
              ),
            ],
          ),
        ),
      );
      await tester.pump();
      double shown() => tester
          .widget<Opacity>(
            find.ancestor(of: find.byIcon(Icons.pause), matching: find.byType(Opacity)).first,
          )
          .opacity;
      expect(shown(), 0);
      // Down from the page, straight below it: the box's middle button.
      await press(tester, LogicalKeyboardKey.arrowDown);
      expect(focused(), 'Pause');
      expect(shown(), 1, reason: 'the buttons show while one has the focus');
      await press(tester, LogicalKeyboardKey.gameButtonA);
      expect(played, 1);
    });
  });

  group('Controls page', () {
    List<String> titles(ControlsFor here, {bool pad = false}) => [
      for (final p in controlParts(here, pad: pad)) p.$1,
    ];

    test('a controller shows only once one has been seen, on Android and a TV', () {
      for (final here in [ControlsFor.phone, ControlsFor.tv]) {
        expect(titles(here), isNot(contains('Game controller')));
        expect(titles(here, pad: true).last, 'Game controller');
        expect(controlsSummary(here, pad: true), contains('game controllers'));
        expect(controlsSummary(here), isNot(contains('game controllers')));
      }
      // Computers don't read controllers.
      expect(titles(ControlsFor.computer, pad: true), isNot(contains('Game controller')));
      expect(controlsSummary(ControlsFor.computer, pad: true), isNot(contains('game controllers')));
      final keys = controlParts(
        ControlsFor.phone,
        pad: true,
      ).last.$2.map((k) => '${k.$1}: ${k.$2}');
      expect(keys, contains('B: Back, or close what’s open'));
    });

    testWidgets('a TV: the controller part only once one was seen, in words', (tester) async {
      tester.view.physicalSize = const Size(1280, 4000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      Future<void> page(bool pad) => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ControlsPage(here: ControlsFor.tv, pad: pad),
            ),
          ),
        ),
      );
      await page(false);
      expect(find.text('TV remote'), findsOneWidget);
      expect(find.text('Game controller'), findsNothing);
      await page(true);
      expect(find.text('Game controller'), findsOneWidget);
      expect(find.text('LB, RB'), findsWidgets);
    });
  });
}
