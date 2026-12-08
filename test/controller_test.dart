// Game controllers (input/controller.dart, moves.dart, rumble.dart): what a controller reports
// becomes the app's own keys, with a dead middle and key repeat; the focus moves with them and
// a controller buzzes for it (a tick, or a bump at an edge); B closes dialogs, sheets and lists
// and goes back; the vibration keeps to its limits and its switch; the Controls page shows a
// controller only once one has been seen, its buttons named by its maker.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gamepads/gamepads.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watcher/android/back.dart';
import 'package:watcher/browse/dropdown.dart';
import 'package:watcher/data/filters.dart' show Option;
import 'package:watcher/data/ui_memory.dart';
import 'package:watcher/design/tap.dart';
import 'package:watcher/input/controller.dart';
import 'package:watcher/input/moves.dart';
import 'package:watcher/input/rumble.dart';
import 'package:watcher/player/mini_player.dart';
import 'package:watcher/shell/controls_page.dart';
import 'package:watcher/shell/router.dart';

typedef Sent = List<(String, Effect)>;

void main() {
  group('sticks', () {
    test('a stick presses past 0.55 and lets go only under 0.35', () {
      expect(stickWay(0.5, 0, null), isNull);
      expect(stickWay(0.6, 0, null), PadKey.right);
      expect(stickWay(0.4, 0, PadKey.right), PadKey.right);
      expect(stickWay(0.3, 0, PadKey.right), isNull);
      expect(stickWay(0, -0.9, null), PadKey.down);
      expect(stickWay(-0.9, 0.1, null), PadKey.left);
    });

    test('only the axis pushed furthest counts, so a diagonal doesn\'t zig-zag', () {
      expect(stickWay(0.7, 0.6, null), PadKey.right);
      expect(stickWay(0.6, 0.5, PadKey.right), PadKey.right);
      expect(stickWay(0.6, 0.62, PadKey.right), PadKey.up);
      expect(stickWay(0.45, 0.45, PadKey.up), PadKey.up, reason: 'a tie keeps the way held');
    });
  });

  group('keys', () {
    late List<PadPress> got;
    late PadKeys keys;

    setUp(() {
      got = [];
      keys = PadKeys(got.add);
    });

    String said() => [for (final p in got) '${p.key.name} ${p.phase.name}'].join(', ');

    testWidgets('a held direction repeats after 400 ms, then every 110, every 60 after 1.5 s', (
      tester,
    ) async {
      final times = <int>[];
      var t = 0;
      final timed = PadKeys((p) {
        if (p.phase == KeyPhase.repeat) times.add(t);
      });
      timed.button('p', GamepadButton.dpadDown, true);
      while (t < 1700) {
        t++;
        await tester.pump(const Duration(milliseconds: 1));
      }
      timed.button('p', GamepadButton.dpadDown, false);
      expect(times.take(3), [400, 510, 620]);
      expect(times, contains(1500));
      expect(times[times.indexOf(1500) + 1], 1560);
      final count = times.length;
      await tester.pump(const Duration(seconds: 1));
      expect(times.length, count, reason: 'let go, it stops');
    });

    test('the left stick: a dead middle with a margin, and one way at a time', () {
      keys.axis('p', GamepadAxis.leftStickX, 0.5);
      expect(got, isEmpty);
      keys.axis('p', GamepadAxis.leftStickX, 0.6);
      keys.axis('p', GamepadAxis.leftStickX, 0.4);
      keys.axis('p', GamepadAxis.leftStickY, 0.3);
      expect(said(), 'right down');
      keys.axis('p', GamepadAxis.leftStickY, 0.7);
      expect(said(), 'right down, right up, up down');
      keys.axis('p', GamepadAxis.leftStickY, 0.1);
      keys.axis('p', GamepadAxis.leftStickX, 0.1);
      expect(said(), 'right down, right up, up down, up up');
    });

    test('the D-pad wins over the stick while it\'s held', () {
      keys.axis('p', GamepadAxis.leftStickX, 0.9);
      keys.button('p', GamepadButton.dpadUp, true);
      keys.button('p', GamepadButton.dpadUp, false);
      expect(said(), 'right down, right up, up down, up up, right down');
    });

    test('the same key from two controllers goes down and up once', () {
      keys.button('one', GamepadButton.a, true);
      keys.button('two', GamepadButton.a, true);
      keys.button('one', GamepadButton.a, false);
      expect(said(), 'a down');
      keys.button('two', GamepadButton.a, false);
      expect(said(), 'a down, a up');
    });

    test('triggers press at half way and let go under 0.3; a controller gone lets go', () {
      keys.axis('p', GamepadAxis.leftTrigger, 0.6);
      keys.axis('p', GamepadAxis.leftTrigger, 0.4);
      keys.axis('p', GamepadAxis.leftTrigger, 0.2);
      expect(said(), 'lt down, lt up');
      got.clear();
      keys.button('p', GamepadButton.b, true);
      keys.button('p', GamepadButton.dpadLeft, true);
      keys.axis('p', GamepadAxis.rightTrigger, 1);
      keys.release('p');
      expect(said(), 'b down, left down, rt down, b up, left up, rt up');
    });

    test('the right stick has a dead middle, and up is up', () {
      final at = <Offset>[];
      keys.onStick = (_, o) => at.add(o);
      keys.axis('p', GamepadAxis.rightStickY, 0.1);
      keys.axis('p', GamepadAxis.rightStickY, 0.8);
      expect(at, [Offset.zero, const Offset(0, -0.8)]);
    });
  });

  group('rumble', () {
    late Sent sent;
    late Rumble r;
    var now = 0;

    setUp(() {
      sent = [];
      now = 0;
      r = Rumble(send: (pad, e) => sent.add((pad, e)), nowMs: () => now)..pad = 'p';
    });

    test('at most 8 effects a second', () {
      for (var i = 0; i < 20; i++) {
        r.buzz(Buzz.ok);
      }
      expect(sent, hasLength(8));
      now = 1000;
      r.buzz(Buzz.ok);
      expect(sent, hasLength(9));
    });

    test('seek steps: at most one every 150 ms, and every third while held', () {
      r.buzz(Buzz.seek);
      now = 100;
      r.buzz(Buzz.seek);
      expect(sent, hasLength(1));
      now = 300;
      r.buzz(Buzz.seek);
      expect(sent, hasLength(2));
      for (var i = 1; i <= 3; i++) {
        now += 200;
        r.buzz(Buzz.seek, repeat: true);
      }
      expect(sent, hasLength(3));
    });

    test('a held move ticks on its first step and every third', () {
      r.buzz(Buzz.tick);
      for (var i = 0; i < 6; i++) {
        now += 200;
        r.buzz(Buzz.tick, repeat: true);
      }
      expect(sent, hasLength(3));
      expect(sent.first.$2, buzzEffects[Buzz.tick]);
    });

    test('while a film plays, only what was meant', () {
      r.filmPlaying = () => true;
      final went = <Buzz>[];
      for (final b in Buzz.values) {
        now += 200;
        if (r.buzz(b)) went.add(b);
      }
      expect(went, [Buzz.ok, Buzz.hold, Buzz.seek, Buzz.play]);
    });

    test('nothing when off, with no controller pressing, or behind another window', () {
      r.on = false;
      expect(r.buzz(Buzz.ok), isFalse);
      r
        ..on = true
        ..pad = null;
      expect(r.buzz(Buzz.ok), isFalse);
      r
        ..pad = 'p'
        ..focused = false;
      expect(r.buzz(Buzz.ok), isFalse);
      expect(sent, isEmpty);
    });

    testWidgets('holding OK is two pulses, 60 ms apart', (tester) async {
      r.buzz(Buzz.hold);
      expect(sent, hasLength(1));
      await tester.pump(const Duration(milliseconds: Rumble.holdGap));
      expect(sent, hasLength(2));
      expect(sent.last.$1, 'p', reason: 'only the controller that pressed');
    });
  });

  group('the app', () {
    late Sent sent;
    late Controllers c;

    Future<void> setUpPads(WidgetTester tester, {UiMemory? memory}) async {
      sent = [];
      var now = 0;
      c = Controllers(
        send: (pad, e) => sent.add((pad, e)),
        nowMs: () => now += 200,
        bridged: true,
        android: false,
      )..start(memory: memory, listen: false);
      Controllers.shared = c;
      addTearDown(() {
        c.stop();
        Controllers.shared = Controllers();
      });
    }

    Future<void> press(WidgetTester tester, GamepadButton b) async {
      c.hear('pad1', button: b);
      await tester.pump();
      c.hear('pad1', button: b, value: 0);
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

    testWidgets('the D-pad moves the focus: a tick for a move, one bump at the edge', (
      tester,
    ) async {
      await setUpPads(tester);
      await tester.pumpWidget(app(Row(children: [tap('0', autofocus: true), tap('1'), tap('2')])));
      await tester.pump();
      expect(focused(), '0');
      await press(tester, GamepadButton.dpadRight);
      expect(focused(), '1');
      expect(sent.single, ('pad1', buzzEffects[Buzz.tick]));
      await press(tester, GamepadButton.dpadRight);
      expect(focused(), '2');
      sent.clear();
      // Held against the edge: one bump, not one for every repeat.
      c.hear('pad1', button: GamepadButton.dpadRight);
      await tester.pump(const Duration(milliseconds: 900));
      c.hear('pad1', button: GamepadButton.dpadRight, value: 0);
      await tester.pump();
      expect(focused(), '2');
      expect(sent, [('pad1', buzzEffects[Buzz.bump])]);
    });

    testWidgets('a held stick keeps moving, with the key repeat', (tester) async {
      await setUpPads(tester);
      await tester.pumpWidget(
        app(
          SingleChildScrollView(
            child: Column(children: [for (var i = 0; i < 8; i++) tap('$i', autofocus: i == 0)]),
          ),
        ),
      );
      await tester.pump();
      c.hear('pad1', axis: GamepadAxis.leftStickY, value: -0.9);
      for (var t = 0; t < 650; t += 10) {
        await tester.pump(const Duration(milliseconds: 10));
      }
      c.hear('pad1', axis: GamepadAxis.leftStickY, value: 0);
      await tester.pump();
      // Down at once, then at 400, 510 and 620 ms.
      expect(focused(), '4');
      expect(HardwareKeyboard.instance.logicalKeysPressed, isEmpty);
    });

    testWidgets('A presses, and a keyboard\'s keys never buzz', (tester) async {
      await setUpPads(tester);
      var pressed = 0;
      await tester.pumpWidget(
        app(
          Tap(
            label: 'x',
            autofocus: true,
            onTap: () => pressed++,
            builder: (_, _) => const SizedBox(width: 100, height: 60),
          ),
        ),
      );
      await tester.pump();
      await press(tester, GamepadButton.a);
      expect(pressed, 1);
      expect(sent.single.$2, buzzEffects[Buzz.ok]);
      sent.clear();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(pressed, 2);
      expect(sent, isEmpty);
    });

    testWidgets('Y opens a poster\'s options at once', (tester) async {
      await setUpPads(tester);
      var held = 0;
      await tester.pumpWidget(
        app(
          Tap(
            label: 'poster',
            autofocus: true,
            onTap: () {},
            onHold: () => held++,
            builder: (_, _) => const SizedBox(width: 100, height: 150),
          ),
        ),
      );
      await tester.pump();
      await press(tester, GamepadButton.y);
      expect(held, 1);
      // Its two pulses.
      await tester.pump(const Duration(milliseconds: Rumble.holdGap));
      expect(sent.map((s) => s.$2), [buzzEffects[Buzz.hold], buzzEffects[Buzz.hold]]);
    });

    testWidgets('B closes a dialog, a sheet and a floating menu', (tester) async {
      await setUpPads(tester);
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
        await press(tester, GamepadButton.b);
        await tester.pumpAndSettle();
        expect(find.text('in'), findsNothing);
      }
    });

    testWidgets('B closes an open list', (tester) async {
      await setUpPads(tester);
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
                single: true,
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
      await press(tester, GamepadButton.b);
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

    testWidgets('behind another window: nothing is read, and held keys come up', (tester) async {
      await setUpPads(tester);
      await tester.pumpWidget(app(tap('0', autofocus: true)));
      c.hear('pad1', button: GamepadButton.a);
      await tester.pump();
      expect(HardwareKeyboard.instance.logicalKeysPressed, {LogicalKeyboardKey.gameButtonA});
      c.didChangeAppLifecycleState(AppLifecycleState.inactive);
      await tester.pump();
      expect(HardwareKeyboard.instance.logicalKeysPressed, isEmpty);
      c.hear('pad1', button: GamepadButton.x);
      await tester.pump();
      expect(HardwareKeyboard.instance.logicalKeysPressed, isEmpty);
      c.didChangeAppLifecycleState(AppLifecycleState.resumed);
      c.hear('pad1', button: GamepadButton.x, value: 0);
      await tester.pump();
      expect(HardwareKeyboard.instance.logicalKeysPressed, isEmpty);
    });

    testWidgets('the vibration switch is kept, and a controller seen is remembered', (
      tester,
    ) async {
      final memory = UiMemory();
      await setUpPads(tester, memory: memory);
      expect(c.seen, isFalse);
      expect(c.canVibrate, isFalse);
      expect(c.vibration, isTrue, reason: 'on unless turned off');
      c.saw(vendor: 0x054C, vibrates: true);
      expect(c.seen, isTrue);
      expect(c.canVibrate, isTrue);
      expect(c.family, PadFamily.playStation);
      c.vibration = false;
      expect(memory.get<bool>('controllerVibration'), isFalse);
      await tester.pumpWidget(app(tap('0', autofocus: true)));
      await press(tester, GamepadButton.a);
      expect(sent, isEmpty);
      c.stop();
      final again = Controllers(send: (p, e) => sent.add((p, e)), bridged: true, android: false)
        ..start(memory: memory, listen: false);
      addTearDown(again.stop);
      expect(again.seen, isTrue);
      expect(again.vibration, isFalse);
      expect(again.family, PadFamily.playStation);
    });

    testWidgets('the mini player\'s buttons are reached with keys, and show as they are', (
      tester,
    ) async {
      await setUpPads(tester);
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
      await press(tester, GamepadButton.dpadDown);
      expect(focused(), 'Pause');
      expect(shown(), 1, reason: 'the buttons show while one has the focus');
      await press(tester, GamepadButton.a);
      expect(played, 1);
    });
  });

  group('Controls page', () {
    List<String> titles(ControlsFor here, {bool pad = false}) => [
      for (final p in controlParts(here, pad: pad)) p.$1,
    ];

    test('a controller shows only once one has been seen here', () {
      for (final here in ControlsFor.values) {
        expect(titles(here), isNot(contains('Game controller')));
        expect(titles(here, pad: true).last, 'Game controller');
        expect(controlsSummary(here, pad: true), contains('game controllers'));
        expect(controlsSummary(here), isNot(contains('game controllers')));
      }
      String keys(ControlsFor here) =>
          controlParts(here, pad: true).last.$2.map((k) => '${k.$1}: ${k.$2}').join('\n');
      expect(keys(ControlsFor.computer), contains('Right stick: Volume'));
      expect(keys(ControlsFor.tv), isNot(contains('Right stick: Volume')));
      expect(keys(ControlsFor.phone), contains('B: Back'));
    });

    test('buttons are named by their maker, face buttons by place', () {
      expect(padLabel('A', PadFamily.xbox)!.text, 'A');
      expect(padLabel('A', PadFamily.playStation)!.said, 'Cross');
      expect(padLabel('Y', PadFamily.playStation)!.text, '△');
      // A Nintendo controller's bottom button says B: it's still the one that picks.
      expect(padLabel('A', PadFamily.nintendo)!.text, 'B');
      expect(padLabel('RT', PadFamily.nintendo)!.text, 'ZR');
      expect(padLabel('LB', PadFamily.playStation)!.text, 'L1');
      expect(padLabel('Start', PadFamily.xbox)!.said, 'Menu');
      expect(padLabel('Right stick', PadFamily.xbox), isNull);
    });

    Future<void> page(WidgetTester tester, ControlsPage p) async {
      tester.view.physicalSize = const Size(1280, 4000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: SingleChildScrollView(child: p)),
        ),
      );
    }

    testWidgets('a computer: the controller drawn by maker, with the Steam line', (tester) async {
      await page(
        tester,
        const ControlsPage(
          here: ControlsFor.computer,
          mac: false,
          pad: true,
          family: PadFamily.playStation,
        ),
      );
      expect(find.text('Game controller'), findsOneWidget);
      expect(find.text('✕'), findsWidgets);
      expect(find.text('R2'), findsWidgets);
      expect(find.text(steamNote), findsOneWidget);
      expect(find.byType(PadCap), findsWidgets);
    });

    testWidgets('a TV with no controller seen: no controller part', (tester) async {
      await page(tester, const ControlsPage(here: ControlsFor.tv, pad: false));
      expect(find.text('TV remote'), findsOneWidget);
      expect(find.text('Game controller'), findsNothing);
      await page(
        tester,
        const ControlsPage(here: ControlsFor.tv, pad: true, family: PadFamily.nintendo),
      );
      expect(find.text('Game controller'), findsOneWidget);
      expect(find.text('ZL'), findsWidgets);
      expect(find.text(steamNote), findsNothing);
    });
  });
}
