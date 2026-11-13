// Whether the screen Watcher is on shows HDR, for ranking copies (best_copies.dart): on a screen
// that doesn't, an HDR copy is turned down to ordinary colour by the player, which costs work and
// can look washed out, so an ordinary copy goes first there.
//
// Android asks its display (MainActivity's "hdrScreen"); Windows asks the monitor the window is
// on whether "Use HDR" is on in its display settings (the runner's "hdr", through DXGI). Linux
// and macOS say no for now. Asked as the app starts and again as each film starts, as a window
// may have moved to another monitor meanwhile.
//
// The player itself can't hand HDR to the screen untouched: media_kit draws the picture into a
// texture of Flutter's own, in ordinary colour, so this only orders the copies.
import 'dart:io';

import 'package:flutter/services.dart';

import '../android/host.dart';

abstract final class ScreenHdr {
  // What the screen said last; no until it has said.
  static bool now = false;

  static const _screen = MethodChannel('watcher/screen');

  static Future<bool> check() async {
    if (Platform.isAndroid) {
      now = await AndroidHost.hdrScreen();
    } else if (Platform.isWindows) {
      try {
        now = await _screen.invokeMethod<bool>('hdr') ?? false;
      } on PlatformException {
        now = false;
      } on MissingPluginException {
        now = false;
      }
    } else {
      // Linux and macOS: not asked yet, so no.
      now = false;
    }
    return now;
  }
}
