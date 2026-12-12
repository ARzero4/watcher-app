// Stretches of a film's sound heard ahead of where it's played, for syncing subtitles early
// (subtitle_sync.dart): a second player with no picture and no speakers decodes each stretch as
// fast as it arrives into a sound file of its own (mpv's pcm output, one channel at 16 kHz), and
// its loudness is measured as the player's meter would. It reads the film's bytes for those
// stretches (a minute of film each), so it's only asked for, never done by itself, and never
// where data costs.
import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:media_kit/media_kit.dart';
import 'package:path_provider/path_provider.dart';

import 'subtitle_sync.dart';

const _rate = 16000;

// Hears [each] seconds of [url] from each of [starts] (seconds into the film) into [into]. Gives
// how many stretches were heard; a stretch that fails or takes over [limit] is passed over.
// [audio]: the copy's sound when it's a file of its own (a saved HLS or DASH stream). [still]:
// whether it's still wanted (the same copy playing, the player open); once it isn't, the hidden
// player stops within half a second and nothing more is added to [into].
Future<int> sampleAhead(
  Heard into,
  String url,
  Map<String, String> headers,
  List<double> starts, {
  String? audio,
  bool Function()? still,
  double each = 60,
  Duration limit = const Duration(seconds: 60),
}) async {
  final folder = await getTemporaryDirectory();
  var heard = 0;
  for (final start in starts) {
    if (still != null && !still()) break;
    final file = File('${folder.path}/${soundFileName('listen')}');
    if (await _decode(url, headers, start, each, file, limit, audio: audio, still: still)) {
      final readings = await hearFile(file, start);
      // Heard of a copy no longer playing: another may be another cut.
      if (readings != null && readings.readings > 0 && (still == null || still())) {
        into.addAll(readings);
        heard++;
      }
    }
    try {
      await file.delete();
    } on FileSystemException {
      // Left for the system to clear.
    }
  }
  return heard;
}

// A name for a sound file of its own: two players at once (the mini player and a full one) never
// write or delete each other's.
var _files = 0;
@visibleForTesting
String soundFileName(String kind) => 'watcher-$kind-$pid-${_files++}.wav';

// The loudness readings of the sound file [file] (from [start] seconds into the film); null when
// it couldn't be read, as when the decode ended without writing it.
@visibleForTesting
Future<Heard?> hearFile(File file, double start) async {
  try {
    final bytes = await file.readAsBytes();
    return await Isolate.run(() {
      final samples = wavSamples(bytes);
      final h = Heard();
      if (samples != null) hearSamples(h, samples, _rate, start);
      return h;
    });
  } on Object {
    return null;
  }
}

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
