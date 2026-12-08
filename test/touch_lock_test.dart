// A phone's touch lock in the player: any touch shows Unlock, which unlocks, as do holding a
// finger down for a second and Android's Back; nothing else reaches the player meanwhile.
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/android/back.dart';
import 'package:watcher/design/tap.dart';
import 'package:watcher/player/watch_page.dart' show TouchLock;
import 'package:watcher/shell/router.dart';

// The player as far as the lock goes: the picture's own gestures under it, and Back closing the
// film once nothing else wants it.
class _Player extends StatefulWidget {
  const _Player();

  @override
  State<_Player> createState() => _PlayerState();
}

class _PlayerState extends State<_Player> {
  bool locked = true, left = false;
  final touches = <String>[];

  bool onBack() {
    left = true;
    return true;
  }

  @override
  void initState() {
    super.initState();
    BackSteps.add(onBack);
  }

  @override
  void dispose() {
    BackSteps.remove(onBack);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => touches.add('tap'),
        onDoubleTap: () => touches.add('double tap'),
        onScaleStart: (_) => touches.add('swipe'),
        onLongPressStart: (_) => touches.add('hold'),
      ),
      if (locked) Positioned.fill(child: TouchLock(onUnlock: () => setState(() => locked = false))),
    ],
  );
}

final _unlock = find.text('Unlock');

Future<_PlayerState> _open(WidgetTester tester) async {
  // A phone held sideways.
  tester.view.physicalSize = const Size(844, 390);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final wasTouch = touchDevice.value, wasBig = bigTargets;
  touchDevice.value = true;
  bigTargets = true;
  addTearDown(() {
    touchDevice.value = wasTouch;
    bigTargets = wasBig;
  });
  final router = AppRouter()..go('/watch/film');
  await tester.pumpWidget(
    MaterialApp(
      home: PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) BackSteps.press(router, leave: () {});
        },
        child: const TouchWatch(child: _Player()),
      ),
    ),
  );
  return tester.state<_PlayerState>(find.byType(_Player));
}

void main() {
  testWidgets('a tap shows Unlock, named, for a few seconds, and it unlocks', (tester) async {
    final player = await _open(tester);
    // Shown as touch locks, so the viewer sees where it'll be, then gone.
    expect(find.text('Unlock'), findsOneWidget);
    await tester.pump(TouchLock.showFor);
    expect(find.text('Unlock'), findsNothing);

    // A tap anywhere brings it back, and doesn't unlock by itself, even where it shows.
    await tester.tapAt(tester.getCenter(find.byType(TouchLock)) - const Offset(0, 80));
    await tester.pump();
    expect(find.text('Unlock'), findsOneWidget);
    expect(player.locked, isTrue);
    // It stays long enough to reach for.
    await tester.pump(const Duration(seconds: 3));
    expect(find.text('Unlock'), findsOneWidget);

    await tester.tap(_unlock);
    await tester.pump();
    expect(player.locked, isFalse);
    expect(find.byType(TouchLock), findsNothing);
    expect(player.touches, isEmpty);
  });

  testWidgets('Unlock sits above the middle, clear of the notes and skip buttons', (tester) async {
    await _open(tester);
    final box = tester.getRect(find.text('Unlock'));
    // Below the note at the top (Space.s10 down), above the loading circle in the middle and
    // everything along the bottom.
    expect(box.top, greaterThan(80));
    expect(box.bottom, lessThan(390 / 2 - 24));
  });

  testWidgets('holding a finger down for a second anywhere unlocks', (tester) async {
    final player = await _open(tester);
    await tester.pump(TouchLock.showFor);
    final hold = await tester.startGesture(const Offset(700, 300));
    await tester.pump(const Duration(milliseconds: 600));
    expect(player.locked, isTrue, reason: 'a short hold is just a touch');
    await tester.pump(const Duration(milliseconds: 500));
    expect(player.locked, isFalse);
    await hold.up();
    await tester.pump();
    expect(player.touches, isEmpty, reason: 'the finger lifting does nothing to the player');
  });

  testWidgets('Back unlocks first, and only the next Back leaves', (tester) async {
    final player = await _open(tester);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect((player.locked, player.left), (false, false));
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(player.left, isTrue);
  });

  testWidgets('nothing else reaches the player while locked', (tester) async {
    final player = await _open(tester);
    await tester.pump(TouchLock.showFor);
    const at = Offset(120, 200);
    await tester.tapAt(at);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(at);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.dragFrom(at, const Offset(0, -150));
    await tester.pump();
    await tester.dragFrom(const Offset(420, 300), const Offset(300, 0));
    await tester.pump();
    final hold = await tester.startGesture(const Offset(760, 330));
    await tester.pump(const Duration(milliseconds: 700));
    await hold.up();
    await tester.pump(TouchLock.showFor);
    expect(player.touches, isEmpty);
    expect(player.locked, isTrue);
  });
}
