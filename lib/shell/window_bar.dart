// Watcher draws its own window frame: no system title bar, slim buttons in the top corner, and
// the window moves by dragging the header. A Mac keeps its own three buttons.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';
import 'package:screen_retriever/screen_retriever.dart';
import 'package:window_manager/window_manager.dart';

import '../data/safe_write.dart';
import '../design/tap.dart';
import '../design/tokens.dart';

const _buttonWidth = 46.0;
const _edgeGap = 6.0;
const _close = Color(0xFFC42B1C);
const buttonsHeight = 32.0;
final _ownButtons = Platform.isWindows || Platform.isLinux;

// Room the header leaves for the window's buttons, on either side.
double get buttonsWidth => _ownButtons ? _buttonWidth * 3 + _edgeGap + Space.s2 : 0;
double get macButtonsWidth => Platform.isMacOS ? 80 : 0;

// The smallest the window may be made, and the smallest the picture-in-picture window may be.
const _normalMinimum = Size(360, 480);
const _pipMinimum = Size(240, 135);
const _pipSize = Size(480, 270);

Future<void> setUpWindow() async {
  if (!_ownButtons && !Platform.isMacOS) return;
  await windowManager.ensureInitialized();
  await windowManager.setTitleBarStyle(
    TitleBarStyle.hidden,
    windowButtonVisibility: Platform.isMacOS,
  );
  await windowManager.setMinimumSize(_normalMinimum);
  windowMaximized.value = await windowManager.isMaximized();
  windowManager.addListener(_Maximized());
  if (Platform.isWindows) windowManager.addListener(_AboveTaskbar());
  if (Platform.isMacOS || Platform.isLinux) windowManager.addListener(_FollowSystem());
  await WindowMemory.start();
}

// Whether the window is maximized, known before the buttons are first drawn, so the maximize
// button shows the right shape from the start.
final windowMaximized = ValueNotifier<bool>(false);

class _Maximized with WindowListener {
  @override
  void onWindowMaximize() => windowMaximized.value = true;

  @override
  void onWindowUnmaximize() => windowMaximized.value = false;
}

// Which system the window is on, as the fullscreen and picture-in-picture steps differ by it.
enum Desk { windows, linux, mac, android, other }

// What the fullscreen and picture-in-picture steps ask of the window. The app's own is
// [SystemWindow]; tests give a pretend one.
abstract class WindowHost {
  Desk get desk;
  // Wayland doesn't let a window place itself or keep itself on top.
  bool get wayland => false;
  Future<bool> isMaximized();
  Future<bool> isMinimized();
  Future<void> maximize();
  // Completes once the window has left maximized.
  Future<void> unmaximize();
  // In the window library's units.
  Future<Rect> bounds();
  // The window's edges in the screen's own pixels, with its monitor's scaling (Windows only).
  Future<(Rect, double)?> pixelFrame();
  Future<void> setAlwaysOnTop(bool on);
  Future<void> setMinimumSize(Size size);
  // Linux and macOS: the small window, in the corner of the screen.
  Future<void> toCorner(Size size);
  // Linux and macOS: back where it was, or in the middle of the main screen when that place is
  // on no screen any more.
  Future<void> putBack(Rect bounds);
  // Linux and macOS: the system's own fullscreen. Completes once the window has changed, so its
  // size read next is the new one.
  Future<void> systemFullScreen(bool on);
  // Windows: the runner fills the monitor ("fullscreen"), shrinks to the corner ("pip"), or puts
  // the window back as it was before either ("normal"), all in the screen's own pixels.
  Future<void> pixelMode(String mode, {Size pip = _pipSize});
  // Android: the bars hidden and the screen turned sideways, or back.
  Future<void> phoneFullscreen(bool on);
}

class SystemWindow extends WindowHost {
  @override
  final Desk desk = Platform.isWindows
      ? Desk.windows
      : Platform.isLinux
      ? Desk.linux
      : Platform.isMacOS
      ? Desk.mac
      : Platform.isAndroid
      ? Desk.android
      : Desk.other;

