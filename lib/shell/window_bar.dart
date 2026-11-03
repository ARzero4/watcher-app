// Watcher draws its own window frame: no system title bar, slim buttons in the top corner, and
// the window moves by dragging the header. A Mac keeps its own three buttons.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show PlatformDispatcher;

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

Future<void> setUpWindow() async {
  if (!_ownButtons && !Platform.isMacOS) return;
  await windowManager.ensureInitialized();
  await windowManager.setTitleBarStyle(
    TitleBarStyle.hidden,
    windowButtonVisibility: Platform.isMacOS,
  );
  await windowManager.setMinimumSize(const Size(360, 480));
  if (Platform.isWindows) windowManager.addListener(_AboveTaskbar());
  if (_ownButtons) await _Remember.start();
}

// The window opens where it was left, at the size it was, if that place is still on a screen.
// Fullscreen and the small picture-in-picture window aren't remembered.
// On Windows the place is kept in the screen's own pixels ("pixels"): the window library's units
// change with each monitor's scaling, so a window left on a second screen with other scaling
// would come back elsewhere and the wrong size. Windows itself then puts it back (the runner's
// "place"), on the main screen instead when that monitor is gone. Linux keeps the library's units.
class _Remember with WindowListener {
  _Remember(this.file);

  final File file;
  Timer? _soon;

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
    windowManager.addListener(_Remember(file));
  }

  static Future<void> _restoreBounds(Map<String, dynamic> saved) async {
    final bounds = Rect.fromLTWH(
      (saved['x'] as num).toDouble(),
      (saved['y'] as num).toDouble(),
      (saved['width'] as num).toDouble(),
      (saved['height'] as num).toDouble(),
    );
    final screens = await screenRetriever.getAllDisplays();
    final onScreen = screens.any((s) {
      final at = s.visiblePosition ?? Offset.zero;
      final area = (at & (s.visibleSize ?? s.size)).deflate(40);
      return area.overlaps(bounds);
    });
    if (onScreen) await windowManager.setBounds(bounds);
    if (onScreen && saved['maximized'] == true) await windowManager.maximize();
  }

  void _later() {
    _soon?.cancel();
    _soon = Timer(const Duration(milliseconds: 600), _save);
  }

  Future<void> _save() async {
    // A minimized window sits far off screen, and self-test runs aren't the user's window.
    if (fullscreen.value || Platform.environment.containsKey('WATCHER_TOUR')) return;
    if (await windowManager.isMinimized()) return;
    final maximized = await windowManager.isMaximized();
    final pixels = Platform.isWindows ? await _windowsFrame() : null;
    final bounds = pixels?.$1 ?? await windowManager.getBounds();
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

  @override
  void onWindowMoved() => _later();

  @override
  void onWindowResized() => _later();

  @override
  void onWindowMaximize() => _later();

  @override
  void onWindowUnmaximize() => _later();
}

// Closing the window waits for [save], a few seconds at most, before it goes: a change made just
// before closing still reaches the account.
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
    try {
      await save().timeout(const Duration(seconds: 4));
    } on Object {
      // Closed anyway: the change goes with the next start.
    }
    await windowManager.destroy();
  }
}

// Windows keeps its taskbar over a window that merely fills the screen, so a fullscreen film
// stays on top while it has the focus, and steps back down when another program is chosen.
class _AboveTaskbar with WindowListener {
  @override
  void onWindowFocus() {
    if (fullscreen.value) windowManager.setAlwaysOnTop(true);
  }

  @override
  void onWindowBlur() {
    if (fullscreen.value) windowManager.setAlwaysOnTop(false);
  }
}

// Fullscreen fills the screen the window is on. On Windows the window library's own fullscreen
// leaves the picture at its old size once the system title bar is gone, so the window is sized
// here. Linux uses the system's own: Wayland doesn't let a window place itself, so sizing it
// wouldn't cover the screen.
final fullscreen = ValueNotifier<bool>(false);
bool get inFullscreen => fullscreen.value;
Rect? _before;
bool _wasMaximized = false;

// Each change waits for the one before, so one asked for midway through another (the player
// closing while the window still grows) doesn't mix their steps.
Future<void> _changing = Future.value();

Future<void> setFullscreen(bool on) {
  if (on == fullscreen.value) return _changing;
  if (!Platform.isAndroid && !_ownButtons && !Platform.isMacOS) return Future.value();
  // Said at once, before the window has changed, so a player closing in the meantime sees where
  // the window is headed and puts it back.
  fullscreen.value = on;
  final change = _changing.then((_) => _applyFullscreen(on));
  _changing = change.catchError((Object _) {});
  return change;
}

Future<void> _applyFullscreen(bool on) async {
  // A phone hides its bars and turns the film sideways. Leaving fullscreen keeps the player, so
  // the screen follows the phone again, upright or sideways; the player sets it back upright
  // when it closes.
  if (Platform.isAndroid) {
    await SystemChrome.setEnabledSystemUIMode(
      on ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
    );
    await SystemChrome.setPreferredOrientations(
      on ? const [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight] : const [],
    );
    return;
  }
  if (Platform.isMacOS || Platform.isLinux) {
    await windowManager.setFullScreen(on);
  } else if (on) {
    _wasMaximized = await windowManager.isMaximized();
    if (_wasMaximized) await windowManager.unmaximize();
    _before = await windowManager.getBounds();
    await windowManager.setBounds(
      await _windowsMonitor(pastFrame: true) ?? _pastFrame(await _screenOf(_before!)),
    );
    await windowManager.setAlwaysOnTop(true);
  } else {
    await windowManager.setAlwaysOnTop(false);
    if (_before != null) await windowManager.setBounds(_before!);
    if (_wasMaximized) await windowManager.maximize();
  }
}

