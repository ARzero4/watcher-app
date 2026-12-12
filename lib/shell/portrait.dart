// Development only: the app draws itself at a chosen size and saves pictures, so checking a
// screen never touches the desktop. It does nothing unless built with WATCHER_SHOTS.
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../android/host.dart';

const shots = String.fromEnvironment('WATCHER_SHOTS');
final _key = GlobalKey();
// Android has no environment to pass, so a self-test build reads the same names from its launch
// (adb shell am start ... --es WATCHER_TOUR ...).
final _env = Platform.isAndroid ? AndroidHost.launchSettings : Platform.environment;
final portraitName = _env['WATCHER_NAME'] ?? 'app';
final portraitAccess = _env.containsKey('WATCHER_ACCESS');
// Which access screen to picture: '', 'join', 'join2', 'reset' or 'reset2'.
final portraitAccessMode = _env['WATCHER_ACCESS'] ?? '';
// name=address pairs to visit and picture, separated by semicolons. An address may end in
// @pixels to scroll first, and !filter opens the filter menu.
final portraitTour = (_env['WATCHER_TOUR'] ?? '').split(';').where((s) => s.isNotEmpty).toList();
final _size = Size(
  double.parse(_env['WATCHER_WIDTH'] ?? '1280'),
  double.parse(_env['WATCHER_HEIGHT'] ?? '720'),
);
// "top,bottom": a phone's status bar and gesture bar, for a computer to picture a phone with
// its safe area and large-text setting (WATCHER_TEXT, such as 1.3).
final _insets = (_env['WATCHER_INSETS'] ?? '').split(',').map(double.tryParse).toList();
final portraitPhone = shots.isNotEmpty && _insets.length == 2;
final _text = double.tryParse(_env['WATCHER_TEXT'] ?? '') ?? 1;

Timer? _frames;

Widget portraitFrame(BuildContext context, Widget? child) {
  if (shots.isEmpty) return child!;
  // A phone is pictured at its own size unless one is given.
  if (Platform.isAndroid && !_env.containsKey('WATCHER_WIDTH')) {
    return RepaintBoundary(key: _key, child: child);
  }
  // A minimized window gets no frames of its own: one clock asks for them, started once, not at
  // every build.
  _frames ??= Timer.periodic(const Duration(milliseconds: 33), (_) {
    SchedulerBinding.instance.scheduleForcedFrame();
  });
  return OverflowBox(
    alignment: Alignment.topLeft,
    minWidth: _size.width,
    maxWidth: _size.width,
    minHeight: _size.height,
    maxHeight: _size.height,
    child: MediaQuery(
      data: MediaQuery.of(context).copyWith(
        size: _size,
        devicePixelRatio: 1,
        textScaler: TextScaler.linear(_text),
        padding: portraitPhone
            ? EdgeInsets.only(top: _insets[0] ?? 0, bottom: _insets[1] ?? 0)
            : null,
        viewPadding: portraitPhone
            ? EdgeInsets.only(top: _insets[0] ?? 0, bottom: _insets[1] ?? 0)
            : null,
      ),
      child: RepaintBoundary(key: _key, child: child),
    ),
  );
}

Future<void> saveShot(String part) async {
  final box = _key.currentContext!.findRenderObject() as RenderRepaintBoundary;
  final image = await box.toImage();
  final png = await image.toByteData(format: ui.ImageByteFormat.png);
  await File('$shots/$portraitName-$part.png').writeAsBytes(png!.buffer.asUint8List());
}
