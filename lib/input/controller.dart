// Game controllers on Android and Android TV. Android turns a controller's buttons, D-pad and left
// stick into keys itself: the D-pad and left stick into the arrows, A into OK (held for options),
// B into Back, and so on (the map is on the Controls page). Every page, menu and the player then
// work with a controller as with a keyboard or a remote. This adds what Android doesn't give
// (Pads.kt): whether a controller has been used here, and its right stick, which scrolls pages
// and sets the volume in the player. Computers don't read controllers.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../data/ui_memory.dart';

// The right stick's dead middle.
const stickDead = 0.2;

// Whether a key came from a controller: one whose source Android says is a controller.
bool fromPad(KeyEvent e) =>
    e.deviceType == ui.KeyEventDeviceType.gamepad || e.deviceType == ui.KeyEventDeviceType.joystick;

class Controllers extends ChangeNotifier {
  @visibleForTesting
  Controllers({bool? android}) : _android = android ?? (!kIsWeb && Platform.isAndroid);

  // The app's one; a test puts its own in.
  static Controllers shared = Controllers();

  final bool _android;

  // The right stick, past its dead middle (x right, y down), or zero: pages scroll with it, and
  // the player sets the volume.
  final rightStick = ValueNotifier<Offset>(Offset.zero);

  UiMemory? _memory;
  bool _seen = false;
  bool _started = false;

  // A controller has been used or connected on this device: the Controls page shows its buttons.
  bool get seen => _seen;

  void start({UiMemory? memory}) {
    if (_started) return;
    _started = true;
    _memory = memory;
    _seen = memory?.get<bool>('controllerSeen') ?? false;
    if (_android) _listenAndroid();
  }

  // A controller seen, kept for the next start.
  @visibleForTesting
  void saw() {
    if (_seen) return;
    _seen = true;
    _memory?.set('controllerSeen', true);
    notifyListeners();
  }

  static const _channel = MethodChannel('watcher/controller');

  void _listenAndroid() {
    _channel.setMethodCallHandler((call) async {
      final m = call.arguments;
      if (m is! Map) return;
      switch (call.method) {
        case 'pad':
          saw();
        case 'stick':
          final at = Offset((m['x'] as num).toDouble(), (m['y'] as num).toDouble());
          rightStick.value = at.distance < stickDead ? Offset.zero : at;
      }
    });
  }
}
