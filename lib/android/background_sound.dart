// "Keep playing sound with the screen off", on a phone (not a TV), off unless chosen in the
// player's settings: locking the phone or leaving Watcher (and closing its small window) lets
// the film's sound carry on, with the picture let go meanwhile, and coming back brings the
// picture back where the film has got to. Android allows it only under a media-playback service
// started while Watcher is on screen (PlaybackService.kt, which MediaControls.kt starts as the
// film plays), whose notification has the film's controls.
import 'dart:io';

import 'package:flutter/services.dart';

import '../design/tokens.dart' show onTv;

abstract final class BackgroundSound {
  static const _media = MethodChannel('watcher/media');

  // Where it can be offered at all.
  static bool get offered => Platform.isAndroid && !onTv;

  // Tells Android whether the open player's sound may carry on in the background.
  static Future<void> allow(bool on) async {
    if (!offered) return;
    try {
      await _media.invokeMethod<void>('keepSound', {'on': on});
    } on PlatformException {
      // Refused: the film pauses on leaving, as before.
    } on MissingPluginException {
      // An older build.
    }
  }
}

// The picture track let go while nothing shows it, and taken up again on return. [read] and
// [set] are the engine's mpv property calls.
class HiddenPicture {
  HiddenPicture(this.read, this.set);

  final Future<String> Function(String name) read;
  final Future<void> Function(String name, String value) set;
  String? _was;

  bool get hidden => _was != null;

  Future<void> hide() async {
    if (_was != null) return;
    final now = await read('vid');
    if (now.isEmpty || now == 'no') return;
    _was = now;
    await set('vid', 'no');
  }

  Future<void> show() async {
    final was = _was;
    if (was == null) return;
    _was = null;
    await set('vid', was);
  }
}
