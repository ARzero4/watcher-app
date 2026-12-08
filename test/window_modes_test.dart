// Fullscreen and picture in picture, with a pretend window: every way in and out, from
// maximized, from one to the other, two presses at once, the system's own fullscreen, the
// session ending, double clicks, and the window remembered on Linux's events.
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/shell/window_bar.dart';

const screen = Rect.fromLTWH(0, 0, 1920, 1080);
const start = Rect.fromLTWH(100, 100, 1280, 720);

// Behaves as each system's window does: Windows' runner saves the window and puts it back
// itself; Linux and macOS change size a moment after they're asked.
class FakeWindow extends WindowHost {
  FakeWindow(this.desk, {this.maximized = false});

  @override
  final Desk desk;
  bool maximized;
  bool minimized = false;
  bool onTop = false;
  bool systemFull = false;
  Rect normal = start;
  Rect? shown;
  Size minimum = const Size(360, 480);
  String mode = 'normal';
  (Rect, bool)? saved;
  Rect? beforeFull;
  final calls = <String>[];

  Rect get frame => shown ?? (maximized ? screen : normal);

  Future<void> later() => Future<void>.delayed(const Duration(milliseconds: 5));

  @override
  Future<bool> isMaximized() async => maximized;

  @override
  Future<bool> isMinimized() async => minimized;

  @override
  Future<void> maximize() async {
    calls.add('maximize');
    await later();
    maximized = true;
  }

  @override
  Future<void> unmaximize() async {
    calls.add('unmaximize');
    await later();
    maximized = false;
  }

  @override
  Future<Rect> bounds() async => frame;

  @override
  Future<(Rect, double)?> pixelFrame() async => null;

  @override
  Future<void> setAlwaysOnTop(bool on) async {
    calls.add('onTop $on');
    onTop = on;
  }

  @override
  Future<void> setMinimumSize(Size size) async => minimum = size;

  @override
  Future<void> toCorner(Size size) async {
    calls.add('corner');
    shown = Rect.fromLTWH(
      screen.right - size.width,
      screen.bottom - size.height,
      size.width,
      size.height,
    );
  }

  @override
  Future<void> putBack(Rect bounds) async {
    calls.add('putBack');
    shown = null;
    normal = bounds;
  }

  @override
  Future<void> systemFullScreen(bool on) async {
    calls.add('system $on');
    await later();
    if (on) {
      beforeFull = frame;
      shown = screen;
    } else {
      shown = null;
    }
    systemFull = on;
  }

  @override
  Future<void> pixelMode(String mode, {Size pip = const Size(480, 270)}) async {
    calls.add('mode $mode');
    await later();
    if (mode == 'normal') {
      if (this.mode == 'normal') return;
      shown = null;
      maximized = saved!.$2;
      normal = saved!.$1;
    } else {
      if (this.mode == 'normal') saved = (normal, maximized);
      maximized = false;
      shown = mode == 'fullscreen' ? screen : Rect.fromLTWH(1400, 780, pip.width, pip.height);
    }
    this.mode = mode;
  }

  @override
  Future<void> phoneFullscreen(bool on) async => calls.add('phone $on');
}

