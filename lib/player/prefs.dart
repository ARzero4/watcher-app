// The player's settings, remembered on this device, as src/lib/playerPrefs.js.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../data/save_later.dart';
import '../design/tokens.dart' show onComputer, onTv;
import 'audio.dart';
import 'sound_order.dart';

const pictureDefaults = <String, Object>{'fit': 'auto', 'aspect': '', 'brightness': 1.0};

// Settings no longer offered (9 Dec's options sweep), dropped from what's saved: the picture
// turned or flipped, contrast, colour and gamma, Skip by (now 'skipBy', in Settings), the switch for syncing
// subtitles by ear (always on), the subtitles' colour (white), loading ahead while paused (the
// lane decides by the network), and the old volume and boost. The equaliser, Clearer voices and
// Night mode become one Sound style; the two intro switches one choice ([PlayerPrefs.migrate]).
const retiredPrefs = {
  'rotate',
  'flipX',
  'flipY',
  'contrast',
  'saturate',
  'gamma',
  'skip',
  'syncSubtitles',
  'subColor',
  'loadPaused',
  'volume',
  'boost',
  'eq',
  'voiceBoost',
  'nightMode',
  'skipButtons',
  'autoSkip',
  // 11 Dec's cuts: the second subtitle language.
  'subLang2',
  // 12 Dec's cuts: the picture's zoom (it stays at its own size; Shape still fills or crops),
  // Direct to screen (chosen by itself now, engine.dart), and the mini player on top of other
  // apps (the box in Watcher's corner only).
  'zoom',
  'directToScreen',
  'miniOnTop',
};

// How far a key, a double tap, the media keys or a remote skip (prefs 'skipBy', chosen in the
// app's Settings): double taps add up and held keys go further the longer they're held.
const skipChoices = {5: '5 seconds', 10: '10 seconds', 15: '15 seconds', 30: '30 seconds'};

// The sound styles (prefs 'soundStyle'), in the menu's order, with their names.
const soundStyles = {
  'normal': 'Normal',
  'voices': 'Clearer voices',
  'night': 'Night',
  'music': 'Music',
};

// What Skip intro does where an intro's or recap's times are known (prefs 'intros'): a button to
// press, skipped by itself with a moment to undo, or nothing. Shown in the app's Settings.
const introChoices = {'button': 'Show a Skip button', 'auto': 'Skip by themselves', 'off': 'Off'};

