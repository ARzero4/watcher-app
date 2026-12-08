// Game controllers. Android turns a controller's buttons, D-pad and left stick into keys itself;
// Windows, Linux and macOS give a Flutter app nothing from one, so there the gamepads package
// reads it and this turns what it reads into the same keys: the D-pad and left stick into the
// arrows, A into OK (held for options), B into Back, and so on (the map is on the Controls
// page). Every page, menu and the player then work with a controller as with a keyboard or a
// remote, with nothing of their own to learn. Nothing is read while Watcher's window isn't the
// one in front, and every held key comes up when it stops being, or the controller goes.
//
// A controller also vibrates (rumble.dart): through the gamepads package on a computer, and on
// Android through the activity (Pads.kt), which knows which controller pressed last.
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show GestureBinding, PointerDownEvent, PointerEvent;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:gamepads/gamepads.dart';
import 'package:gamepads_platform_interface/gamepads_platform_interface.dart';

import '../data/ui_memory.dart';
import 'rumble.dart';

export 'rumble.dart' show Buzz;

// A controller's buttons, by place: A is the bottom face button on every controller (Cross on a
// PlayStation's, B on a Nintendo's), as SDL and the gamepads package number them.
enum PadKey { up, down, left, right, a, b, x, y, lb, rb, lt, rt, view, start, l3, r3 }

const padDirections = {PadKey.up, PadKey.down, PadKey.left, PadKey.right};
// Held down, these repeat as a keyboard's keys do: moving, and the shoulder buttons, which seek
// in the player.
const _repeating = {...padDirections, PadKey.lb, PadKey.rb};

// The keys the app already answers, from a keyboard, a remote or Android's own controller keys.
const padLogical = <PadKey, LogicalKeyboardKey>{
  PadKey.up: LogicalKeyboardKey.arrowUp,
  PadKey.down: LogicalKeyboardKey.arrowDown,
  PadKey.left: LogicalKeyboardKey.arrowLeft,
  PadKey.right: LogicalKeyboardKey.arrowRight,
  PadKey.a: LogicalKeyboardKey.gameButtonA,
  PadKey.b: LogicalKeyboardKey.gameButtonB,
  PadKey.x: LogicalKeyboardKey.gameButtonX,
  PadKey.y: LogicalKeyboardKey.gameButtonY,
  PadKey.lb: LogicalKeyboardKey.gameButtonLeft1,
  PadKey.rb: LogicalKeyboardKey.gameButtonRight1,
  PadKey.lt: LogicalKeyboardKey.gameButtonLeft2,
  PadKey.rt: LogicalKeyboardKey.gameButtonRight2,
  PadKey.view: LogicalKeyboardKey.gameButtonSelect,
  PadKey.start: LogicalKeyboardKey.gameButtonStart,
  PadKey.l3: LogicalKeyboardKey.gameButtonThumbLeft,
  PadKey.r3: LogicalKeyboardKey.gameButtonThumbRight,
};

// Physical keys of their own, so a keyboard's arrow held at the same time stays a key apart.
const padPhysical = <PadKey, PhysicalKeyboardKey>{
  PadKey.up: PhysicalKeyboardKey.gameButton13,
  PadKey.down: PhysicalKeyboardKey.gameButton14,
  PadKey.left: PhysicalKeyboardKey.gameButton15,
  PadKey.right: PhysicalKeyboardKey.gameButton16,
  PadKey.a: PhysicalKeyboardKey.gameButtonA,
  PadKey.b: PhysicalKeyboardKey.gameButtonB,
  PadKey.x: PhysicalKeyboardKey.gameButtonX,
  PadKey.y: PhysicalKeyboardKey.gameButtonY,
  PadKey.lb: PhysicalKeyboardKey.gameButtonLeft1,
  PadKey.rb: PhysicalKeyboardKey.gameButtonRight1,
  PadKey.lt: PhysicalKeyboardKey.gameButtonLeft2,
  PadKey.rt: PhysicalKeyboardKey.gameButtonRight2,
  PadKey.view: PhysicalKeyboardKey.gameButtonSelect,
  PadKey.start: PhysicalKeyboardKey.gameButtonStart,
  PadKey.l3: PhysicalKeyboardKey.gameButtonThumbLeft,
  PadKey.r3: PhysicalKeyboardKey.gameButtonThumbRight,
};

