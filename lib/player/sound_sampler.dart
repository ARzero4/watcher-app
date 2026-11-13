// Stretches of a film's sound heard ahead of where it's played, for syncing subtitles early
// (subtitle_sync.dart): a second player with no picture and no speakers decodes each stretch as
// fast as it arrives into a sound file of its own (mpv's pcm output, one channel at 16 kHz), and
// its loudness is measured as the player's meter would. It reads the film's bytes for those
// stretches (a minute of film each), so it's only asked for, never done by itself, and never
// where data costs.
import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:media_kit/media_kit.dart';
import 'package:path_provider/path_provider.dart';

import 'subtitle_sync.dart';

const _rate = 16000;

// Hears [each] seconds of [url] from each of [starts] (seconds into the film) into [into]. Gives
// how many stretches were heard; a stretch that fails or takes over [limit] is passed over.
Future<int> sampleAhead(
  Heard into,
  String url,
  Map<String, String> headers,
  List<double> starts, {
  double each = 60,
  Duration limit = const Duration(seconds: 60),
}) async {
  final folder = await getTemporaryDirectory();
  var heard = 0;
  for (final (i, start) in starts.indexed) {
    final file = File('${folder.path}/watcher-listen-$i.wav');
    if (await _decode(url, headers, start, each, file, limit)) {
      final bytes = await file.readAsBytes();
      final readings = await Isolate.run(() {
        final samples = wavSamples(bytes);
        final h = Heard();
        if (samples != null) hearSamples(h, samples, _rate, start);
        return h;
      });
      if (readings.readings > 0) {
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

Future<bool> _decode(
  String url,
  Map<String, String> headers,
  double start,
  double each,
  File file,
  Duration limit,
) async {
  final player = Player(
    configuration: const PlayerConfiguration(title: 'Watcher listening', muted: false),
  );
  try {
    final native = player.platform;
    if (native is! NativePlayer) return false;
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
    final done = player.stream.completed.firstWhere((c) => c);
    await player.open(
      Media(
        url,
        httpHeaders: headers,
        start: Duration(milliseconds: (start * 1000).round()),
        end: Duration(milliseconds: ((start + each) * 1000).round()),
      ),
    );
    await done.timeout(limit);
    return true;
  } on Object {
    return false;
  } finally {
    await player.dispose();
  }
}