  @override
  bool get wayland =>
      Platform.isLinux &&
      Platform.environment['XDG_SESSION_TYPE'] == 'wayland' &&
      Platform.environment['GDK_BACKEND'] != 'x11';

  @override
  Future<bool> isMaximized() => windowManager.isMaximized();

  @override
  Future<bool> isMinimized() => windowManager.isMinimized();

  @override
  Future<void> maximize() => windowManager.maximize();

  @override
  Future<void> unmaximize() async {
    await windowManager.unmaximize();
    // Linux and macOS change the window a moment after they're asked.
    for (var i = 0; i < 10 && await windowManager.isMaximized(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  @override
  Future<Rect> bounds() => windowManager.getBounds();

  @override
  Future<(Rect, double)?> pixelFrame() async {
    if (!Platform.isWindows) return null;
    try {
      final m = await _screen.invokeMapMethod<String, int>('frame');
      if (m == null) return null;
      return (
        Rect.fromLTRB(
          m['left']!.toDouble(),
          m['top']!.toDouble(),
          m['right']!.toDouble(),
          m['bottom']!.toDouble(),
        ),
        (m['dpi'] ?? 96) / 96,
      );
    } on Object {
      return null;
    }
  }

  @override
  Future<void> setAlwaysOnTop(bool on) => windowManager.setAlwaysOnTop(on);

  @override
  Future<void> setMinimumSize(Size size) => windowManager.setMinimumSize(size);

  @override
  Future<void> toCorner(Size size) async {
    await windowManager.setSize(size);
    await windowManager.setAlignment(Alignment.bottomRight);
  }

  @override
  Future<void> putBack(Rect bounds) async {
    if (await _onScreen(bounds)) return windowManager.setBounds(bounds);
    await windowManager.setSize(bounds.size);
    await windowManager.setAlignment(Alignment.center);
  }

  @override
  Future<void> systemFullScreen(bool on) async {
    await windowManager.setFullScreen(on);
    // Linux and macOS finish the change a moment later (a Mac animates it).
    for (var i = 0; i < 15 && await windowManager.isFullScreen() != on; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    await Future<void>.delayed(const Duration(milliseconds: 150));
  }

  @override
  Future<void> pixelMode(String mode, {Size pip = _pipSize}) => _screen.invokeMethod<void>('mode', {
    'mode': mode,
    'width': pip.width.round(),
    'height': pip.height.round(),
  });

  // A phone hides its bars and turns the film sideways. Leaving fullscreen keeps the player, so
  // the screen follows the phone again, upright or sideways; the player sets it back upright
  // when it closes.
  @override
  Future<void> phoneFullscreen(bool on) async {
    await SystemChrome.setEnabledSystemUIMode(
      on ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
    );
    await SystemChrome.setPreferredOrientations(
      on ? const [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight] : const [],
    );
  }
}

WindowHost windowHost = SystemWindow();

// Whether a place is still on one of the screens, with room to take hold of it.
Future<bool> _onScreen(Rect bounds) async {
  final screens = await screenRetriever.getAllDisplays();
  return screens.any((s) {
    final at = s.visiblePosition ?? Offset.zero;
    final area = (at & (s.visibleSize ?? s.size)).deflate(40);
    return area.overlaps(bounds);
  });
}

// The window opens where it was left, at the size it was, if that place is still on a screen.
// Fullscreen and the small picture-in-picture window aren't remembered.
// On Windows the place is kept in the screen's own pixels ("pixels"): the window library's units
// change with each monitor's scaling, so a window left on a second screen with other scaling
// would come back elsewhere and the wrong size. Windows itself then puts it back (the runner's
// "place"), on the main screen instead when that monitor is gone. Linux and macOS keep the
// library's units.
class WindowMemory with WindowListener {
  WindowMemory(this.file, {WindowHost? host, this.wait = const Duration(milliseconds: 600)})
    : host = host ?? windowHost;

  final File file;
  final WindowHost host;
  final Duration wait;
  Timer? _soon;

  static WindowMemory? _shared;

  static Future<void> start() async {
    final file = File('${(await getApplicationSupportDirectory()).path}/window.json');
    try {
      final saved = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      if (Platform.isWindows && saved['pixels'] == true) {
        final x = (saved['x'] as num).round(), y = (saved['y'] as num).round();
        await _screen.invokeMethod<void>('place', {
          'left': x,
          'top': y,
          'right': x + (saved['width'] as num).round(),
          'bottom': y + (saved['height'] as num).round(),
        });
        if (saved['maximized'] == true) await windowManager.maximize();
      } else {
        await _restoreBounds(saved);
      }
    } on Object {
      // Nothing saved yet, or a damaged file: the usual size.
    }
    final memory = _shared = WindowMemory(file);
    windowManager.addListener(memory);
    // Windows tells of every change the runner sees, a snap with Win and an arrow included,
    // which the window library doesn't.
    if (Platform.isWindows) {
      _screen.setMethodCallHandler((call) async {
        if (call.method == 'changed') memory.later();
        if (call.method == 'sessionEnding') _endSession();
      });
    }
  }

  // Closing the window saves a change still waiting.
  static Future<void> flush() async => _shared?.saveNow();

  static Future<void> _restoreBounds(Map<String, dynamic> saved) async {
    final bounds = Rect.fromLTWH(
      (saved['x'] as num).toDouble(),
      (saved['y'] as num).toDouble(),
      (saved['width'] as num).toDouble(),
      (saved['height'] as num).toDouble(),
    );
    final onScreen = await _onScreen(bounds);
    if (onScreen) await windowManager.setBounds(bounds);
    if (onScreen && saved['maximized'] == true) await windowManager.maximize();
  }

  void later() {
    _soon?.cancel();
    _soon = Timer(wait, () => unawaited(save()));
  }

  Future<void> saveNow() async {
    if (_soon?.isActive != true) return;
    _soon?.cancel();
    await save();
  }

  Future<void> save() async {
    // A minimized window sits far off screen, and self-test runs aren't the user's window.
    if (fullscreen.value || pictureInPicture.value) return;
    if (Platform.environment.containsKey('WATCHER_TOUR')) return;
    if (await host.isMinimized()) return;
    final maximized = await host.isMaximized();
    final pixels = await host.pixelFrame();
    final bounds = pixels?.$1 ?? await host.bounds();
    final scale = pixels?.$2 ?? 1;
    if (!maximized && (bounds.width / scale < 600 || bounds.height / scale < 400)) return;
    final Map<String, Object> keep = {'maximized': maximized};
    if (!maximized) {
      keep.addAll({
        'x': bounds.left,
        'y': bounds.top,
        'width': bounds.width,
        'height': bounds.height,
        if (pixels != null) 'pixels': true,
      });
    } else {
      // Maximized keeps the size it had before, for when it's restored.
      try {
        final before = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
        for (final k in const ['x', 'y', 'width', 'height']) {
          if (before[k] is num) keep[k] = before[k] as num;
        }
        if (before['pixels'] == true) keep['pixels'] = true;
      } on Object {
        // Nothing before.
      }
      if (!keep.containsKey('x')) return;
    }
    writeSafely(file, jsonEncode(keep));
  }

  // Windows says "moved" and "resized" when a drag ends; Linux only "move" and "resize" as it
  // goes. The wait covers both.
  @override
  void onWindowMoved() => later();

  @override
  void onWindowResized() => later();

  @override
  void onWindowMove() => later();

  @override
  void onWindowResize() => later();

  @override
  void onWindowMaximize() => later();

  @override
  void onWindowUnmaximize() => later();
}

// Closing the window waits for [save], a few seconds at most, before it goes: a change made just
// before closing still reaches the account. The window is out of sight at once and a film stops
// (it hears [appClosing]), so the wait and the shutting down after it aren't seen.
final appClosing = ValueNotifier<bool>(false);

// Asked first: false keeps the window open (quit_guard.dart asks while downloads run). And done
// last, once what's waiting is saved: an update chosen for when Watcher closes is installed.
Future<bool> Function()? mayClose;
Future<void> Function()? whenClosed;

// Windows is signing out or shutting down (the runner says so just before it closes the window):
// nobody is there to answer "This stops a download", and no update is installed now, so the
// close goes straight to saving.
bool sessionEnding = false;
// Done once it is: a close waiting on the question (asked before the session began to end) goes
// on to saving without its answer, as nobody will give one.
final _sessionEnds = Completer<bool>();

void _endSession() {
  sessionEnding = true;
  if (!_sessionEnds.isCompleted) _sessionEnds.complete(true);
}

Future<void> saveBeforeClosing(Future<void> Function() save) async {
  if (!_ownButtons && !Platform.isMacOS) return;
  await windowManager.setPreventClose(true);
  windowManager.addListener(_SaveOnClose(save));
}

class _SaveOnClose with WindowListener {
  _SaveOnClose(this.save);

  final Future<void> Function() save;
  bool closing = false;

  @override
  Future<void> onWindowClose() async {
    if (closing) return;
    closing = true;
    if (mayClose case final ask? when !sessionEnding) {
      var go = true;
      try {
        go = await Future.any([ask(), _sessionEnds.future]);
      } on Object {
        // Closed as asked.
      }
      if (!go) {
        closing = false;
        return;
      }
    }
    try {
      await WindowMemory.flush();
    } on Object {
      // Kept from the last move instead.
    }
    appClosing.value = true;
    try {
      await windowManager.hide();
    } on Object {
      // Still on screen for the moment; it goes all the same.
    }
    try {
      await save().timeout(const Duration(seconds: 4));
    } on Object {
      // Closed anyway: the change goes with the next start.
    }
    try {
      if (!sessionEnding) await whenClosed?.call();
    } on Object {
      // Nothing to install, or it couldn't start: Watcher closes as usual.
    }
    await windowManager.destroy();
  }
}

// Windows keeps its taskbar over a window that merely fills the screen, so a fullscreen film
// stays on top while it has the focus, and steps back down when another program is chosen.
class _AboveTaskbar with WindowListener {
  @override
  void onWindowFocus() {
    if (fullscreen.value) unawaited(windowHost.setAlwaysOnTop(true));
  }

  @override
  void onWindowBlur() {
    if (fullscreen.value) unawaited(windowHost.setAlwaysOnTop(false));
  }
}

// A Mac's green button and its shortcut, and a Linux desktop's own keys, take the window in and
// out of fullscreen themselves; the player follows.
class _FollowSystem with WindowListener {
  @override
  void onWindowEnterFullScreen() => followSystemFullscreen(true);

  @override
  void onWindowLeaveFullScreen() => followSystemFullscreen(false);
}

@visibleForTesting
void followSystemFullscreen(bool on) {
  // Watcher's own changes say so before the window has changed.
  if (_busy > 0 || fullscreen.value == on) return;
  fullscreen.value = on;
  if (on) pictureInPicture.value = false;
}

// Fullscreen fills the screen the window is on. On Windows the runner sizes the window in the
// screen's own pixels, past the border a window with no title bar keeps inside its edges, so
// there's no gap at any scaling. Linux and macOS use the system's own: Wayland doesn't let a
// window place itself, so sizing it wouldn't cover the screen.
// The small picture-in-picture window stays on top of everything else, in the corner.
// Both are said at once, before the window has changed, so a player closing in the meantime
// sees where the window is headed and puts it back.
final fullscreen = ValueNotifier<bool>(false);
final pictureInPicture = ValueNotifier<bool>(false);
bool get inFullscreen => fullscreen.value;
bool get inPip => pictureInPicture.value;
final windowModes = Listenable.merge([fullscreen, pictureInPicture]);

// Linux and macOS: the window before the small one (Windows' runner keeps its own).
Rect? _beforePip;
bool _pipFromMaximized = false;

// Each change waits for the one before, so one asked for midway through another (the player
// closing while the window still grows, a second press) doesn't mix their steps.
Future<void> _changing = Future.value();
int _busy = 0;

bool get _hasWindow => windowHost.desk != Desk.other;

Future<void> setFullscreen(bool on) {
  if (!_hasWindow || on == fullscreen.value) return _changing;
  final steps = <Future<void> Function()>[];
  // From the small window, straight to fullscreen: it's put back first.
  if (on && pictureInPicture.value) {
    pictureInPicture.value = false;
    steps.add(() => _applyPip(false));
  }
  fullscreen.value = on;
  steps.add(() => _applyFullscreen(on));
  return _queue(steps);
}

// Android has its own small window, which the player asks for itself (AndroidHost).
Future<void> setPictureInPicture(bool on) {
  if (!_hasWindow || windowHost.desk == Desk.android || on == pictureInPicture.value) {
    return _changing;
  }
  final steps = <Future<void> Function()>[];
  if (on && fullscreen.value) {
    fullscreen.value = false;
    steps.add(() => _applyFullscreen(false));
  }
  pictureInPicture.value = on;
  steps.add(() => _applyPip(on));
  return _queue(steps);
}

// The whole window again, as when the app goes back to the sign-in page mid-film.
Future<void> leaveWindowModes() async {
  await setPictureInPicture(false);
  await setFullscreen(false);
}

Future<void> _queue(List<Future<void> Function()> steps) {
  final change = _changing.then((_) async {
    _busy++;
    try {
      for (final step in steps) {
        await step();
      }
    } finally {
      _busy--;
    }
  });
  // A step the system refused leaves the next change free to run.
  return _changing = change.catchError((Object _) {});
}

@visibleForTesting
void resetWindowModes() {
  fullscreen.value = false;
  pictureInPicture.value = false;
  windowMaximized.value = false;
  _beforePip = null;
  _pipFromMaximized = false;
  _changing = Future.value();
  _busy = 0;
}

Future<void> _applyFullscreen(bool on) async {
  final host = windowHost;
  switch (host.desk) {
    case Desk.android:
      await host.phoneFullscreen(on);
    case Desk.linux || Desk.mac:
      await host.systemFullScreen(on);
    case Desk.windows:
      if (on) {
        await host.pixelMode('fullscreen');
        await host.setAlwaysOnTop(true);
      } else {
        await host.setAlwaysOnTop(false);
        await host.pixelMode('normal');
      }
    case Desk.other:
      break;
  }
}

Future<void> _applyPip(bool on) async {
  final host = windowHost;
  if (host.desk == Desk.windows) {
    // The runner leaves maximized without the window growing first, and puts it back maximized.
    if (on) {
      await host.setMinimumSize(_pipMinimum);
      await host.pixelMode('pip');
      await host.setAlwaysOnTop(true);
    } else {
      await host.setAlwaysOnTop(false);
      await host.pixelMode('normal');
      await host.setMinimumSize(_normalMinimum);
    }
    return;
  }
  if (on) {
    // A maximized window can't be made smaller or moved until it isn't.
    _pipFromMaximized = await host.isMaximized();
    if (_pipFromMaximized) await host.unmaximize();
    _beforePip = await host.bounds();
    await host.setMinimumSize(_pipMinimum);
    await host.setAlwaysOnTop(true);
    await host.toCorner(_pipSize);
  } else {
    await host.setAlwaysOnTop(false);
    await host.setMinimumSize(_normalMinimum);
    final before = _beforePip;
    if (before != null) await host.putBack(before);
    if (_pipFromMaximized) await host.maximize();
    _beforePip = null;
    _pipFromMaximized = false;
  }
}

const _screen = MethodChannel('watcher/screen');

Future<void> _toggleSize() async =>
    await windowManager.isMaximized() ? windowManager.unmaximize() : windowManager.maximize();

// On Linux the window has no frame of its own to take hold of outside GNOME, so a thin band along
// each edge resizes it, wider at the corners. Not while it fills the screen or is maximized.
class ResizeEdges extends StatelessWidget {
  const ResizeEdges({super.key, required this.child});

  final Widget child;

  static const _band = 5.0, _corner = 10.0;

  Widget edge(
    ResizeEdge edge,
    MouseCursor cursor, {
    double? left,
    double? top,
    double? right,
    double? bottom,
    double? width,
    double? height,
  }) => Positioned(
    left: left,
    top: top,
    right: right,
    bottom: bottom,
    width: width,
    height: height,
    child: MouseRegion(
      cursor: cursor,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onPanStart: (_) => windowManager.startResizing(edge),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    if (!Platform.isLinux) return child;
    const b = _band, c = _corner;
    return ListenableBuilder(
      listenable: Listenable.merge([fullscreen, pictureInPicture, windowMaximized]),
      child: child,
      builder: (_, child) => Stack(
        textDirection: TextDirection.ltr,
        children: [
          child!,
          if (!fullscreen.value && !windowMaximized.value) ...[
            edge(ResizeEdge.top, SystemMouseCursors.resizeUp, left: c, right: c, top: 0, height: b),
            edge(
              ResizeEdge.bottom,
              SystemMouseCursors.resizeDown,
              left: c,
              right: c,
              bottom: 0,
              height: b,
            ),
            edge(
              ResizeEdge.left,
              SystemMouseCursors.resizeLeft,
              top: c,
              bottom: c,
              left: 0,
              width: b,
            ),
            edge(
              ResizeEdge.right,
              SystemMouseCursors.resizeRight,
              top: c,
              bottom: c,
              right: 0,
              width: b,
            ),
            edge(
              ResizeEdge.topLeft,
              SystemMouseCursors.resizeUpLeft,
              left: 0,
              top: 0,
              width: c,
              height: c,
            ),
            edge(
              ResizeEdge.topRight,
              SystemMouseCursors.resizeUpRight,
              right: 0,
              top: 0,
              width: c,
              height: c,
            ),
            edge(
              ResizeEdge.bottomLeft,
              SystemMouseCursors.resizeDownLeft,
              left: 0,
              bottom: 0,
              width: c,
              height: c,
            ),
            edge(
              ResizeEdge.bottomRight,
              SystemMouseCursors.resizeDownRight,
              right: 0,
              bottom: 0,
              width: c,
              height: c,
            ),
          ],
        ],
      ),
    );
  }
}

// Empty space that moves the window, and resizes it on a double click. A fullscreen window
// stays where it is; [onDoubleTap], when given, takes the double click instead (the player's
// bar, where it goes in and out of fullscreen). [seeThrough] lets clicks and the wheel reach
// what's under it as well, for a strip laid over a page.
class WindowDrag extends StatelessWidget {
  const WindowDrag({super.key, this.onDoubleTap, this.seeThrough = false});

  final VoidCallback? onDoubleTap;
  final bool seeThrough;

  @override
  Widget build(BuildContext context) {
    // No window to move on a phone, and a swipe here belongs to the page.
    if (!_ownButtons && !Platform.isMacOS) return const SizedBox.shrink();
    return ValueListenableBuilder<bool>(
      valueListenable: fullscreen,
      builder: (_, full, _) {
        if (full) {
          return onDoubleTap == null
              ? const SizedBox.shrink()
              : GestureDetector(behavior: HitTestBehavior.opaque, onDoubleTap: onDoubleTap);
        }
        return GestureDetector(
          behavior: seeThrough ? HitTestBehavior.translucent : HitTestBehavior.opaque,
          onPanStart: (_) => windowManager.startDragging(),
          // Over a page, a double click would hold back the taps under it while it waits.
          onDoubleTap: seeThrough ? null : onDoubleTap ?? _toggleSize,
        );
      },
    );
  }
}

// A second click soon after the first is a double click. A third starts over rather than making
// a second double click, so three quick clicks don't go fullscreen and straight back.
class DoubleClick {
  DateTime _last = DateTime(2000);

  bool add(DateTime now) {
    final twice = now.difference(_last) < const Duration(milliseconds: 300);
    _last = twice ? DateTime(2000) : now;
    return twice;
  }
}

// Whether the player is showing, which draws its own window buttons.
final inPlayer = ValueNotifier<bool>(false);

// The dialogs and sheets open over the pages. Their dimmed backdrop covers the whole window, so
// while one is open the window's buttons and a strip to move it by are drawn over it too.
class DialogWatch extends NavigatorObserver {
  final open = ValueNotifier<int>(0);

  void _change(Route<dynamic> route, int by) {
    if (route is PopupRoute) open.value = (open.value + by).clamp(0, 1000);
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => _change(route, 1);

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) => _change(route, -1);

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) => _change(route, -1);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (oldRoute != null) _change(oldRoute, -1);
    if (newRoute != null) _change(newRoute, 1);
  }
}

final dialogWatch = DialogWatch();

class AboveDialogs extends StatelessWidget {
  const AboveDialogs({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!_ownButtons) return child;
    return ValueListenableBuilder<int>(
      valueListenable: dialogWatch.open,
      child: child,
      builder: (_, open, child) => Stack(
        textDirection: TextDirection.ltr,
        children: [
          child!,
          if (open > 0) ...[
            Positioned(
              top: 0,
              left: 0,
              right: buttonsWidth,
              height: buttonsHeight,
              child: const WindowDrag(seeThrough: true),
            ),
            const Positioned(top: 0, right: 0, child: WindowButtons()),
          ],
        ],
      ),
    );
  }
}

class WindowButtons extends StatelessWidget {
  const WindowButtons({super.key});

  @override
  Widget build(BuildContext context) {
    if (!_ownButtons) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: Listenable.merge([fullscreen, windowMaximized]),
      builder: (_, _) {
        if (fullscreen.value) return const SizedBox.shrink();
        final maximized = windowMaximized.value;
        return Padding(
          // Kept off the window's very edge.
          padding: const EdgeInsets.only(right: _edgeGap),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _Button(label: 'Minimize', shape: _Shape.minimize, onTap: windowManager.minimize),
              _Button(
                label: maximized ? 'Restore' : 'Maximize',
                shape: maximized ? _Shape.restore : _Shape.maximize,
                onTap: _toggleSize,
              ),
              _Button(
                label: 'Close',
                shape: _Shape.close,
                onTap: windowManager.close,
                closing: true,
              ),
            ],
          ),
        );
      },
    );
  }
}