const _buttons = <GamepadButton, PadKey>{
  GamepadButton.a: PadKey.a,
  GamepadButton.b: PadKey.b,
  GamepadButton.x: PadKey.x,
  GamepadButton.y: PadKey.y,
  GamepadButton.leftBumper: PadKey.lb,
  GamepadButton.rightBumper: PadKey.rb,
  GamepadButton.back: PadKey.view,
  GamepadButton.start: PadKey.start,
  GamepadButton.leftStick: PadKey.l3,
  GamepadButton.rightStick: PadKey.r3,
};

const _dpad = <GamepadButton, PadKey>{
  GamepadButton.dpadUp: PadKey.up,
  GamepadButton.dpadDown: PadKey.down,
  GamepadButton.dpadLeft: PadKey.left,
  GamepadButton.dpadRight: PadKey.right,
};

// A stick counts as pushed past this, and as let go only once back under the second, so one
// resting near the line doesn't flicker on and off.
const stickPress = 0.55, stickRelease = 0.35;
// A trigger presses at half way, and lets go below 0.3.
const triggerPress = 0.5, triggerRelease = 0.3;
// The right stick's dead middle.
const stickDead = 0.2;

// A held key repeats after 400 ms, then every 110 ms, and every 60 ms once held 1.5 s.
const firstRepeat = Duration(milliseconds: 400);
const slowRepeat = Duration(milliseconds: 110);
const fastRepeat = Duration(milliseconds: 60);
const fastAfter = Duration(milliseconds: 1500);

enum KeyPhase { down, repeat, up }

typedef PadPress = ({String pad, PadKey key, KeyPhase phase});

// Which way a stick at (x, y) points (y up is positive), given the way it [held] before: only the
// axis pushed furthest counts, so a diagonal doesn't zig-zag between two ways.
PadKey? stickWay(double x, double y, PadKey? held) {
  final ax = x.abs(), ay = y.abs();
  if (held != null) {
    final across = held == PadKey.left || held == PadKey.right ? ay : ax;
    final along = switch (held) {
      PadKey.right => x,
      PadKey.left => -x,
      PadKey.up => y,
      _ => -y,
    };
    if (along >= stickRelease && along >= across) return held;
  }
  if (ax >= ay && ax > stickPress) return x > 0 ? PadKey.right : PadKey.left;
  if (ay > ax && ay > stickPress) return y > 0 ? PadKey.up : PadKey.down;
  return null;
}

class _Pad {
  final buttons = <PadKey>{};
  // D-pad directions held, the last pressed last: it wins over the stick and the others.
  final dpad = <PadKey>[];
  double x = 0, y = 0;
  PadKey? stick;
  PadKey? way;
  bool lt = false, rt = false;
}

// Turns what controllers report into key presses: [out] gets each key down, repeat and up, in
// strict pairs, however many controllers hold the same key.
class PadKeys {
  PadKeys(this.out);

  final void Function(PadPress press) out;
  // The right stick, past its dead middle (x right, y down), or zero.
  void Function(String pad, Offset at)? onStick;

  final _pads = <String, _Pad>{};
  final _held = <PadKey, int>{};
  final _by = <PadKey, String>{};
  final _timers = <PadKey, Timer>{};

  _Pad _pad(String id) => _pads.putIfAbsent(id, _Pad.new);

  bool isHeld(PadKey key) => (_held[key] ?? 0) > 0;

  void button(String pad, GamepadButton button, bool down) {
    final p = _pad(pad);
    if (_dpad[button] case final way?) {
      p.dpad.remove(way);
      if (down) p.dpad.add(way);
      return _steer(pad, p);
    }
    if (button == GamepadButton.leftTrigger) return _trigger(pad, p, PadKey.lt, down ? 1 : 0);
    if (button == GamepadButton.rightTrigger) return _trigger(pad, p, PadKey.rt, down ? 1 : 0);
    final key = _buttons[button];
    if (key == null) return;
    if (down && p.buttons.add(key)) _down(pad, key);
    if (!down && p.buttons.remove(key)) _up(key);
  }