const _defaults = <String, Object>{
  // The player's own volume, 0 to 2 (200%); the device's is only moved at its ends
  // (volume_boost.dart).
  'appVolume': 1.0,
  'muted': false,
  'speed': 1.0,
  ...pictureDefaults,
  // The sound earlier (negative) or later than the picture, in seconds: for speakers or
  // headphones that lag (Bluetooth). Kept for the device, not per film.
  'audioDelay': 0.0,
  // One of [soundStyles]: as made, speech lifted over music and effects, loud parts quieter and
  // quiet parts louder for watching at night, or fuller for music.
  'soundStyle': 'normal',
  'subSize': 100,
  'subBack': 'soft',
  // The subtitles' colour, 'white' or 'yellow', and their edge where there's no background:
  // a soft 'shadow' or a hard 'outline' (which reads over snow and white walls).
  'subTint': 'white',
  'subEdge': 'shadow',
  'subLine': 88,
  // Subtitles start off with every film (watch_page.dart's restoreSubtitles); turned on, they come
  // in the language last chosen, English until another is.
  'subtitles': false,
  'subLang': 'eng',

  'audioLang': 'hin',
  // The sound language copies are looked for in first, before Hindi and English: one of
  // sound_order.dart's soundFirstChoices. Shown in the app's Settings.
  'soundFirst': 'hin',
  'surround': 'automatic',
  'delays': <String, double>{},
  // How far each press of the subtitle timing's − and + moves it, in seconds (player_menu.dart).
  'subStep': 0.1,
  // How far a skip goes, in seconds: one of [skipChoices]. Shown in the app's Settings.
  'skipBy': 10,
  // Per title (by its address): whether subtitles show, and the sound track chosen.
  'subtitlesFor': <String, bool>{},
  'soundsFor': <String, Map<String, String>>{},
  // On a computer: films open in fullscreen. Shown in the app's Settings.
  'openFullscreen': false,
  // How fast streams arrive here, in bytes a second; 0 until a film has played.
  'netSpeed': 0.0,
  // On a phone: per kind of copy ("HEVC 10"), the height at which it dropped frames.
  'tooHeavy': <String, int>{},
  // Skip intro and Skip recap, when their times are known: one of [introChoices]. Next episode
  // shows unless it's 'off'. Shown in the app's Settings.
  'intros': 'button',
  // What the clock by the timeline shows: 'elapsed' (12:03 / 45:00), 'left' (time left at the
  // speed playing) or 'ends' (the time of day it ends). Tapped through in turn.
  'clock': 'elapsed',
  // The picture enhanced (engine.dart's enhanceFor): banding smoothed, and low-resolution and
  // anime copies sharpened as they're made larger. Uses more of the graphics chip, so off unless
  // chosen.
  'enhance': false,
  // On a phone: the film's sound carries on with the screen off or Watcher left, the picture
  // coming back on return (lib/android/background_sound.dart).
  'keepSound': false,
  // On a phone's mobile data: the lane at full speed, as on Wi-Fi (more connections, reading
  // further ahead), rather than as a player reads, which uses less data on a film left early.
  'mobileFull': false,
  // Extra public trackers are opt-in because they can see the device's IP and torrent infohash.
  'morePeers': false,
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
      final saved = (jsonDecode(file.readAsStringSync()) as Map).cast<String, Object?>();
      final found = migrate(saved);
      // Older copies saved every setting; one still at its default follows the default again.
      for (final e in found.entries) {
        if (_defaults.containsKey(e.key) && jsonEncode(e.value) == jsonEncode(_defaults[e.key])) {
          continue;
        }
        // Subtitles' old default, no language, can't be told from a choice: English now.
        if (e.key == 'subLang' && e.value == '') continue;
        // A value of the wrong kind (a damaged or hand-edited file) is left at the default
        // rather than failing where it's read; a forced aspect only as a ratio that reads.
        if (_defaults.containsKey(e.key) && !_sameKind(e.value, _defaults[e.key])) continue;
        if (e.key == 'aspect' && e.value != '' && ratioOf(e.value! as String) == null) continue;
        _chosen[e.key] = e.value;
      }
      values.addAll(_chosen);
      _followSoundFirst();
      // Written again without the settings no longer offered, once.
      if (saved.keys.any(retiredPrefs.contains)) save();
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
  double delayOf(String saveAs) => ((values['delays'] as Map)[saveAs] as num? ?? 0).toDouble();

  // The speakers: chosen on a computer or TV; a phone (whose row is hidden) fits the sound to
  // itself.
  Surround get surround => phoneSpeakers
      ? Surround.automatic
      : Surround.values.firstWhere(
          (s) => s.name == values['surround'],
          orElse: () => Surround.automatic,
        );

  // Whether this is a phone or tablet (not a TV), whose Speakers row isn't offered. Tests may
  // set [phoneSpeakersFor].
  static bool? phoneSpeakersFor;
  static bool get phoneSpeakers => phoneSpeakersFor ?? (!onComputer && !onTv);

  String get soundStyle {
    final style = values['soundStyle'];
    return soundStyles.containsKey(style) ? style as String : 'normal';
  }

  void _followSoundFirst() {
    final first = values['soundFirst'];
    soundFirst = soundFirstChoices.containsKey(first) ? first! as String : 'hin';
  }

  int get skipSeconds {
    final by = (values['skipBy'] as num).toInt();
    return skipChoices.containsKey(by) ? by : 10;
  }

  String get intros {
    final choice = values['intros'];
    return introChoices.containsKey(choice) ? choice as String : 'button';
  }

  // Settings saved by an older Watcher, as they are now: the equaliser and its two switches as
  // one Sound style, the two intro switches as one choice, and those no longer offered dropped.
  // A choice already made the new way stays.
  static Map<String, Object?> migrate(Map<String, Object?> saved) {
    final out = {
      for (final e in saved.entries)
        if (!retiredPrefs.contains(e.key)) e.key: e.value,
    };
    if (!saved.containsKey('soundStyle')) {
      final eq = saved['eq'];
      final bands = eq is List && eq.every((n) => n is num)
          ? [for (final n in eq) (n as num).toDouble()]
          : null;
      String? preset;
      if (bands != null) {
        for (final e in _eqPresets.entries) {
          if (listEquals(e.value.map((n) => n.toDouble()).toList(), bands)) preset = e.key;
        }
      }
      final style = saved['nightMode'] == true
          ? 'night'
          : saved['voiceBoost'] == true
          ? 'voices'
          : preset ?? 'normal';
      if (style != 'normal') out['soundStyle'] = style;
    }
    if (!saved.containsKey('intros') &&
        (saved.containsKey('autoSkip') || saved.containsKey('skipButtons'))) {
      final intros = saved['autoSkip'] == true
          ? 'auto'
          : saved['skipButtons'] == false
          ? 'off'
          : 'button';
      if (intros != 'button') out['intros'] = intros;
    }
    return out;
  }

  // [soon]: a setting changed many times a second (a volume or brightness swipe) is written a moment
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
    if (patch.containsKey('soundFirst')) _followSoundFirst();
    for (final e in patch.entries) {
      // Set back to the default, a setting follows the default again.
      if (_defaults.containsKey(e.key) && jsonEncode(e.value) == jsonEncode(_defaults[e.key])) {
        _chosen.remove(e.key);
      } else {
        _chosen[e.key] = e.value;
      }
    }
    if (soon) {
      _saver.soon();
    } else {
      save();
    }
    notifyListeners();
  }

  // Written away from the screen's thread (save_later.dart): a choice in the menu, a subtitle
  // picked or a delay moved wrote and flushed the file on it, a stutter on a phone each time.
  late final _saver = SaveLater(
    file,
    () => Map<String, Object?>.of(_chosen),
    wait: const Duration(milliseconds: 400),
  );

  // Written now (away from the screen's thread).
  void save() {
    _saver.soon();
    unawaited(_saver.flush());
  }

  // A write still waiting, done now (the player closing, the app going to the background).
  void flush() {
    if (_saver.pending) unawaited(_saver.flush());
  }

  void setDelay(String saveAs, double value) => set({
    'delays': {...(values['delays'] as Map), saveAs: value},
  });
}

