// The device's own volume (the phone's media volume, the computer's output): followed, and moved
// by the player only once its own volume is at an end (volume_boost.dart). Android and
// Windows answer through the app's own channels, Linux through wpctl or pactl, and a Mac
// through osascript. Where none of them answers, the player keeps a volume of its own.
//
// The player looks for a change each second. Android and Windows answer that cheaply. Linux
// and a Mac would start a program each time, so Linux reads the volume only once the sound
// system says an output changed (pactl subscribe, one program for as long as the player looks),
// and a Mac, or a Linux without pactl, reads it every few seconds.
import 'dart:async';
import 'dart:convert';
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
  // Linux: `pactl subscribe` while the player looks for changes, and whether an output (a sink)
  // or the default one changed since the volume was last read. Let go once nothing has looked
  // for a while, as the player that looked has closed.
  Process? _events;
  bool _eventsFailed = false;
  bool _heard = true;
  Timer? _unused;
  // Where nothing says when the volume changes, it's read at most this often.
  final _sinceRead = Stopwatch();
  static const _readEvery = Duration(seconds: 3);

  // Whether the device itself is muted, as last seen. The player's own mute is kept apart, in
  // the player.
  bool get muted => _seen?.muted ?? false;

  // The device's volume as last seen (0 to 1), or null where it can't be followed.
  double? get level => linked ? _seen?.level : null;

  // The device's volume when the player opens, or null when it can't be followed here.
  Future<Level?> start() async {
    final now = await _read();
    linked = now != null;
    _seen = now;
    return now;
  }

  // Writes asked for so far: a read that began before the last of them says what the device was
  // before it, and isn't taken as the device's own change.
  int _writes = 0;

  // Sets the device's volume. Calls made while one is still on its way are folded into one, so
  // dragging the slider doesn't queue up dozens. ([panel] is kept for callers; Watcher's own bar
  // shows the device's level, and no key presses are faked to bring up the system's panel.)
  void write({double? level, bool? muted, bool panel = false}) {
    if (!linked) return;
    _writes++;
    if (level != null) {
      _wantLevel = level.clamp(0.0, 1.0);
      // Shown at once ([level]); what the device settles on is read once it's written.
      final seen = _seen;
      if (seen != null) _seen = (level: _wantLevel!, muted: seen.muted);
    }
    if (muted != null) {
      _wantMuted = muted;
      // Shown at once ([muted]); what the device settles on is read once it's written.
      final seen = _seen;
      if (seen != null) _seen = (level: seen.level, muted: muted);
    }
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
      // A phone has a few steps of volume, so what it settled on is what counts as seen; unless
      // another write came while it was read.
      final writes = _writes;
      final settled = await _read();
      if (writes == _writes) _seen = settled ?? _seen;
    } finally {
      _writing = false;
    }
    if (_wantLevel != null || _wantMuted != null) unawaited(_flush());
  }

  // The device's volume if something other than the player changed it since it was last seen.
  Future<Level?> changed() async {
    if (!linked || _writing || !_due()) return null;
    final writes = _writes;
    final now = await _read();
    final seen = _seen;
    // Written to meanwhile: what was read is from before that.
    if (now == null || _writing || writes != _writes) return null;
    _seen = now;
    if (seen != null && (now.level - seen.level).abs() < 0.01 && now.muted == seen.muted) {
      return null;
    }
    return now;
  }

  // Whether to read the volume now, looking for a change.
  bool _due() {
    if (Platform.isLinux) {
      _listen();
      if (_events != null) {
        if (!_heard) return false;
        _heard = false;
        return true;
      }
    } else if (!Platform.isMacOS) {
      return true;
    }
    if (_sinceRead.isRunning && _sinceRead.elapsed < _readEvery) return false;
    _sinceRead
      ..reset()
      ..start();
    return true;
  }

  // Starts `pactl subscribe`, unless it's running or can't run here, and lets it go 10 s after
  // the last look.
  void _listen() {
    _unused?.cancel();
    _unused = Timer(const Duration(seconds: 10), stop);
    if (_events != null || _eventsFailed) return;
    _eventsFailed = true; // Until it's up, and for good if it never comes.
    unawaited(() async {
      final Process events;
      try {
        events = await Process.start('pactl', ['subscribe']);
      } on Object {
        return;
      }
      if (_unused?.isActive != true) {
        events.kill();
        _eventsFailed = false;
        return;
      }
      _events = events;
      _heard = true;
      final started = Stopwatch()..start();
      unawaited(events.stderr.drain<void>().catchError((Object _) {}));
      events.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(
            (line) {
              // "Event 'change' on sink #53": an output's volume or mute; "on server": the default
              // output changed. A program's own stream ("sink-input") isn't the device's volume.
              if (line.contains(' on sink #') || line.contains(' on server')) _heard = true;
            },
            onDone: () {
              // Let go of on purpose (stop), or ended by itself. One that ends at once can't
              // follow here (no sound server it can reach): the volume is read every few seconds
              // instead. One that ran a while is started again at the next look.
              if (_events != events) return;
              _events = null;
              _heard = true;
              _eventsFailed = started.elapsed < const Duration(seconds: 5);
            },
            onError: (Object _) {},
            cancelOnError: false,
          );
      _eventsFailed = false;
    }());
  }

  // Lets go of what follows the device's volume. Looking again starts it afresh.
  void stop() {
    _unused?.cancel();
    _unused = null;
    final events = _events;
    _events = null;
    _heard = true;
    events?.kill();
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

  // A program's output, or null when it fails or takes over 2 s: one that hangs (osascript, wpctl
  // on a stuck sound server) is ended, rather than one more left running at each look.
  static Future<String?> _run(String tool, List<String> args) async {
    final process = await Process.start(tool, args);
    final out = process.stdout.transform(utf8.decoder).join();
    unawaited(process.stderr.drain<void>().catchError((Object _) {}));
    try {
      final code = await process.exitCode.timeout(const Duration(seconds: 2));
      return code == 0 ? await out : null;
    } on TimeoutException {
      process.kill();
      unawaited(out.then((_) {}, onError: (Object _) {}));
      return null;
    }
  }
}
