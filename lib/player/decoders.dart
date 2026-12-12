// What this phone can decode fast enough to play smoothly. A copy beyond it plays its sound while
// the picture freezes, then races to catch up. A computer decodes everything Watcher offers, so
// there every copy passes.
import 'dart:io';

import 'package:flutter/services.dart';

import 'prefs.dart';
import 'stream_info.dart';

const _android = MethodChannel('watcher/android');

// How long a kind of copy that dropped frames is left out: a phone that was hot or busy that
// evening gets the chance again.
const _heavyFor = Duration(days: 3);

class Decoders {
  Decoders(this.hardware);

  // Per codec ("H.264", "HEVC", "AV1", "VP9"), the tallest picture its hardware decoders play at
  // film speed, and the tallest in ten-bit colour (0 when none takes it).
  final Map<String, ({int height, int tenBitHeight})> hardware;

  static Decoders? here;
  static Future<Decoders?>? _asked;

  // Asked of the phone once; null on a computer.
  static Future<Decoders?> load() => _asked ??= _load();

  static Future<Decoders?> _load() async {
    if (!Platform.isAndroid) return null;
    try {
      final found = await _android.invokeMapMethod<String, Object?>('decoders') ?? const {};
      return here = Decoders({
        for (final e in found.entries)
          if (e.value case {'height': final int height, 'tenBitHeight': final int ten})
            e.key: (height: height, tenBitHeight: ten),
      });
    } on Exception {
      return null;
    }
  }

  // What the player says it's decoding ("hevc", "h264") in the names the copies use.
  static String? codecNamed(String format) => switch (format.toLowerCase()) {
    'h264' || 'avc' || 'avc1' => 'H.264',
    'hevc' || 'h265' => 'HEVC',
    'av1' => 'AV1',
    'vp9' => 'VP9',
    _ => null,
  };

  static String _kind(String codec, bool tenBit) => tenBit ? '$codec 10' : codec;

  // Whether this phone plays the copy smoothly: its hardware decodes that codec at that size, or
  // it's small enough to decode without, and one like it hasn't dropped frames lately. A copy
  // whose name doesn't say is given the benefit of the doubt.
  bool decodes(StreamInfo i, PlayerPrefs prefs) {
    final codec = i.codec, height = i.height;
    if (height == null) return true;
    final assumed = codec ?? (height >= 2160 ? 'HEVC' : 'H.264');
    final heavy = _heavyAt(prefs, _kind(assumed, i.tenBit));
    if (heavy != null && height >= heavy) return false;
    final chip = hardware[assumed];
    final most = chip == null ? 0 : (i.tenBit ? chip.tenBitHeight : chip.height);
    if (most == 0) return height <= 1080 && !i.tenBit;
    return height <= most;
  }

  // Whether the phone's own chip decodes the copy, rather than its processor working through it
  // (which drains the battery and warms the phone). A copy whose name doesn't say passes.
  bool inHardware(StreamInfo i) {
    final codec = i.codec, height = i.height;
    if (codec == null || height == null) return true;
    return chipTakes(codec, height, i.tenBit);
  }

  // Whether the chip's own decoder takes [codec] ("HEVC") at [height], in ten-bit colour or not.
  bool chipTakes(String codec, int height, bool tenBit) {
    final chip = hardware[codec];
    if (chip == null) return false;
    return height <= (tenBit ? chip.tenBitHeight : chip.height);
  }

  static int? _heavyAt(PlayerPrefs prefs, String kind) {
    final saved = prefs.get<Map>('tooHeavy')[kind];
    if (saved is! Map) return null;
    final at = DateTime.fromMillisecondsSinceEpoch((saved['at'] as num?)?.toInt() ?? 0);
    if (DateTime.now().difference(at) > _heavyFor) return null;
    return (saved['height'] as num?)?.toInt();
  }

  // The film dropped frames: copies of this kind this tall or taller are left out for a while.
  // What's recorded is what the player was decoding, not what the copy's name claimed.
  static void tooHeavy(String codec, int height, bool tenBit, PlayerPrefs prefs) {
    final kind = _kind(codec, tenBit);
    final before = _heavyAt(prefs, kind);
    if (before != null && before <= height) return;
    final saved = {...prefs.get<Map>('tooHeavy').cast<String, Object?>()};
    prefs.set({
      'tooHeavy': {
        ...saved,
        kind: {'height': height, 'at': DateTime.now().millisecondsSinceEpoch},
      },
    });
  }

  static void forget(PlayerPrefs prefs) => prefs.set({
    'tooHeavy': <String, Object?>{},
    'softDecode': <String, Object?>{},
    'drawDirect': 0,
  });

  // --- A phone's drawing ---
  // A phone's picture is drawn through the app's graphics, which brightness and the enhancement
  // work on. On some phones that drawing can't keep up, or fails, while the chip's decoder can
  // hand its frames straight to the screen (engine.dart's direct, mpv's mediacodec_embed). That
  // once was a switch in Settings ("Direct to screen"); now it's learnt from films: a film the
  // chip was decoding that still dropped many frames, or one the chip should have decoded that
  // fell to the processor. The next player opened draws straight to the screen, as the drawing
  // can't change mid-film; kept a week, so a phone an update fixed draws as usual again.
  static const _directFor = Duration(days: 7);

  // Whether the next film on this phone draws straight to the screen.
  static bool drawDirect(PlayerPrefs prefs, {DateTime? now}) {
    final at = prefs.values['drawDirect'];
    if (at is! num || at <= 0) return false;
    final since = (now ?? DateTime.now()).difference(
      DateTime.fromMillisecondsSinceEpoch(at.toInt()),
    );
    return since < _directFor;
  }

  // The usual drawing failed this phone (see [drawDirect]).
  static void needDirect(PlayerPrefs prefs) =>
      prefs.set({'drawDirect': DateTime.now().millisecondsSinceEpoch});

  // --- A computer ---
  // A computer says nothing ahead of what its graphics decode, so it's learnt from films: the
  // decoder the player used for a codec ("HEVC 10", "AV1"), kept a month, as drivers change.
  static const _softFor = Duration(days: 30);

  // What playing showed: [hardware] false when a codec was decoded by the processor.
  static void decodedOnComputer(String codec, bool tenBit, bool hardware, PlayerPrefs prefs) {
    final kind = _kind(codec, tenBit);
    final saved = {...(prefs.values['softDecode'] as Map? ?? const {}).cast<String, Object?>()};
    final before = saved[kind];
    if (hardware) {
      if (before == null) return;
      saved.remove(kind);
    } else {
      saved[kind] = DateTime.now().millisecondsSinceEpoch;
    }
    prefs.set({'softDecode': saved});
  }

  // Whether this computer decodes a copy in its graphics chip: false only for a 4K HEVC or AV1
  // copy of a kind it was seen decoding by the processor, which plays a sharp film unevenly
  // and heats the machine. Unknown passes.
  static bool computerDecodes(StreamInfo i, PlayerPrefs prefs) {
    final codec = i.codec ?? ((i.height ?? 0) >= 2160 ? 'HEVC' : null);
    if (codec != 'HEVC' && codec != 'AV1') return true;
    if ((i.height ?? 0) < 2160) return true;
    final at = (prefs.values['softDecode'] as Map?)?[_kind(codec!, i.tenBit)];
    if (at is! num) return true;
    return DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(at.toInt())) > _softFor;
  }
}
