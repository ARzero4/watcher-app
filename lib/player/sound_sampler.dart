// Stretches of a film's sound decoded apart from the player, for fingerprinting an episode's
// opening and end (intro_finder.dart): a second player with no picture and no speakers decodes a
// stretch as fast as it arrives into a sound file of its own (mpv's pcm output, one channel at
// 16 kHz). Subtitles are synced only by what has played (subtitle_sync.dart), never by sound
// heard ahead.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:media_kit/media_kit.dart';
import 'package:path_provider/path_provider.dart';

import 'subtitle_sync.dart';

const _rate = 16000;

// A name for a sound file of its own: two players at once (the mini player and a full one) never
// write or delete each other's.
var _files = 0;
@visibleForTesting
String soundFileName(String kind) => 'watcher-$kind-$pid-${_files++}.wav';

Future<bool> _decode(
  String url,
  Map<String, String> headers,
  double start,
  double each,
  File file,
  Duration limit, {
  String? audio,
  bool Function()? still,
}) async {
  if (still != null && !still()) return false;
  final player = Player(
    configuration: const PlayerConfiguration(title: 'Watcher listening', muted: false),
  );
  // Looked at twice a second: no longer wanted, the hidden player stops reading at once.
  final gone = Completer<void>();
  final watch = still == null
      ? null
      : Timer.periodic(const Duration(milliseconds: 500), (_) {
          if (!still() && !gone.isCompleted) gone.complete();
        });
  try {
    final native = player.platform;
    if (native is! NativePlayer) return false;
    // A copy whose sound is a file of its own is heard from that file.
    if (audio != null) await native.setProperty('audio-files', audio);
    for (final (name, value) in [
      ('vid', 'no'),
      ('sid', 'no'),
      ('ao', 'pcm'),
      ('ao-pcm-file', file.path),
      ('ao-pcm-waveheader', 'yes'),
      ('untimed', 'yes'),
      ('audio-channels', 'mono'),
      ('audio-samplerate', '$_rate'),
      ('audio-format', 's16'),
      ('hr-seek', 'yes'),
      ('volume', '100'),
    ]) {
      await native.setProperty(name, value);
    }
    // Handled even if the open below fails, as the stream then closes with no end heard.
    final done = player.stream.completed.firstWhere((c) => c).catchError((Object _) => false);
    await player.open(
      Media(
        url,
        httpHeaders: headers,
        start: Duration(milliseconds: (start * 1000).round()),
        end: Duration(milliseconds: ((start + each) * 1000).round()),
      ),
    );
    await Future.any([done, gone.future]).timeout(limit);
    return !gone.isCompleted;
  } on Object {
    return false;
  } finally {
    watch?.cancel();
    await player.dispose();
  }
}

// The sound of [seconds] of [url] from [start], as 16-bit samples at [soundRate] a second, one
// channel; null when it couldn't be decoded in [limit], or was no longer wanted ([still]). For
// fingerprinting an episode's opening or end (intro_finder.dart), from what the fast lane or the
// file already holds (FastLane.stills: a stretch the lane no longer has ends the sound there).
// [audio]: the copy's sound when it's a file of its own.
const soundRate = _rate;

Future<Int16List?> decodeSound(
  String url,
  Map<String, String> headers,
  double start,
  double seconds, {
  String? audio,
  bool Function()? still,
  Duration limit = const Duration(seconds: 90),
}) async {
  final folder = await getTemporaryDirectory();
  final file = File('${folder.path}/${soundFileName('print')}');
  try {
    if (!await _decode(url, headers, start, seconds, file, limit, audio: audio, still: still)) {
      return null;
    }
    final bytes = await file.readAsBytes();
    return wavSamples(bytes);
  } on Object {
    return null;
  } finally {
    try {
      await file.delete();
    } on FileSystemException {
      // Left for the system to clear.
    }
  }
}
