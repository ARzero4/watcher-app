// The player's settings, remembered on this device, as src/lib/playerPrefs.js.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'audio.dart';

const pictureDefaults = <String, Object>{
  'fit': 'contain',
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
  'subLang': '',
  'audioLang': 'hin',
  'surround': 'automatic',
  'delays': <String, double>{},
  // How fast streams arrive here, in bytes a second; 0 until a film has played.
  'netSpeed': 0.0,
};

class PlayerPrefs extends ChangeNotifier {
  PlayerPrefs(this.file) {
    try {
      values.addAll((jsonDecode(file.readAsStringSync()) as Map).cast<String, Object?>());
    } on FileSystemException {
      // Nothing saved yet.
    } on FormatException {
      // A damaged file: start again rather than refuse to play.
    }
  }

  final File file;
  final Map<String, Object?> values = {..._defaults};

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
    file.writeAsStringSync(jsonEncode(values));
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