// A window with no title bar keeps 8 pixels of its resize border inside its own edges on the
// left, right and bottom, and the window library adds one more at the top whenever it doesn't
// recognise Windows 11 (which it often doesn't); the picture doesn't reach into any of them.
// Maximized, the library takes them away, but a fullscreen window isn't maximized, so it's sized
// that far past the screen and the picture fills it edge to edge. One pixel too many at the top
// on a system the library does recognise is hidden by the screen's edge.
Rect _pastFrame(Rect screen) {
  final scale = PlatformDispatcher.instance.views.first.devicePixelRatio;
  final edge = 8 / scale;
  return Rect.fromLTRB(screen.left - edge, screen.top - 1 / scale, screen.right + edge, screen.bottom + edge);
}

const _screen = MethodChannel('watcher/screen');

// The window's edges in the screen's own pixels, with its monitor's scaling (Windows only).
Future<(Rect, double)?> _windowsFrame() async {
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

// On Windows the system itself says where the monitor the window is on starts and ends, taskbar
// included, which holds for any size, scaling or arrangement of screens. Its pixels become the
// window library's units at that monitor's scaling.
// With [pastFrame], it reaches past the hidden border (_pastFrame), counted in that monitor's
// own pixels, so a second screen with other scaling is covered exactly too.
Future<Rect?> _windowsMonitor({bool pastFrame = false}) async {
  try {
    final m = await _screen.invokeMapMethod<String, int>('monitor');
    if (m == null) return null;
    final scale = (m['dpi'] ?? 96) / 96;
    final edge = pastFrame ? 8 : 0, top = pastFrame ? 1 : 0;
    return Rect.fromLTRB(
      (m['left']! - edge) / scale,
      (m['top']! - top) / scale,
      (m['right']! + edge) / scale,
      (m['bottom']! + edge) / scale,
    );
  } on Object {
    return null;
  }
}

Future<Rect> _screenOf(Rect window) async {
  if (Platform.isWindows) {
    final monitor = await _windowsMonitor();
    if (monitor != null) return monitor;
  }
  final screens = await screenRetriever.getAllDisplays();
  final primary = (await screenRetriever.getPrimaryDisplay()).id;
  // Only the area beside the taskbar has a known corner, which a taskbar at the top or left
  // moves. The main screen's own corner is always 0, 0.
  Rect whole(Display d) {
    final at = d.id == primary ? Offset.zero : d.visiblePosition ?? Offset.zero;
    return Rect.fromLTWH(at.dx, at.dy, d.size.width, d.size.height);
  }

  for (final d in screens) {
    if (whole(d).contains(window.center)) return whole(d);
  }
  return whole(await screenRetriever.getPrimaryDisplay());
}

Future<void> _toggleSize() async =>
    await windowManager.isMaximized() ? windowManager.unmaximize() : windowManager.maximize();

// On Linux the window has no frame of its own to take hold of outside GNOME, so a thin band along
// each edge resizes it, wider at the corners. Not while it fills the screen or is maximized.
class ResizeEdges extends StatefulWidget {
  const ResizeEdges({super.key, required this.child});

  final Widget child;

  @override
  State<ResizeEdges> createState() => _ResizeEdgesState();
}

class _ResizeEdgesState extends State<ResizeEdges> with WindowListener {
  static const _band = 5.0, _corner = 10.0;
  bool maximized = false;

  @override
  void initState() {
    super.initState();
    if (!Platform.isLinux) return;
    windowManager.addListener(this);
    windowManager.isMaximized().then((v) {
      if (mounted) setState(() => maximized = v);
    });
  }

  @override
  void dispose() {
    if (Platform.isLinux) windowManager.removeListener(this);
    super.dispose();
  }

  @override
  void onWindowMaximize() => setState(() => maximized = true);

  @override
  void onWindowUnmaximize() => setState(() => maximized = false);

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
    if (!Platform.isLinux) return widget.child;
    const b = _band, c = _corner;
    return ValueListenableBuilder<bool>(
      valueListenable: fullscreen,
      child: widget.child,
      builder: (_, full, child) => Stack(
        textDirection: TextDirection.ltr,
        children: [
          child!,
          if (!full && !maximized) ...[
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

// Empty space that moves the window, and resizes it on a double click.
class WindowDrag extends StatelessWidget {
  const WindowDrag({super.key});

  @override
  Widget build(BuildContext context) => !_ownButtons && !Platform.isMacOS
      // No window to move on a phone, and a swipe here belongs to the page.
      ? const SizedBox.shrink()
      : GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanStart: (_) => windowManager.startDragging(),
          onDoubleTap: _toggleSize,
        );
}

class WindowButtons extends StatefulWidget {
  const WindowButtons({super.key});

  @override
  State<WindowButtons> createState() => _WindowButtonsState();
}

class _WindowButtonsState extends State<WindowButtons> with WindowListener {
  bool maximized = false;

  @override
  void initState() {
    super.initState();
    if (!_ownButtons) return;
    windowManager.addListener(this);
    windowManager.isMaximized().then((v) {
      if (mounted) setState(() => maximized = v);
    });
  }

  @override
  void dispose() {
    if (_ownButtons) windowManager.removeListener(this);
    super.dispose();
  }

  @override
  void onWindowMaximize() => setState(() => maximized = true);

  @override
  void onWindowUnmaximize() => setState(() => maximized = false);

  @override
  Widget build(BuildContext context) {
    if (!_ownButtons) return const SizedBox.shrink();
    return ValueListenableBuilder<bool>(
      valueListenable: fullscreen,
      builder: (_, full, row) => full ? const SizedBox.shrink() : row!,
      child: Padding(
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
            _Button(label: 'Close', shape: _Shape.close, onTap: windowManager.close, closing: true),
          ],
        ),
      ),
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
