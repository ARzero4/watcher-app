// The player's settings, remembered on this device, as src/lib/playerPrefs.js.
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../data/safe_write.dart';
import 'audio.dart';

const pictureDefaults = <String, Object>{
  'fit': 'auto',
  'aspect': '',
  'zoom': 1.0,
  'rotate': 0,
  'flipX': false,
  'flipY': false,
  'brightness': 1.0,
  'contrast': 1.0,
  'saturate': 1.0,
  'gamma': 1.0,
};

const _defaults = <String, Object>{
  'volume': 1.0,
  'muted': false,
  'speed': 1.0,
  'skip': 10,
  ...pictureDefaults,
  'boost': 1.0,
  'eq': [0, 0, 0, 0, 0],
  'subSize': 100,
  'subColor': 'ffffff',
  'subBack': 'soft',
  'subLine': 88,
  // Subtitles show, in English until another language is chosen; the switch beside Subtitles
  // turns them off and on, keeping the language.
  'subtitles': true,
  'subLang': 'eng',
  'audioLang': 'hin',
  'surround': 'automatic',
  'delays': <String, double>{},
  // How fast streams arrive here, in bytes a second; 0 until a film has played.
  'netSpeed': 0.0,
  // The player moves between copies as the connection's speed allows, until one is chosen.
  'qualityAuto': true,
  // On a phone: per kind of copy ("HEVC 10"), the height at which it dropped frames.
  'tooHeavy': <String, int>{},
  // Skip intro, Skip recap and Next episode, when their times are known.
  'skipButtons': true,
  // On a phone: the chip's decoder draws straight onto the screen, for phones too weak for the
  // usual drawing. Brightness, contrast and copies the chip can't decode don't show then.
  'directToScreen': false,
};

class PlayerPrefs extends ChangeNotifier {
  PlayerPrefs(this.file) {
    try {
      final found = (jsonDecode(file.readAsStringSync()) as Map).cast<String, Object?>();
      // Older copies saved every setting; one still at its default follows the default again.
      for (final e in found.entries) {
        if (_defaults.containsKey(e.key) && jsonEncode(e.value) == jsonEncode(_defaults[e.key])) {
          continue;
        }
        // Subtitles' old default, no language, can't be told from a choice: English now.
        if (e.key == 'subLang' && e.value == '') continue;
        _chosen[e.key] = e.value;
      }
      values.addAll(_chosen);
    } on FileSystemException {
      // Nothing saved yet.
    } on FormatException {
      // A damaged file: start again rather than refuse to play.
    } on TypeError {
      // As above.
    }
  }

  final File file;
  final Map<String, Object?> values = {..._defaults};
  // Only what was chosen is saved, so a better default later reaches everything left alone.
  final Map<String, Object?> _chosen = {};

  T get<T>(String key) => values[key] as T;
  double number(String key) => (values[key] as num).toDouble();
  List<double> get eq => (values['eq'] as List).map((n) => (n as num).toDouble()).toList();
  double delayOf(String saveAs) => ((values['delays'] as Map)[saveAs] as num? ?? 0).toDouble();
  Surround get surround => Surround.values.firstWhere(
    (s) => s.name == values['surround'],
    orElse: () => Surround.automatic,
  );

  void set(Map<String, Object?> patch) {
    values.addAll(patch);
    for (final e in patch.entries) {
      // Set back to the default, a setting follows the default again.
      if (_defaults.containsKey(e.key) && jsonEncode(e.value) == jsonEncode(_defaults[e.key])) {
        _chosen.remove(e.key);
      } else {
        _chosen[e.key] = e.value;
      }
    }
    writeSafely(file, jsonEncode(_chosen));
    notifyListeners();
  }

  void setDelay(String saveAs, double value) => set({
    'delays': {...(values['delays'] as Map), saveAs: value},
  });
}

// What mpv is told for a picture setting: 0 means unchanged, and 100 is its limit.
int level(double value) => ((value - 1) * 100).round().clamp(-100, 100);

// A forced aspect ratio squeezes the picture rather than resizing it, so it stays centred.
(double, double) pictureScale({
  required double zoom,
  required bool flipX,
  required bool flipY,
  required String aspect,
  required double width,
  required double height,
}) {
  var x = zoom * (flipX ? -1 : 1);
  var y = zoom * (flipY ? -1 : 1);
  if (aspect.isNotEmpty && width > 0 && height > 0) {
    final [a, b] = aspect.split(':').map(double.parse).toList();
    final ratio = a / b / (width / height);
    if (ratio > 1) {
      y /= ratio;
    } else {
      x *= ratio;
    }
  }
  return (x, y);
}

// The automatic fit: a picture close to the screen's shape fills it, losing a sliver at the
// edges rather than showing thin black bars; one far from it, such as a wide film on a phone,
// shows whole. `aspect` is a forced ratio, empty for the film's own.
const fillsWithin = 0.12;

String bestFit({
  required String aspect,
  required double width,
  required double height,
  required double screenWidth,
  required double screenHeight,
}) {
  if (width <= 0 || height <= 0 || screenWidth <= 0 || screenHeight <= 0) return 'contain';
  var picture = width / height;
  if (aspect.isNotEmpty) {
    final [a, b] = aspect.split(':').map(double.parse).toList();
    picture = a / b;
  }
  final screen = screenWidth / screenHeight;
  final lost = 1 - min(picture, screen) / max(picture, screen);
  return lost <= fillsWithin ? 'cover' : 'contain';
}

const bands = [(60, 'Bass'), (230, 'Low'), (910, 'Mid'), (3600, 'High'), (14000, 'Air')];
const eqPresets = {
  'Flat': [0, 0, 0, 0, 0],
  'Voices': [-3, -1, 4, 3, 0],
  'Music': [4, 1, -1, 2, 4],
  'Night': [-6, -2, 2, 2, -2],
};

String presetName(List<double> eq) =>
    eqPresets.entries
        .where((e) => listEquals(e.value.map((n) => n.toDouble()).toList(), eq))
        .firstOrNull
        ?.key ??
    'Custom';

// mpv's audio filter for the equaliser; empty when it's flat.
String equaliser(List<double> eq) {
  final used = [
    for (final (i, gain) in eq.indexed)
      if (gain != 0) 'equalizer=f=${bands[i].$1}:t=o:w=1.5:g=${gain.toStringAsFixed(0)}',
  ];
  return used.isEmpty ? '' : 'lavfi=[${used.join(',')}]';
}
