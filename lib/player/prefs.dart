// The player's settings, remembered on this device, as src/lib/playerPrefs.js.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../data/safe_write.dart';
import 'audio.dart';
import 'sound_order.dart';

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
  // The player's own volume, 0 to 2 (200%); the device's is only moved at its ends
  // (volume_boost.dart). 'volume' and 'boost' are older settings, no longer used.
  'appVolume': 1.0,
  'volume': 1.0,
  'muted': false,
  'speed': 1.0,
  'skip': 10,
  ...pictureDefaults,
  'boost': 1.0,
  'eq': [0, 0, 0, 0, 0],
  // The sound earlier (negative) or later than the picture, in seconds: for speakers or
  // headphones that lag (Bluetooth). Kept for the device, not per film.
  'audioDelay': 0.0,
  // Loud parts quieter and quiet parts louder, for watching at night.
  'nightMode': false,
  // Speech lifted over music and effects.
  'voiceBoost': false,
  'subSize': 100,
  'subColor': 'ffffff',
  'subBack': 'soft',
  'subLine': 88,
  // Subtitles show, in English until another language is chosen; the switch beside Subtitles
  // turns them off and on, keeping the language.
  'subtitles': true,
  'subLang': 'eng',
  // A second subtitle language shown under the first, smaller (learning a language, or two
  // people watching); '' for none.
  'subLang2': '',
  'audioLang': 'hin',
  // A subtitle from an add-on (or one of the viewer's own) is moved to when the film's lines are
  // spoken, once enough of the film has been heard (subtitle_sync.dart).
  'syncSubtitles': true,
  'surround': 'automatic',
  'delays': <String, double>{},
  // Per title (by its address): whether subtitles show, and the sound track chosen.
  'subtitlesFor': <String, bool>{},
  'soundsFor': <String, Map<String, String>>{},
  // On a computer: films open in fullscreen.
  'openFullscreen': false,
  // How fast streams arrive here, in bytes a second; 0 until a film has played.
  'netSpeed': 0.0,
  // On a phone: per kind of copy ("HEVC 10"), the height at which it dropped frames.
  'tooHeavy': <String, int>{},
  // Skip intro, Skip recap and Next episode, when their times are known.
  'skipButtons': true,
  // Intros and recaps skipped by themselves, with a moment to undo it.
  'autoSkip': false,
  // What the clock by the timeline shows: 'elapsed' (12:03 / 45:00), 'left' (time left at the
  // speed playing) or 'ends' (the time of day it ends). Tapped through in turn.
  'clock': 'elapsed',
  // The picture enhanced (engine.dart's enhanceFor): banding smoothed, and low-resolution and
  // anime copies sharpened as they're made larger. Uses more of the graphics chip, so off unless
  // chosen.
  'enhance': false,
  // On a phone: the chip's decoder draws straight onto the screen, for phones too weak for the
  // usual drawing. Brightness, contrast and copies the chip can't decode don't show then.
  'directToScreen': false,
  // On a phone: the film's sound carries on with the screen off or Watcher left, the picture
  // coming back on return (lib/android/background_sound.dart).
  'keepSound': false,
  // The fast lane goes on fetching while a film is paused, into its store on this device, so a
  // pause fills it. On a phone, only on Wi-Fi unless the next is on.
  'loadPaused': true,
  // On a phone's mobile data: the lane at full speed, as on Wi-Fi (more connections, reading
  // further ahead), rather than as a player reads, which uses less data on a film left early.
  'mobileFull': false,
  // Per series (by its address): the sound and subtitle language chosen while it played.
  'seriesLangs': <String, Map<String, String>>{},
};

// The settings a series remembers for itself.
const _perSeries = {'audioLang', 'subLang'};
// The most series remembered; the longest unplayed go first.
const _seriesKept = 300;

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

  // The series playing now, while its player is open; null for a film. Its own sound and
  // subtitle language come before the ones for everything else.
  String? series;
  // Whether what's playing is an anime, which is looked for in Japanese first.
  bool anime = false;

  // The sound languages copies are looked for in, in order (sound_order.dart).
  List<String> get soundLanguages => soundOrder(anime: anime);

  // The sound track chosen inside a film: the language last picked while this series played,
  // then the order copies are looked for in.
  List<String> get trackLanguages {
    final own = _ownFor('audioLang');
    return {if (own != null && own.isNotEmpty) soundCode(own), ...soundLanguages}.toList();
  }

  T get<T>(String key) {
    final own = _ownFor(key);
    return (own ?? values[key]) as T;
  }

  String? _ownFor(String key) {
    final s = series;
    if (s == null || !_perSeries.contains(key)) return null;
    return ((values['seriesLangs'] as Map)[s] as Map?)?[key] as String?;
  }

  double number(String key) => (values[key] as num).toDouble();
  List<double> get eq => (values['eq'] as List).map((n) => (n as num).toDouble()).toList();
  double delayOf(String saveAs) => ((values['delays'] as Map)[saveAs] as num? ?? 0).toDouble();
  Surround get surround => Surround.values.firstWhere(
    (s) => s.name == values['surround'],
    orElse: () => Surround.automatic,
  );

  // [soon]: a setting changed many times a second (a volume swipe, a pinch) is written a moment
  // after it settles, not at each step, which would stutter on a phone. [save] writes it now.
  void set(Map<String, Object?> patch, {bool soon = false}) {
    // A language chosen while a series plays is that series' own; the rest stay as they were.
    final s = series;
    if (s != null && patch.keys.any(_perSeries.contains)) {
      final all = {...(values['seriesLangs'] as Map).cast<String, Object?>()};
      final own = {...((all.remove(s) as Map?)?.cast<String, String>() ?? {})};
      for (final key in _perSeries) {
        if (patch[key] case final String v) own[key] = v;
      }
      // Kept last, as the most recently played.
      all[s] = own;
      while (all.length > _seriesKept) {
        all.remove(all.keys.first);
      }
      patch = {
        for (final e in patch.entries)
          if (!_perSeries.contains(e.key)) e.key: e.value,
        'seriesLangs': all,
      };
    }
    values.addAll(patch);
    for (final e in patch.entries) {
      // Set back to the default, a setting follows the default again.
      if (_defaults.containsKey(e.key) && jsonEncode(e.value) == jsonEncode(_defaults[e.key])) {
        _chosen.remove(e.key);
      } else {
        _chosen[e.key] = e.value;
      }
    }
    _later?.cancel();
    if (soon) {
      _later = Timer(const Duration(milliseconds: 400), save);
    } else {
      save();
    }
    notifyListeners();
  }

  Timer? _later;

  void save() {
    _later?.cancel();
    _later = null;
    writeSafely(file, jsonEncode(_chosen));
  }

  // A write still waiting, done now (the player closing, the app going to the background).
  void flush() {
    if (_later != null) save();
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