  void axis(String pad, GamepadAxis axis, double value) {
    final p = _pad(pad);
    switch (axis) {
      case GamepadAxis.leftStickX:
        p.x = value;
        _steer(pad, p);
      case GamepadAxis.leftStickY:
        p.y = value;
        _steer(pad, p);
      case GamepadAxis.rightStickX || GamepadAxis.rightStickY:
        final at = axis == GamepadAxis.rightStickX ? value : -value;
        _right[pad] = axis == GamepadAxis.rightStickX
            ? Offset(at, _right[pad]?.dy ?? 0)
            : Offset(_right[pad]?.dx ?? 0, at);
        final r = _right[pad]!;
        onStick?.call(pad, r.distance < stickDead ? Offset.zero : r);
      case GamepadAxis.leftTrigger:
        _trigger(pad, p, PadKey.lt, value);
      case GamepadAxis.rightTrigger:
        _trigger(pad, p, PadKey.rt, value);
    }
  }

  final _right = <String, Offset>{};

  void _trigger(String pad, _Pad p, PadKey key, double value) {
    final was = key == PadKey.lt ? p.lt : p.rt;
    final now = was ? value >= triggerRelease : value > triggerPress;
    if (now == was) return;
    key == PadKey.lt ? p.lt = now : p.rt = now;
    now ? _down(pad, key) : _up(key);
  }

  void _steer(String pad, _Pad p) {
    p.stick = stickWay(p.x, p.y, p.stick);
    final way = p.dpad.isNotEmpty ? p.dpad.last : p.stick;
    if (way == p.way) return;
    final old = p.way;
    p.way = way;
    if (old != null) _up(old);
    if (way != null) _down(pad, way);
  }

  void _down(String pad, PadKey key) {
    _by[key] = pad;
    final count = (_held[key] ?? 0) + 1;
    _held[key] = count;
    if (count > 1) return;
    out((pad: pad, key: key, phase: KeyPhase.down));
    if (!_repeating.contains(key)) return;
    _timers[key] = Timer(firstRepeat, () => _repeat(key, firstRepeat));
  }

  void _repeat(PadKey key, Duration held) {
    if (!isHeld(key)) return;
    out((pad: _by[key]!, key: key, phase: KeyPhase.repeat));
    final gap = held >= fastAfter ? fastRepeat : slowRepeat;
    _timers[key] = Timer(gap, () => _repeat(key, held + gap));
  }

  void _up(PadKey key) {
    final count = _held[key] ?? 0;
    if (count == 0) return;
    _held[key] = count - 1;
    if (count > 1) return;
    _timers.remove(key)?.cancel();
    out((pad: _by[key]!, key: key, phase: KeyPhase.up));
  }

  // A controller gone: whatever it held comes up.
  void release(String pad) {
    final p = _pads.remove(pad);
    if (p == null) return;
    for (final key in p.buttons) {
      _up(key);
    }
    if (p.way != null) _up(p.way!);
    if (p.lt) _up(PadKey.lt);
    if (p.rt) _up(PadKey.rt);
    if (_right.remove(pad) != null) onStick?.call(pad, Offset.zero);
  }

  // The window lost the focus: every held key comes up, and each controller starts afresh.
  void releaseAll() {
    for (final pad in _pads.keys.toList()) {
      release(pad);
    }
  }
}

// Who made a controller, for the names on its buttons (the Controls page).
enum PadFamily { xbox, playStation, nintendo }

PadFamily familyOf(int? vendor) => switch (vendor) {
  0x054C => PadFamily.playStation,
  0x057E => PadFamily.nintendo,
  _ => PadFamily.xbox,
};

// Whether a key came from a controller: one turned into keys here, or (on Android) one whose
// source Android says is a controller.
bool fromPad(KeyEvent e) =>
    e.deviceType == ui.KeyEventDeviceType.gamepad || e.deviceType == ui.KeyEventDeviceType.joystick;