enum _Shape { minimize, maximize, restore, close }

class _Button extends StatelessWidget {
  const _Button({
    required this.label,
    required this.shape,
    required this.onTap,
    this.closing = false,
  });

  final String label;
  final _Shape shape;
  final VoidCallback onTap;
  final bool closing;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: onTap,
    label: label,
    ring: 0,
    builder: (_, hover) => AnimatedContainer(
      duration: const Duration(milliseconds: 120),
      curve: ease,
      width: _buttonWidth,
      height: buttonsHeight,
      alignment: Alignment.center,
      color: !hover
          ? const Color(0x00000000)
          : closing
          ? _close
          : Tone.screen,
      child: CustomPaint(
        size: const Size.square(15),
        painter: _Glyph(shape, hover: hover),
      ),
    ),
  );
}

// A white icon with a dark edge at rest, so it stands out on anything behind it: white pages,
// black ones, grey glass or a moving picture. On hover it sits on its own colour, plain white.
class _Glyph extends CustomPainter {
  _Glyph(this.shape, {required this.hover});

  final _Shape shape;
  final bool hover;

  @override
  void paint(Canvas canvas, Size size) {
    // The icon is 10px, drawn inset so its dark edge stays inside its own space.
    canvas.translate(2.5, 2.5);
    final w = size.width - 5;
    final path = switch (shape) {
      _Shape.minimize =>
        Path()
          ..moveTo(0, w / 2)
          ..lineTo(w, w / 2),
      _Shape.maximize => Path()..addRect(Rect.fromLTWH(1, 1, w - 2, w - 2)),
      _Shape.restore =>
        Path()
          ..addRect(Rect.fromLTWH(1, 4, w - 5, w - 5))
          ..moveTo(4, 1)
          ..lineTo(w - 1, 1)
          ..lineTo(w - 1, w - 4),
      _Shape.close =>
        Path()
          ..moveTo(1, 1)
          ..lineTo(w - 1, w - 1)
          ..moveTo(w - 1, 1)
          ..lineTo(1, w - 1),
    };
    Paint pen(Color color, double width) => Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    if (!hover) canvas.drawPath(path, pen(const Color(0xD9000000), 4.5));
    canvas.drawPath(path, pen(const Color(0xFFFFFFFF), 2));
  }

  @override
  bool shouldRepaint(_Glyph old) => old.shape != shape || old.hover != hover;
}
