// The player's keys and its "Next episode starts in" (docs/audit-2026-12-19.md, items 1, 2, 4
// and 34). The page itself needs mpv, so what's checked here is what it decides by.
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/player_menu.dart' show playerKeys;
import 'package:watcher/player/watch_page.dart' show WatchPageState;

void main() {
  test('Back, the modifiers and the volume keys are left to others, and bring nothing up', () {
    for (final key in [
      LogicalKeyboardKey.goBack,
      LogicalKeyboardKey.browserBack,
      LogicalKeyboardKey.altLeft,
      LogicalKeyboardKey.shiftRight,
      LogicalKeyboardKey.controlLeft,
      LogicalKeyboardKey.metaLeft,
      LogicalKeyboardKey.audioVolumeUp,
      LogicalKeyboardKey.audioVolumeDown,
      LogicalKeyboardKey.audioVolumeMute,
    ]) {
      expect(WatchPageState.leavesKey(key), isTrue, reason: key.debugName);
    }
    // The player's own keys are still its own: Esc and a controller's B step back there.
    for (final key in [
      LogicalKeyboardKey.escape,
      LogicalKeyboardKey.gameButtonB,
      LogicalKeyboardKey.arrowLeft,
      LogicalKeyboardKey.select,
      LogicalKeyboardKey.space,
      LogicalKeyboardKey.keyK,
    ]) {
      expect(WatchPageState.leavesKey(key), isFalse, reason: key.debugName);
    }
  });

  test('V cycles audio tracks on a computer only', () {
    expect(WatchPageState.cyclesSoundTrackKey(LogicalKeyboardKey.keyV, computer: true), isTrue);
    expect(WatchPageState.cyclesSoundTrackKey(LogicalKeyboardKey.keyV, computer: false), isFalse);
    expect(
      WatchPageState.cyclesSoundTrackKey(LogicalKeyboardKey.mediaAudioTrack, computer: false),
      isTrue,
    );
    expect(playerKeys, contains(('C', 'Subtitles on or off')));
    expect(playerKeys, contains(('V', 'Next audio track')));
  });

  test('the countdown stands still out of sight, unless the sound goes on there', () {
    expect(WatchPageState.countdownWaits(hidden: true, soundGoesOn: false), isTrue);
    expect(WatchPageState.countdownWaits(hidden: true, soundGoesOn: true), isFalse);
    expect(WatchPageState.countdownWaits(hidden: false, soundGoesOn: false), isFalse);
  });

  // The way the player takes back a key that reached something else (onLostKey): the focus moved
  // at once, and the key left to the focus system, reaches the player once and nothing else.
  testWidgets('a key taken back from a button inside reaches the player once', (tester) async {
    final player = FocusNode(), button = FocusNode();
    addTearDown(player.dispose);
    addTearDown(button.dispose);
    var toPlayer = 0, toButton = 0;
    bool takeBack(KeyEvent e) {
      if (e is KeyUpEvent || !player.hasFocus || FocusManager.instance.primaryFocus == player) {
        return false;
      }
      player.requestFocus();
      FocusManager.instance.applyFocusChangesIfNeeded();
      return false;
    }

    HardwareKeyboard.instance.addHandler(takeBack);
    addTearDown(() => HardwareKeyboard.instance.removeHandler(takeBack));
    await tester.pumpWidget(
      MaterialApp(
        home: Focus(
          focusNode: player,
          onKeyEvent: (_, e) {
            if (e is KeyDownEvent) toPlayer++;
            return KeyEventResult.handled;
          },
          child: Focus(
            focusNode: button,
            onKeyEvent: (_, e) {
              if (e is KeyDownEvent) toButton++;
              return KeyEventResult.ignored;
            },
            child: const SizedBox(),
          ),
        ),
      ),
    );
    button.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    expect((toPlayer, toButton), (1, 0));
    expect(FocusManager.instance.primaryFocus, player);
  });
}
