// The device's own volume, which the player's volume is: moving the player's slider moves the
// phone's or computer's volume, and the device's volume keys move the slider. Android and
// Windows answer through the app's own channels, Linux through wpctl or pactl, and a Mac
// through osascript. Where none of them answers, the player keeps a volume of its own.
import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

typedef Level = ({double level, bool muted});

class DeviceVolume {
  // True once the device has answered, so the player follows it.
  bool linked = false;
  Level? _seen;
  double? _wantLevel;
  bool? _wantMuted;
  bool _writing = false;
  String? _linuxTool;

  // The device's volume when the player opens, or null when it can't be followed here.
  Future<Level?> start() async {
    final now = await _read();
    linked = now != null;
    _seen = now;
    return now;
  }

  // Sets the device's volume. Calls made while one is still on its way are folded into one, so
  // dragging the slider doesn't queue up dozens.
  void write({double? level, bool? muted}) {
    if (!linked) return;
    if (level != null) _wantLevel = level.clamp(0.0, 1.0);
    if (muted != null) _wantMuted = muted;
    if (!_writing) unawaited(_flush());
  }

  Future<void> _flush() async {
    _writing = true;
    try {
      while (_wantLevel != null || _wantMuted != null) {
        final level = _wantLevel;
        final muted = _wantMuted;
        _wantLevel = null;
        _wantMuted = null;
        await _set(level, muted);
      }
      // A phone has a few steps of volume, so what it settled on is what counts as seen.
      _seen = await _read() ?? _seen;
    } finally {
      _writing = false;
    }
    if (_wantLevel != null || _wantMuted != null) unawaited(_flush());
  }

  // The device's volume if something other than the player changed it since it was last seen.
  Future<Level?> changed() async {
    if (!linked || _writing) return null;
    final now = await _read();
    final seen = _seen;
    if (now == null || _writing) return null;
    _seen = now;
    if (seen != null && (now.level - seen.level).abs() < 0.01 && now.muted == seen.muted) {
      return null;
    }
    return now;
  }

  Future<Level?> _read() async {
    try {
      if (Platform.isAndroid) return _level(await _android.invokeMethod<Map>('volume'));
      if (Platform.isWindows) return _level(await _windows.invokeMethod<Map>('get'));
      if (Platform.isLinux) return await _linuxRead();
      if (Platform.isMacOS) return await _macRead();
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    } on ProcessException {
      return null;
    }
    return null;
  }

  Future<void> _set(double? level, bool? muted) async {
    final args = {'level': ?level, 'muted': ?muted};
    try {
      if (Platform.isAndroid) {
        await _android.invokeMethod<void>('setVolume', args);
      } else if (Platform.isWindows) {
        await _windows.invokeMethod<void>('set', args);
      } else if (Platform.isLinux) {
        await _linuxSet(level, muted);
      } else if (Platform.isMacOS) {
        await _macSet(level, muted);
      }
    } on PlatformException {
      // The device said no; the slider still shows what was asked for.
    } on MissingPluginException {
      // As above.
    } on ProcessException {
      // As above.
    }
  }

  static const _android = MethodChannel('watcher/android');
  static const _windows = MethodChannel('watcher/volume');

  static Level? _level(Map<Object?, Object?>? answer) {
    final level = answer?['level'];
    if (level is! num) return null;
    return (level: level.toDouble().clamp(0.0, 1.0), muted: answer?['muted'] == true);
  }

  // PipeWire's wpctl first, then PulseAudio's pactl, whichever this computer has.
  Future<Level?> _linuxRead() async {
    if (_linuxTool != 'pactl') {
      try {
        final out = await _run('wpctl', ['get-volume', '@DEFAULT_AUDIO_SINK@']);
        final level = RegExp(r'Volume:\s*([\d.]+)').firstMatch(out ?? '')?.group(1);
        if (level != null) {
          _linuxTool = 'wpctl';
          return (level: double.parse(level).clamp(0.0, 1.0), muted: out!.contains('[MUTED]'));
        }
      } on ProcessException {
        // No PipeWire tools here.
      }
    }
    final volume = await _run('pactl', ['get-sink-volume', '@DEFAULT_SINK@']);
    final percent = RegExp(r'(\d+)%').firstMatch(volume ?? '')?.group(1);
    if (percent == null) return null;
    final mute = await _run('pactl', ['get-sink-mute', '@DEFAULT_SINK@']);
    _linuxTool = 'pactl';
    return (
      level: (int.parse(percent) / 100).clamp(0.0, 1.0),
      muted: mute?.contains('yes') ?? false,
    );
  }

  Future<void> _linuxSet(double? level, bool? muted) async {
    if (_linuxTool == 'wpctl') {
      if (level != null) {
        await _run('wpctl', ['set-volume', '@DEFAULT_AUDIO_SINK@', level.toStringAsFixed(2)]);
      }
      if (muted != null) {
        await _run('wpctl', ['set-mute', '@DEFAULT_AUDIO_SINK@', muted ? '1' : '0']);
      }
    } else {
      if (level != null) {
        await _run('pactl', ['set-sink-volume', '@DEFAULT_SINK@', '${(level * 100).round()}%']);
      }
      if (muted != null) {
        await _run('pactl', ['set-sink-mute', '@DEFAULT_SINK@', muted ? '1' : '0']);
      }
    }
  }

  // "output volume:45, input volume:50, alert volume:100, output muted:false"
  Future<Level?> _macRead() async {
    final out = await _run('osascript', ['-e', 'get volume settings']);
    final level = RegExp(r'output volume:(\d+)').firstMatch(out ?? '')?.group(1);
    if (level == null) return null;
    return (
      level: (int.parse(level) / 100).clamp(0.0, 1.0),
      muted: out!.contains('output muted:true'),
    );
  }

  Future<void> _macSet(double? level, bool? muted) async {
    if (level != null) {
      await _run('osascript', ['-e', 'set volume output volume ${(level * 100).round()}']);
    }
    if (muted != null) await _run('osascript', ['-e', 'set volume output muted $muted']);
  }

  static Future<String?> _run(String tool, List<String> args) async {
    try {
      final result = await Process.run(tool, args).timeout(const Duration(seconds: 2));
      return result.exitCode == 0 ? '${result.stdout}' : null;
    } on TimeoutException {
      return null;
    }
  }
}