void main() {
  late FakeWindow window;
  final real = windowHost;

  void use(FakeWindow w) {
    resetWindowModes();
    window = w;
    windowHost = w;
  }

  tearDown(() {
    resetWindowModes();
    windowHost = real;
  });

  group('Windows', () {
    test('fullscreen fills the screen on top, and leaving puts the window back', () async {
      use(FakeWindow(Desk.windows));
      final going = setFullscreen(true);
      // Said at once, before the window has changed.
      expect(inFullscreen, isTrue);
      await going;
      expect(window.frame, screen);
      expect(window.onTop, isTrue);
      await setFullscreen(false);
      expect(window.frame, start);
      expect(window.onTop, isFalse);
      expect(window.mode, 'normal');
    });

    test('a maximized window comes back maximized from fullscreen and the small window', () async {
      use(FakeWindow(Desk.windows, maximized: true));
      await setFullscreen(true);
      await setFullscreen(false);
      expect(window.maximized, isTrue);
      await setPictureInPicture(true);
      // Small and movable: no longer maximized while it's the small window.
      expect(window.maximized, isFalse);
      expect(window.frame.width, 480);
      await setPictureInPicture(false);
      expect(window.maximized, isTrue);
      expect(window.normal, start);
    });

    test(
      'the small window is on top with a smaller least size, and back to normal after',
      () async {
        use(FakeWindow(Desk.windows));
        await setPictureInPicture(true);
        expect(inPip, isTrue);
        expect(window.onTop, isTrue);
        expect(window.minimum, const Size(240, 135));
        await setPictureInPicture(false);
        expect(window.onTop, isFalse);
        expect(window.minimum, const Size(360, 480));
        expect(window.frame, start);
      },
    );

    test('fullscreen to the small window and back to fullscreen, never both at once', () async {
      use(FakeWindow(Desk.windows));
      await setFullscreen(true);
      await setPictureInPicture(true);
      expect(inFullscreen, isFalse);
      expect(inPip, isTrue);
      expect(window.frame.width, 480);
      await setFullscreen(true);
      expect(inPip, isFalse);
      expect(window.frame, screen);
      await setFullscreen(false);
      expect(window.frame, start);
      expect(window.minimum, const Size(360, 480));
      expect(window.onTop, isFalse);
    });

    test('two presses at once are done in turn, ending as the window was', () async {
      use(FakeWindow(Desk.windows));
      final first = setPictureInPicture(true);
      final second = setPictureInPicture(false);
      await Future.wait([first, second]);
      expect(inPip, isFalse);
      expect(window.frame, start);
      expect(window.onTop, isFalse);
      expect(window.minimum, const Size(360, 480));
      // And Esc while fullscreen is still coming isn't lost.
      final going = setFullscreen(true);
      final leaving = setFullscreen(false);
      await Future.wait([going, leaving]);
      expect(window.frame, start);
      expect(window.calls.where((c) => c == 'mode fullscreen'), hasLength(1));
    });

    test('the session ending mid-film puts the whole window back', () async {
      use(FakeWindow(Desk.windows));
      await setFullscreen(true);
      await leaveWindowModes();
      expect(inFullscreen, isFalse);
      expect(window.frame, start);
      expect(window.onTop, isFalse);
      await setPictureInPicture(true);
      await leaveWindowModes();
      expect(inPip, isFalse);
      expect(window.frame, start);
    });

    test('the next episode keeps the mode, which is the window\'s and not a player\'s', () async {
      use(FakeWindow(Desk.windows));
      await setPictureInPicture(true);
      // The next episode's player reads the window's state as it opens.
      expect(inPip, isTrue);
      expect(window.calls.where((c) => c.startsWith('mode')), ['mode pip']);
    });
  });

  group('Linux and macOS', () {
    test('the small window from maximized leaves maximized first and goes back to it', () async {
      use(FakeWindow(Desk.linux, maximized: true));
      await setPictureInPicture(true);
      expect(window.calls.take(2), ['unmaximize', 'onTop true']);
      expect(window.frame.width, 480);
      await setPictureInPicture(false);
      expect(window.maximized, isTrue);
      expect(window.normal, start);
    });

    test(
      'the small window straight from fullscreen keeps the size from before fullscreen',
      () async {
        use(FakeWindow(Desk.mac));
        await setFullscreen(true);
        expect(window.frame, screen);
        await setPictureInPicture(true);
        expect(window.calls, containsAllInOrder(['system false', 'corner']));
        await setPictureInPicture(false);
        expect(window.frame, start);
      },
    );

    test('the system\'s own fullscreen is followed, but not while Watcher changes it', () async {
      use(FakeWindow(Desk.mac));
      followSystemFullscreen(true);
      expect(inFullscreen, isTrue);
      followSystemFullscreen(false);
      expect(inFullscreen, isFalse);
      // Watcher's own leaving: the system's word that it entered, arriving late, is ignored.
      final going = setFullscreen(true);
      final leaving = setFullscreen(false);
      await Future<void>.delayed(const Duration(milliseconds: 2));
      followSystemFullscreen(true);
      await Future.wait([going, leaving]);
      expect(inFullscreen, isFalse);
    });

    test('a phone hides its bars and turns sideways, with no small window of Watcher\'s', () async {
      use(FakeWindow(Desk.android));
      await setFullscreen(true);
      await setPictureInPicture(true);
      expect(inPip, isFalse);
      await setFullscreen(false);
      expect(window.calls, ['phone true', 'phone false']);
    });
  });

  group('double clicks', () {
    test('three quick clicks are one double click', () {
      final clicks = DoubleClick();
      final t = DateTime(2026, 11, 10, 20);
      expect(clicks.add(t), isFalse);
      expect(clicks.add(t.add(const Duration(milliseconds: 150))), isTrue);
      expect(clicks.add(t.add(const Duration(milliseconds: 280))), isFalse);
      expect(clicks.add(t.add(const Duration(milliseconds: 400))), isTrue);
      // Slow clicks are two single ones.
      expect(clicks.add(t.add(const Duration(seconds: 2))), isFalse);
      expect(clicks.add(t.add(const Duration(seconds: 3))), isFalse);
    });

    testWidgets('in fullscreen the player\'s bar doesn\'t move the window; a double click leaves', (
      tester,
    ) async {
      use(FakeWindow(Desk.windows));
      var doubled = 0;
      Future<void> show(Widget drag) => tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(child: SizedBox(width: 200, height: 40, child: drag)),
        ),
      );
      fullscreen.value = true;
      await show(WindowDrag(onDoubleTap: () => doubled++));
      final detector = tester.widget<GestureDetector>(find.byType(GestureDetector));
      expect(detector.onPanStart, isNull);
      await tester.tap(find.byType(WindowDrag));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.byType(WindowDrag));
      await tester.pumpAndSettle();
      expect(doubled, 1);
      // The header's own strip does nothing at all in fullscreen.
      await show(const WindowDrag());
      expect(find.byType(GestureDetector), findsNothing);
      // Out of fullscreen it moves the window again.
      fullscreen.value = false;
      await show(WindowDrag(onDoubleTap: () => doubled++));
      expect(tester.widget<GestureDetector>(find.byType(GestureDetector)).onPanStart, isNotNull);
    });
  });

  group('the remembered window', () {
    late Directory folder;
    setUp(() => folder = Directory.systemTemp.createTempSync('watcher-window-'));
    tearDown(() => folder.deleteSync(recursive: true));

    test('Linux\'s move and resize events are saved, once the window is still', () async {
      use(FakeWindow(Desk.linux));
      final file = File('${folder.path}/window.json');
      final memory = WindowMemory(file, host: window, wait: const Duration(milliseconds: 20));
      window.normal = const Rect.fromLTWH(50, 60, 1000, 700);
      memory.onWindowResize();
      memory.onWindowMove();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(jsonDecode(file.readAsStringSync()), {
        'maximized': false,
        'x': 50.0,
        'y': 60.0,
        'width': 1000.0,
        'height': 700.0,
      });
    });

    test('a change still waiting when the window closes is saved', () async {
      use(FakeWindow(Desk.linux));
      final file = File('${folder.path}/window.json');
      final memory = WindowMemory(file, host: window, wait: const Duration(seconds: 5));
      memory.onWindowMove();
      await memory.saveNow();
      expect(file.existsSync(), isTrue);
    });

    test('the small window and fullscreen are never saved as the next start size', () async {
      use(FakeWindow(Desk.linux));
      final file = File('${folder.path}/window.json');
      final memory = WindowMemory(file, host: window, wait: const Duration(milliseconds: 10));
      await setPictureInPicture(true);
      // Made bigger than the usual least size, still the small window.
      window.shown = const Rect.fromLTWH(900, 500, 800, 450);
      memory.onWindowResize();
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(file.existsSync(), isFalse);
      await setPictureInPicture(false);
      await setFullscreen(true);
      memory.onWindowResize();
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(file.existsSync(), isFalse);
    });
  });
}
