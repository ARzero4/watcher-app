// Watcher draws its own window frame: no system title bar, slim buttons in the top corner, and
// the window moves by dragging the header. A Mac keeps its own three buttons.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:screen_retriever/screen_retriever.dart';
import 'package:window_manager/window_manager.dart';

import '../android/host.dart';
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

// Fullscreen fills the screen the window is on. The window library's own fullscreen leaves the
// picture at its old size once the system title bar is gone, so the window is sized here.
final fullscreen = ValueNotifier<bool>(false);
Rect? _before;
bool _wasMaximized = false;

Future<void> setFullscreen(bool on) async {
  if (on == fullscreen.value) return;
  // A phone hides its bars and turns the film sideways, and comes back upright.
  if (Platform.isAndroid) {
    await SystemChrome.setEnabledSystemUIMode(
      on ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
    );
    await SystemChrome.setPreferredOrientations(
      on
          ? const [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]
          : AndroidHost.restingOrientations,
    );
    fullscreen.value = on;
    return;
  }
  if (!_ownButtons && !Platform.isMacOS) return;
  if (Platform.isMacOS) {
    await windowManager.setFullScreen(on);
  } else if (on) {
    _wasMaximized = await windowManager.isMaximized();
    if (_wasMaximized) await windowManager.unmaximize();
    _before = await windowManager.getBounds();
    await windowManager.setBounds(await _screenOf(_before!));
    if (Platform.isWindows) await windowManager.setAlwaysOnTop(true);
  } else {
    if (Platform.isWindows) await windowManager.setAlwaysOnTop(false);
    if (_before != null) await windowManager.setBounds(_before!);
    if (_wasMaximized) await windowManager.maximize();
  }
  fullscreen.value = on;
}

Future<Rect> _screenOf(Rect window) async {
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