bool isGameButton(LogicalKeyboardKey key) => padLogical.values.contains(key) && !_arrow(key);

bool _arrow(LogicalKeyboardKey key) =>
    key == LogicalKeyboardKey.arrowUp ||
    key == LogicalKeyboardKey.arrowDown ||
    key == LogicalKeyboardKey.arrowLeft ||
    key == LogicalKeyboardKey.arrowRight;

class Controllers extends ChangeNotifier with WidgetsBindingObserver {
  @visibleForTesting
  Controllers({
    void Function(ui.KeyData data)? inject,
    RumbleSend? send,
    int Function()? nowMs,
    bool? bridged,
    bool? android,
  }) : _inject = inject ?? _handleKeyData,
       _bridged = bridged ?? _onComputer,
       _android = android ?? (!kIsWeb && Platform.isAndroid) {
    rumble = Rumble(send: send ?? _send, nowMs: nowMs);
    keys = PadKeys(_press)..onStick = _stick;
  }

  // The app's one; a test puts its own in.
  static Controllers shared = Controllers();

  static bool get _onComputer =>
      !kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS);

  final void Function(ui.KeyData data) _inject;
  final bool _bridged, _android;
  late final Rumble rumble;
  late final PadKeys keys;

  // Whether controllers are read here and turned into keys (a computer), not by Android.
  bool get bridged => _bridged;

  // The right stick, past its dead middle (x right, y down), or zero: pages scroll with it, and
  // a computer's player sets the volume.
  final rightStick = ValueNotifier<Offset>(Offset.zero);

  UiMemory? _memory;
  bool _seen = false, _canVibrate = false;
  PadFamily _family = PadFamily.xbox;

  // A controller has been used or connected on this device: the Controls page shows its buttons.
  bool get seen => _seen;
  // One that can vibrate: Settings offers the switch.
  bool get canVibrate => _canVibrate;
  PadFamily get family => _family;

  bool get vibration => rumble.on;
  set vibration(bool on) {
    if (rumble.on == on) return;
    rumble.on = on;
    if (!on) _stopAll();
    _memory?.set('controllerVibration', on);
    notifyListeners();
  }

  bool _started = false;
  bool _focused = true;
  final _known = <String>{};
  final _vendors = <String, int>{};
  final _clock = Stopwatch()..start();
  // The key being handled now, and whether the move it asked for has been told (moved).
  KeyEvent? _current;
  bool _told = false;
  // An edge was bumped since the focus last moved, so a held key bumps it once.
  bool _edge = false;

  void start({UiMemory? memory, bool listen = true}) {
    if (_started) return;
    _started = true;
    _memory = memory;
    _seen = memory?.get<bool>('controllerSeen') ?? false;
    _canVibrate = memory?.get<bool>('controllerVibrates') ?? false;
    _family = PadFamily.values.asNameMap()[memory?.get<String>('controllerFamily')] ?? _family;
    rumble.on = memory?.get<bool>('controllerVibration') ?? true;
    HardwareKeyboard.instance.addHandler(_see);
    WidgetsBinding.instance.addObserver(this);
    GestureBinding.instance.pointerRouter.addGlobalRoute(_pointer);
    final life = WidgetsBinding.instance.lifecycleState;
    _focused = life == null || life == AppLifecycleState.resumed;
    rumble.focused = _focused;
    if (!listen) return;
    if (_bridged) _listenPads();
    if (_android) _listenAndroid();
  }

  @visibleForTesting
  void stop() {
    if (!_started) return;
    _started = false;
    keys.releaseAll();
    HardwareKeyboard.instance.removeHandler(_see);
    WidgetsBinding.instance.removeObserver(this);
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_pointer);
  }

  // --- A computer: the gamepads package ---

  void _listenPads() {
    Gamepads.normalizedEvents.listen(_event, onError: (Object _) {});
    Gamepads.connectionEvents.listen((e) {
      if (e.type == GamepadConnectionEventType.connected) {
        unawaited(_meet(e.gamepadId));
      } else {
        keys.release(e.gamepadId);
        _known.remove(e.gamepadId);
        unawaited(GamepadsPlatformInterface.instance.stopRumble(e.gamepadId));
        if (rumble.pad == e.gamepadId) rumble.pad = null;
      }
    }, onError: (Object _) {});
    // Those connected before Watcher started.
    unawaited(() async {
      try {
        final pads = await GamepadsPlatformInterface.instance.listGamepads();
        for (final p in pads) {
          unawaited(_meet(p.id, vendor: p.vendorId));
          unawaited(p.dispose());
        }
      } on Object {
        // None, or no plugin (a test).
      }
    }());
  }

  void _event(NormalizedGamepadEvent e) {
    final id = e.gamepadId, vendor = e.rawEvent.vendorId;
    if (!_known.contains(id)) unawaited(_meet(id, vendor: vendor));
    // Its maker, once its first press says (a controller connected after Watcher started).
    if (vendor != null && _vendors[id] != vendor) {
      _vendors[id] = vendor;
      _saw(vendor: vendor);
    }
    hear(id, button: e.button, axis: e.axis, value: e.value);
  }

  // One thing a controller reported; nothing while Watcher's window isn't the one in front.
  @visibleForTesting
  void hear(String pad, {GamepadButton? button, GamepadAxis? axis, double value = 1}) {
    if (!_focused) return;
    if (button != null) {
      keys.button(pad, button, value != 0);
    } else if (axis != null) {
      keys.axis(pad, axis, value);
    }
  }

  Future<void> _meet(String id, {int? vendor}) async {
    if (!_known.add(id)) return;
    _saw(vendor: vendor);
    try {
      if (await GamepadsPlatformInterface.instance.hasRumble(id)) _saw(vibrates: true);
    } on Object {
      // No vibration on this one.
    }
  }

  // A controller seen (and whether it vibrates, and who made it), kept for the next start.
  @visibleForTesting
  void saw({int? vendor, bool vibrates = false}) => _saw(vendor: vendor, vibrates: vibrates);

  void _saw({int? vendor, bool vibrates = false}) {
    final family = vendor == null ? _family : familyOf(vendor);
    final changed = !_seen || (vibrates && !_canVibrate) || family != _family;
    if (!changed) return;
    _seen = true;
    _canVibrate = _canVibrate || vibrates;
    _family = family;
    _memory
      ?..set('controllerSeen', true)
      ..set('controllerVibrates', _canVibrate)
      ..set('controllerFamily', _family.name);
    notifyListeners();
  }

  // Every press goes in, the keys let go as the window lost the focus too, so none stays down.
  void _press(PadPress p) {
    rumble.pad = p.pad;
    final before = FocusManager.instance.primaryFocus;
    _told = false;
    final logical = padLogical[p.key]!;
    _inject(
      ui.KeyData(
        timeStamp: _clock.elapsed,
        type: switch (p.phase) {
          KeyPhase.down => ui.KeyEventType.down,
          KeyPhase.repeat => ui.KeyEventType.repeat,
          KeyPhase.up => ui.KeyEventType.up,
        },
        physical: padPhysical[p.key]!.usbHidUsage,
        logical: logical.keyId,
        character: null,
        synthesized: true,
        deviceType: ui.KeyEventDeviceType.gamepad,
      ),
    );
    // Something that moves the focus by itself (a shelf, a list) rather than through the app's
    // move (moved): a tick for it too.
    if (padDirections.contains(p.key) && p.phase != KeyPhase.up && !_told) {
      if (FocusManager.instance.primaryFocus != before) {
        rumble.buzz(Buzz.tick, repeat: p.phase == KeyPhase.repeat);
      }
    }
  }

  static void _handleKeyData(ui.KeyData data) {
    // The same way into the app as the window's own keys: to HardwareKeyboard's handlers, then
    // to the focus, its Shortcuts and Actions. Deprecated for embedders; still how a synthesized
    // key is handed in.
    // ignore: deprecated_member_use
    ServicesBinding.instance.keyEventManager.handleKeyData(data);
  }

  void _stick(String pad, Offset at) {
    if (!_focused && at != Offset.zero) return;
    if (at != Offset.zero) rumble.pad = pad;
    rightStick.value = at;
  }

  void _send(String pad, Effect e) {
    if (_android) {
      unawaited(
        _channel
            .invokeMethod<bool>('rumble', {'low': e.low, 'high': e.high, 'ms': e.ms})
            .catchError((Object _) => false),
      );
      return;
    }
    unawaited(
      GamepadsPlatformInterface.instance
          .rumble(
            pad,
            lowFrequency: e.low,
            highFrequency: e.high,
            duration: Duration(milliseconds: e.ms),
          )
          .catchError((Object _) => false),
    );
  }

  void _stopAll() {
    rumble.cancel();
    if (_android) {
      unawaited(_channel.invokeMethod<void>('stop').catchError((Object _) {}));
      return;
    }
    if (!_bridged) return;
    for (final id in _known) {
      unawaited(GamepadsPlatformInterface.instance.stopRumble(id).catchError((Object _) => false));
    }
  }

  // --- Android: Pads.kt ---

  static const _channel = MethodChannel('watcher/controller');

  void _listenAndroid() {
    _channel.setMethodCallHandler((call) async {
      final m = call.arguments;
      if (m is! Map) return;
      switch (call.method) {
        case 'pad':
          _saw(vendor: m['vendor'] as int?, vibrates: m['vibrates'] == true);
        case 'stick':
          final at = Offset((m['x'] as num).toDouble(), (m['y'] as num).toDouble());
          rightStick.value = at.distance < stickDead ? Offset.zero : at;
      }
    });
  }

  // --- Every key, from anything ---

  // Heard before the focus has the key: which key it is, whether a controller pressed it, and
  // the buzz for OK, Back and play.
  bool _see(KeyEvent e) {
    _current = e;
    if (e is! KeyDownEvent) return false;
    _edge = false;
    final pad = fromPad(e);
    if (_android) {
      // Android's keys from a controller: Pads.kt vibrates only when the last key was one.
      if (isGameButton(e.logicalKey)) _saw();
      rumble.pad = _seen && _canVibrate ? 'android' : null;
    } else if (!pad) {
      // A keyboard's key: the controller wasn't what pressed it.
      rumble.pad = null;
    }
    if (!pad && !_android) return false;
    final key = e.logicalKey;
    if (key == LogicalKeyboardKey.gameButtonA) {
      rumble.buzz(Buzz.ok);
    } else if (key == LogicalKeyboardKey.gameButtonB) {
      rumble.buzz(Buzz.back);
    } else if (key == LogicalKeyboardKey.gameButtonX) {
      rumble.buzz(Buzz.play);
    }
    return false;
  }

  void _pointer(PointerEvent e) {
    if (e is PointerDownEvent && !_android) rumble.pad = null;
  }

  // The app's move (moves.dart) went somewhere, or found nothing that way: a tick, or a bump at
  // the edge, once for a held key.
  void moved(bool moved) {
    _told = true;
    final repeat = _current is KeyRepeatEvent;
    if (moved) {
      _edge = false;
      rumble.buzz(Buzz.tick, repeat: repeat);
    } else if (!_edge) {
      _edge = true;
      rumble.buzz(Buzz.bump);
    }
  }

  // A buzz for something the app did for a controller's press (holding OK, a seek step).
  void buzz(Buzz what, {bool repeat = false}) => rumble.buzz(what, repeat: repeat);

  // Set by the full player while it's open: whether its film is playing now.
  set filmPlaying(bool Function()? playing) => rumble.filmPlaying = playing ?? () => false;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final focused = state == AppLifecycleState.resumed;
    if (focused == _focused) return;
    _focused = focused;
    rumble.focused = focused;
    if (focused) return;
    // Behind another window, minimised or closing: every held key up, the motors still.
    keys.releaseAll();
    rightStick.value = Offset.zero;
    _stopAll();
  }
}