bool _sameKind(Object? value, Object? usual) => switch (usual) {
  bool() => value is bool,
  num() => value is num,
  String() => value is String,
  Map() => value is Map,
  List() => value is List,
  _ => true,
};

// A forced aspect such as "16:9" as its width over height; null for one that doesn't read.
double? ratioOf(String aspect) {
  final parts = aspect.split(':');
  if (parts.length != 2) return null;
  final a = double.tryParse(parts[0]), b = double.tryParse(parts[1]);
  if (a == null || b == null || !a.isFinite || !b.isFinite || a <= 0 || b <= 0) return null;
  return a / b;
}

// What mpv is told for a picture setting: 0 means unchanged, and 100 is its limit.
int level(double value) => ((value - 1) * 100).round().clamp(-100, 100);

// A forced aspect ratio squeezes the picture rather than resizing it, so it stays centred.
(double, double) pictureScale({
  required String aspect,
  required double width,
  required double height,
}) {
  var x = 1.0;
  var y = 1.0;
  final forced = ratioOf(aspect);
  if (forced != null && width > 0 && height > 0) {
    final ratio = forced / (width / height);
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
  final picture = ratioOf(aspect) ?? width / height;
  final screen = screenWidth / screenHeight;
  final lost = 1 - min(picture, screen) / max(picture, screen);
  return lost <= fillsWithin ? 'cover' : 'contain';
}

// Two speakers' mix of a sound layout with a centre channel, the dialogue's (mpv's names:
// "5.1", "5.1(side)", "7.1"), weighted for speech: the centre whole, the front sides at half, the
// surrounds and the low channel a little. Null for a layout without a centre, or one not known.
String? centreMix(String? layout) {
  final (left, right) = switch (layout) {
    '5.1' => (['BL'], ['BR']),
    '5.1(side)' => (['SL'], ['SR']),
    // Not '7.1(wide)': its extra pair is front-centre left and right, with no side channels.
    '7.1' => (['SL', 'BL'], ['SR', 'BR']),
    _ => (null, null),
  };
  if (left == null || right == null) return null;
  String side(String front, List<String> surrounds) =>
      '$front=0.5*$front+1.0*FC+${[for (final s in surrounds) '0.35*$s'].join('+')}+0.2*LFE';
  return 'pan=stereo|${side('FL', left)}|${side('FR', right)}';
}

// The old equaliser's presets, by their saved bands (60, 230, 910, 3600 and 14000 Hz), for
// [PlayerPrefs.migrate]: Flat became Normal, the others the style of their name.
const _eqPresets = {
  'normal': [0, 0, 0, 0, 0],
  'voices': [-3, -1, 4, 3, 0],
  'music': [4, 1, -1, 2, 4],
  'night': [-6, -2, 2, 2, -2],
};

// mpv's sound filters for a style; empty for Normal. [centre]: Clearer voices on a film whose
// sound has a centre channel (5.1, 7.1), mixed down to two speakers here: the centre, where the
// dialogue is, comes through at full weight and the rest under it (centreMix), rather than the
// usual downmix, which buries the voices under the music and effects.
List<String> soundFilters(String style, {String? centre}) => switch (style) {
  'voices' when centreMix(centre) != null => [
    'lavfi=[${centreMix(centre)},equalizer=f=120:t=o:w=1:g=-3,alimiter=limit=0.97]',
  ],
  // Clearer voices: the band speech carries lifted, rumble lowered.
  'voices' => const [
    'lavfi=[equalizer=f=2500:t=o:w=1.2:g=5,equalizer=f=1000:t=o:w=1:g=2,'
        'equalizer=f=120:t=o:w=1:g=-4]',
  ],
  // Night: loud parts pressed down, the whole lifted back, and nothing let past full.
  'night' => const [
    'lavfi=[acompressor=threshold=0.05:ratio=6:attack=10:release=300:makeup=4,'
        'alimiter=limit=0.95]',
  ],
  // Music: fuller lows and highs.
  'music' => const [
    'lavfi=[equalizer=f=60:t=o:w=1.5:g=4,equalizer=f=230:t=o:w=1.5:g=1,'
        'equalizer=f=910:t=o:w=1.5:g=-1,equalizer=f=3600:t=o:w=1.5:g=2,'
        'equalizer=f=14000:t=o:w=1.5:g=4]',
  ],
  _ => const [],
};
