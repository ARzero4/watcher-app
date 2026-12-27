// What a stream offers, read from the text its add-on wrote ("1080p WEB-DL x265 HDR 5.1 Hindi
// 2.4 GB 👤 120"), so the chooser can sort and narrow the list. Add-ons write this freely, so
// anything not found is simply unknown.
import 'dart:math';

import 'sound_order.dart';
import 'streams.dart';

// How good each kind of source is, best last. A cinema recording is always the worst.
final _sources = <(String, int, RegExp)>[
  ('Cinema recording', 0, _cam),
  ('TV', 2, _tv),
  ('DVD', 2, _dvd),
  ('Web rip', 3, _webRip),
  ('Web download', 4, _webDl),
  ('Blu-ray', 5, _bluray),
  ('Remux', 6, _remux),
];
final _cam = _camWords;
// "TS" and "TC" count only in capitals: a file name ending in .ts is an ordinary video.
final _camCaps = RegExp(r'\b(TS|TC|SCR|HDTS|TSRip|HDTC)\b');
final _camWords = RegExp(
  r'\b(cam(rip)?|hd-?cam|telesync|telecine|screener|pre-?dvd)\b',
  caseSensitive: false,
);
final _tv = RegExp(r'\b(hdtv|pdtv|tvrip|dsr)\b', caseSensitive: false);
final _dvd = RegExp(r'\b(dvd(rip|scr|5|9)?|hdrip)\b', caseSensitive: false);
final _webRip = RegExp(r'\bweb-?rip\b', caseSensitive: false);
final _webDl = RegExp(r'\b(web-?dl|web)\b', caseSensitive: false);
final _bluray = RegExp(r'\b(blu-?ray|bd-?rip|br-?rip|bdrip)\b', caseSensitive: false);
final _remux = RegExp(r'\bremux\b', caseSensitive: false);

final _height = RegExp(r'\b(4320|2160|1440|1080|720|576|480|360)[pi]\b', caseSensitive: false);
final _named = RegExp(r'\b(8k|4k|uhd|fhd|qhd)\b', caseSensitive: false);
final _hdr = RegExp(r'\b(hdr(10)?\+?|hlg)\b', caseSensitive: false);
final _dv = RegExp(r'\b(dv|dovi|dolby[ ._-]?vision)\b', caseSensitive: false);
final _hevc = RegExp(r'\b(x265|h\.?265|hevc)\b', caseSensitive: false);
final _av1 = RegExp(r'\bav1\b', caseSensitive: false);
final _tenBit = RegExp(r'\b(10[ ._-]?bit|hi10p?|main10)\b', caseSensitive: false);
final _avc = RegExp(r'\b(x264|h\.?264|avc)\b', caseSensitive: false);
// "5.1", also stuck to a format name as in "DDP5.1" or "AAC2.0".
final _channels = RegExp(r'(?<![\d.])([2-7])[ .]([01])(?:ch)?(?![\d])');
final _atmos = RegExp(r'\batmos\b', caseSensitive: false);
final _size = RegExp(r'(\d+(?:[.,]\d+)?)\s?(tb|gb|gib|mb|mib)\b', caseSensitive: false);
final _seeders = RegExp(r'(?:👤|seeders?:?|seeds?:?)\s?(\d+)', caseSensitive: false);

// Languages by the names and flags add-ons use, as the player's three-letter codes.
const _languageWords = <String, String>{
  'hindi': 'hin',
  'english': 'eng',
  'tamil': 'tam',
  'telugu': 'tel',
  'malayalam': 'mal',
  'kannada': 'kan',
  'bengali': 'ben',
  'marathi': 'mar',
  'punjabi': 'pan',
  'urdu': 'urd',
  'japanese': 'jpn',
  'korean': 'kor',
  'chinese': 'zho',
  'mandarin': 'zho',
  'spanish': 'spa',
  'french': 'fra',
  'german': 'deu',
  'italian': 'ita',
  'russian': 'rus',
  'portuguese': 'por',
  'arabic': 'ara',
  'turkish': 'tur',
  'thai': 'tha',
  'indonesian': 'ind',
};
const _languageFlags = <String, String>{
  '🇮🇳': 'hin',
  '🇬🇧': 'eng',
  '🇺🇸': 'eng',
  '🇯🇵': 'jpn',
  '🇰🇷': 'kor',
  '🇨🇳': 'zho',
  '🇪🇸': 'spa',
  '🇲🇽': 'spa',
  '🇫🇷': 'fra',
  '🇩🇪': 'deu',
  '🇮🇹': 'ita',
  '🇷🇺': 'rus',
  '🇵🇹': 'por',
  '🇧🇷': 'por',
  '🇸🇦': 'ara',
  '🇹🇷': 'tur',
  '🇹🇭': 'tha',
  '🇮🇩': 'ind',
};
const languageLabels = <String, String>{
  'hin': 'Hindi',
  'eng': 'English',
  'tam': 'Tamil',
  'tel': 'Telugu',
  'mal': 'Malayalam',
  'kan': 'Kannada',
  'ben': 'Bengali',
  'mar': 'Marathi',
  'pan': 'Punjabi',
  'urd': 'Urdu',
  'guj': 'Gujarati',
  'ori': 'Odia',
  'jpn': 'Japanese',
  'kor': 'Korean',
  'zho': 'Chinese',
  'spa': 'Spanish',
  'fra': 'French',
  'deu': 'German',
  'ita': 'Italian',
  'rus': 'Russian',
  'por': 'Portuguese',
  'ara': 'Arabic',
  'tur': 'Turkish',
  'tha': 'Thai',
  'ind': 'Indonesian',
};
final _multi = RegExp(r'\b(multi|dual)[ ._-]?(audio)?\b', caseSensitive: false);

class StreamInfo {
  StreamInfo._({
    this.height,
    this.hdr = false,
    this.dolbyVision = false,
    this.source,
    this.sourceRank = 3,
    this.codec,
    this.tenBit = false,
    this.channels,
    this.atmos = false,
    this.bytes,
    this.languages = const {},
    this.multiAudio = false,
    this.seeders,
  });

  final int? height;
  final bool hdr, dolbyVision;
  final String? source;
  // 0 a cinema recording up to 6 a remux; 3 when nothing says.
  final int sourceRank;
  final String? codec;
  // Ten bits a colour, as HDR always is: a phone may decode a codec only in eight.
  final bool tenBit;
  final double? channels;
  final bool atmos;
  final int? bytes;
  final Set<String> languages;
  final bool multiAudio;
  final int? seeders;

  bool get camera => sourceRank == 0;
  // Dolby Vision with no HDR10 layer to fall back on shows green and purple in this player.
  bool get dolbyVisionOnly => dolbyVision && !hdr;

  factory StreamInfo.of(Stream s) {
    final text = [s.name, s.title, s.description, s.filename].whereType<String>().join('\n');
    int? height;
    final found = _height.firstMatch(text);
    if (found != null) {
      height = int.parse(found[1]!);
    } else {
      final named = _named.firstMatch(text)?[1]?.toLowerCase();
      height = switch (named) {
        '8k' => 4320,
        '4k' || 'uhd' => 2160,
        'qhd' => 1440,
        'fhd' => 1080,
        _ => null,
      };
    }
    String? source;
    var rank = 3;
    for (final (name, value, pattern) in _sources) {
      final hit = value == 0
          ? _camWords.hasMatch(text) || _camCaps.hasMatch(text)
          : pattern.hasMatch(text);
      if (hit) {
        source = name;
        rank = value;
        // A cinema recording counts as one whatever else the name says.
        if (value == 0) break;
      }
    }
    final codec = _av1.hasMatch(text)
        ? 'AV1'
        : _hevc.hasMatch(text)
        ? 'HEVC'
        : _avc.hasMatch(text)
        ? 'H.264'
        : null;
    final ch = _channels.firstMatch(text);
    // A size given as a number is exact; the text is read only without one.
    var bytes = s.bytes;
    if (bytes == null) {
      for (final m in _size.allMatches(text)) {
        final n = double.parse(m[1]!.replaceAll(',', '.'));
        final unit = m[2]!.toLowerCase();
        final size =
            (n *
                    switch (unit) {
                      'tb' => 1e12,
                      'gb' || 'gib' => 1e9,
                      _ => 1e6,
                    })
                .round();
        // Some add-ons give the season pack's size too; the film's own is the smaller one.
        if (bytes == null || size < bytes) bytes = size;
      }
    }
    final languages = <String>{
      for (final e in _languageWords.entries)
        if (RegExp('\\b${e.key}\\b', caseSensitive: false).hasMatch(text)) e.value,
      for (final e in _languageFlags.entries)
        if (text.contains(e.key)) e.value,
    };
    // The sound languages an HLS or DASH list names, once the tester has read it (tester.dart).
    final listed = [
      for (final l in s.raw['soundLanguages'] as List? ?? const [])
        if (l is String) l,
    ];
    languages.addAll(listed);
    return StreamInfo._(
      height: height,
      hdr: _hdr.hasMatch(text),
      dolbyVision: _dv.hasMatch(text),
      source: source,
      sourceRank: rank,
      codec: codec,
      tenBit: _tenBit.hasMatch(text) || _hdr.hasMatch(text) || _dv.hasMatch(text),
      channels: ch == null ? null : double.parse('${ch[1]}.${ch[2]}'),
      atmos: _atmos.hasMatch(text),
      bytes: bytes,
      languages: languages,
      multiAudio: _multi.hasMatch(text) || listed.length > 1,
      seeders: int.tryParse(_seeders.firstMatch(text)?[1] ?? ''),
    );
  }

  // "1080p HDR", "4K Dolby Vision", or "Unknown quality".
  String get quality {
    final picture = resolution ?? 'Unknown quality';
    return dolbyVision
        ? '$picture Dolby Vision'
        : hdr
        ? '$picture HDR'
        : picture;
  }

  // As [quality], but where the copy's name says nothing, from the picture that plays, as the
  // player measures it. Null when neither knows.
  String? playingQuality(int? width, int? height) {
    final picture = resolution ?? pictureSize(width, height);
    if (picture == null) return null;
    return dolbyVision
        ? '$picture Dolby Vision'
        : hdr
        ? '$picture HDR'
        : picture;
  }

  String? get size => bytes == null ? null : _bytes(bytes!);

  String? get resolution => switch (height) {
    null => null,
    >= 4320 => '8K',
    >= 2160 => '4K',
    _ => '${height}p',
  };

  static String _bytes(int n) =>
      n >= 1e9 ? '${(n / 1e9).toStringAsFixed(1)} GB' : '${(n / 1e6).round()} MB';
}

// "1080p" for a picture of this size. A film's width says it better than its height: a wide
// 1080p film is only about 800 high.
String? pictureSize(int? width, int? height) {
  if (width == null || height == null || width <= 0 || height <= 0) return null;
  final tall = height > width * 9 ~/ 16 ? height : width * 9 ~/ 16;
  return switch (tall) {
    >= 4000 => '8K',
    >= 2000 => '4K',
    >= 1400 => '1440p',
    >= 1000 => '1080p',
    >= 700 => '720p',
    >= 560 => '576p',
    >= 460 => '480p',
    _ => '${tall}p',
  };
}

// "Stereo" or "5.1" for a sound track. mpv names its layout ("stereo", "5.1(side)") and counts
// its channels.
String? speakersName(int? count, String? layout) {
  final name = layout?.toLowerCase() ?? '';
  if (name.startsWith('7.1') || count == 8) return '7.1';
  if (name.startsWith('5.1') || count == 6) return '5.1';
  if (name.startsWith('stereo') || count == 2) return 'Stereo';
  if (name.startsWith('mono') || count == 1) return 'Mono';
  if (count != null && count > 0) return '$count channels';
  return null;
}

// What makes two offers the same stream: the same address, the same file name, or the same
// quality at exactly the same size.
String sameStream(Stream s, StreamInfo info) {
  final file = s.filename?.trim().toLowerCase();
  if (file != null && file.isNotEmpty) return 'file:$file';
  if (info.bytes != null) return 'size:${info.quality}:${info.bytes}';
  return 'url:${s.url}';
}

// The order quality lists show: highest bitrate first. Every copy of one film runs as long, so
// the bigger file has more bits a second whatever its resolution says. Copies with no size known
// go last, sharpest first.
int byBitrate(StreamInfo a, StreamInfo b) {
  final bigger = (b.bytes ?? -1).compareTo(a.bytes ?? -1);
  return bigger != 0 ? bigger : (b.height ?? 0) - (a.height ?? 0);
}

// "8.4 Mbps", when the size and the running time are both known.
String? bitrateOf(StreamInfo i, int? minutes) {
  final bytes = i.bytes;
  if (bytes == null || minutes == null || minutes <= 0) return null;
  final mbps = bytes * 8 / (minutes * 60) / 1e6;
  return '${mbps.toStringAsFixed(mbps < 10 ? 1 : 0)} Mbps';
}

// How a copy's bitrate sits against the speed it can come at: the one place the pass marks
// live, for Auto, "Best for you" and moving off a copy that stopped loading. Roomy leaves two
// fifths of the speed spare; fine a fifth; tight a little; slow none, and it would pause.
enum Fit { roomy, fine, tight, slow }

Fit fitOf(double need, double speed) {
  if (need <= speed * 0.6) return Fit.roomy;
  if (need <= speed * 0.8) return Fit.fine;
  if (need <= speed * 0.85) return Fit.tight;
  return Fit.slow;
}

// Plays through without pausing, with room for the speed to dip.
bool playsAt(double need, double speed) => fitOf(need, speed).index <= Fit.fine.index;

// What a host has to bring, over what a copy needs, for the copy to play from it without pausing:
// hosts are uneven (pixeldrain goes from a tenth of a megabyte a second to six, R2 from half to
// eleven), so a copy whose bitrate only just fits under its host's speed stops to load.
const hostMargin = 1.3;

// How much of the measured speed a film may start on: a copy needing more than this share isn't
// started on, as hosts are uneven and the line's best isn't what a host brings (a heavy copy
// started on stuttered in 1.0.26). Auto moves up from there as the film plays.
const startShare = 0.6;

// Above this measured speed (25 Mbps, in bytes a second), copies are the heavy ones (remuxes),
// whose bitrate peaks far above their average: a half of the speed, not [startShare].
const heavyFrom = 25e6 / 8;
const heavyShare = 0.5;

// The speed a film's first copy is chosen by: [startShare] of the measured one ([heavyShare] on a
// line past [heavyFrom]), as bestFor (which keeps a fifth spare itself) is given it scaled so a
// copy fits only within that share.
// Past [heavyFrom] only the speed above it is taken at [heavyShare], so a faster line never
// gives less room than a slower one.
double startSpeed(double measured) =>
    (measured <= heavyFrom
        ? measured * startShare
        : heavyFrom * startShare + (measured - heavyFrom) * heavyShare) /
    0.8;

// Whether a copy needing [need] bytes a second plays from a host known to bring [speed]: its
// bitrate within the host's speed over [hostMargin].
bool fitsHost(double need, double speed) => speed > 0 && need * hostMargin <= speed;

// The bytes a second a copy needs, from its size and the film's running time; null when either
// isn't known.
double? needFor(StreamInfo i, int? minutes) {
  final bytes = i.bytes;
  if (bytes == null || minutes == null || minutes <= 0) return null;
  return bytes / (minutes * 60);
}

// Auto quality: the copy this connection can play without pausing. The sharpest whose bitrate
// leaves a fifth of the speed spare; when none does, the lightest. Copies with no size known
// can't be weighed and are left out. On a phone, [most] is its screen's height: copies sharper
// than that are left out too, as the screen can't show the difference, while there are others.
//
// [hostOf]: how fast a copy's host is known to bring it (bytes a second), when known. Such a copy
// comes at no more than that and the line's [speed], and fits only with its bitrate within that
// over [hostMargin] (fitsHost): a 4K film on a host that brings 2 MB/s doesn't, however fast the
// line. A copy whose host isn't known is weighed by the line's speed alone, as before.
Stream? bestFor(
  List<(Stream, StreamInfo)> copies,
  double speed,
  int minutes, {
  int? most,
  double? Function(Stream)? hostOf,
  double? Function(Stream)? measuredNeed,
  bool preferHeight = false,
}) {
  double? need((Stream, StreamInfo) c) => needFor(c.$2, minutes) ?? measuredNeed?.call(c.$1);
  bool fits((Stream, StreamInfo) c) => most == null || (c.$2.height ?? 0) <= most;
  bool plays((Stream, StreamInfo) c) {
    final host = hostOf?.call(c.$1);
    if (host == null || host <= 0) return playsAt(need(c)!, speed);
    return fitsHost(need(c)!, speed > 0 ? min(speed, host) : host);
  }

  final sized = copies.where((c) => need(c) != null).toList();
  final weighed = (sized.any(fits) ? sized.where(fits).toList() : sized)
    ..sort((a, b) {
      if (preferHeight) {
        final taller = (b.$2.height ?? 0).compareTo(a.$2.height ?? 0);
        if (taller != 0) return taller;
      }
      return need(b)!.compareTo(need(a)!);
    });
  if (weighed.isEmpty) return null;
  return weighed.where(plays).firstOrNull?.$1 ??
      (List.of(weighed)..sort((a, b) => need(a)!.compareTo(need(b)!))).first.$1;
}

// Whether Auto should leave the copy playing, and for which. Going down needs a lighter copy;
// going up needs one with at least a third more bitrate, so small gains don't interrupt the film.
Stream? autoStep(
  List<(Stream, StreamInfo)> copies,
  (Stream, StreamInfo) playing, {
  required double speed,
  required int minutes,
  required bool struggling,
  int? most,
  double? Function(Stream)? hostOf,
  double? Function(Stream)? measuredNeed,
  bool preferHeight = false,
}) {
  final now = needFor(playing.$2, minutes) ?? measuredNeed?.call(playing.$1);
  final target = bestFor(copies, speed, minutes, most: most, hostOf: hostOf,
      measuredNeed: measuredNeed, preferHeight: preferHeight && !struggling);
  if (target == null || target == playing.$1) return null;
  final info = copies.firstWhere((c) => c.$1 == target).$2;
  final next = needFor(info, minutes) ?? measuredNeed?.call(target);
  if (next == null) return null;
  if (struggling) return now == null || next < now ? target : null;
  final host = hostOf?.call(target);
  if (host == null || host <= 0) {
    if (!playsAt(next, speed)) return null;
  } else if (!fitsHost(next, speed > 0 ? min(speed, host) : host)) {
    return null;
  }
  // A copy whose size isn't known is moved up from when the one that fits is sharper.
  if (now == null) {
    final sharper = copies.firstWhere((c) => c.$1 == target).$2.height ?? 0;
    return sharper > (playing.$2.height ?? 0) ? target : null;
  }
  if (preferHeight && (info.height ?? 0) > (playing.$2.height ?? 0)) return target;
  return next >= now * 4 / 3 ? target : null;
}

// The speed Auto may look for a sharper copy on: the faster of what the film playing brings in
// and the line's own speed (net_speed.dart, raised whenever the fast lane runs flat out). Once
// what's loaded ahead is full, the film brings in only as fast as it plays, so that alone is
// the copy playing's own bitrate: no sharper copy ever fitted it, none was tested, and a film
// that started at 720p stayed there. A sharper copy is still moved to only once its own test
// shows its host brings it fast enough (startsWell), so a slow host doesn't get the film.
double climbSpeed({required double arriving, double? line}) => max(arriving, line ?? 0);

// A film playing well: the sharper copy Auto moves to now ([move]), or none. Straight to the
// sharpest one [speed] carries (autoStep), and only once [proven] says it plays (its own test
// found its host fast enough). One not proven yet isn't moved to: [testFirst] asks for the copies
// Auto could move up to to be tested, and the film stays where it is meanwhile.
(Stream? move, bool testFirst) climbTarget(
  List<(Stream, StreamInfo)> copies,
  (Stream, StreamInfo) playing, {
  required double speed,
  required int minutes,
  required bool Function(Stream) proven,
  int? most,
  double? Function(Stream)? hostOf,
  double? Function(Stream)? measuredNeed,
  bool preferHeight = false,
}) {
  final target = autoStep(
    copies,
    playing,
    speed: speed,
    minutes: minutes,
    struggling: false,
    most: most,
    hostOf: hostOf,
    measuredNeed: measuredNeed,
    preferHeight: preferHeight,
  );
  if (target == null) return (null, false);
  return proven(target) ? (target, false) : (null, true);
}

// The copies Auto could move up to from [playing]: any sharper one whose bitrate [speed] (bytes a
// second) carries without pausing ([playsAt]), sharpest first (then the larger file), so Auto goes
// straight to the best the connection carries rather than a size at a time. None past [most] (a
// phone's screen) or with a size not known. Only these are checked while a film plays.
List<Stream> upCopies(
  List<(Stream, StreamInfo)> copies,
  StreamInfo playing, {
  required double speed,
  required int minutes,
  int? most,
  double? Function(Stream)? measuredNeed,
}) {
  final now = playing.height ?? 0;
  final up =
      [
        for (final c in copies)
          if ((c.$2.height ?? 0) > now && (most == null || c.$2.height! <= most))
            if ((needFor(c.$2, minutes) ?? measuredNeed?.call(c.$1)) case final need? when playsAt(need, speed)) c,
      ]..sort((a, b) {
        final taller = b.$2.height!.compareTo(a.$2.height!);
        return taller != 0 ? taller : byBitrate(a.$2, b.$2);
      });
  return [for (final c in up) c.$1];
}

// The film has stopped loading: the copy to move to at once, from [others]. When the line has
// room for the copy playing ([line], from the speed tests), its host is what's slow, so the
// sharpest copy no sharper than it comes first, wherever it is. Otherwise the line is slow: the
// sharpest lighter copy that what actually arrived ([arriving]) can carry, or else the lightest.
// Null when there's nothing else.
Stream? rescueFrom(
  List<(Stream, StreamInfo)> others,
  StreamInfo playing, {
  required double line,
  required double arriving,
  int? minutes,
  int? most,
  Viewing viewing = const Viewing(),
}) {
  if (others.isEmpty) return null;
  final tall = playing.height ?? 1080;
  final noSharper = others.where((c) => (c.$2.height ?? tall) <= tall).toList();
  final pool = noSharper.isEmpty ? others : noSharper;
  final timed = minutes != null && minutes > 0;
  final need = playing.bytes != null && timed ? playing.bytes! / (minutes * 60) : null;
  final hostSlow =
      line > 0 && (need != null ? playsAt(need, line) : arriving > 0 && arriving < line / 4);
  if (hostSlow) {
    final sharpest = [...pool]
      ..sort((a, b) {
        final h = (b.$2.height ?? 0) - (a.$2.height ?? 0);
        return h != 0 ? h : bestScore(a.$2, viewing) - bestScore(b.$2, viewing);
      });
    return sharpest.first.$1;
  }
  final speed = arriving > 0 ? (line > 0 ? min(arriving, line) : arriving) : line / 2;
  if (timed && speed > 0) {
    final fits = bestFor(pool, speed, minutes, most: most);
    if (fits != null) return fits;
  }
  final lightest = [...pool]
    ..sort((a, b) {
      final h = (a.$2.height ?? 9999) - (b.$2.height ?? 9999);
      return h != 0 ? h : bestScore(a.$2, viewing) - bestScore(b.$2, viewing);
    });
  return lightest.first.$1;
}

// A season saved in one go keeps the quality chosen for its first episode. For each other
// episode, the copies in that same picture quality, best match first: the same release (the
// add-on's binge group), then the same add-on and languages, the same add-on, the same
// languages, then any; a size nearest the chosen one breaks ties. Empty when no copy has that
// quality: the episode is skipped rather than saved in another.
List<Stream> sameQuality(Stream chosen, List<Stream> offered) {
  final want = StreamInfo.of(chosen);
  final unknown = want.height == null;
  int tier(Stream s, StreamInfo i) {
    if (chosen.bingeGroup != null && s.bingeGroup == chosen.bingeGroup) return 0;
    final sameAddon = s.addon == chosen.addon;
    final sameLanguages =
        i.languages.length == want.languages.length && i.languages.containsAll(want.languages);
    if (sameAddon && sameLanguages) return 1;
    if (sameAddon) return 2;
    if (sameLanguages) return 3;
    return 4;
  }

  final matches = [
    for (final s in offered)
      if (StreamInfo.of(s) case final i
          when unknown
              ? s.bingeGroup != null && s.bingeGroup == chosen.bingeGroup
              : i.quality == want.quality)
        (s, i, tier(s, i)),
  ];
  int gap(StreamInfo i) =>
      want.bytes == null || i.bytes == null ? 1 << 62 : (i.bytes! - want.bytes!).abs();
  matches.sort((a, b) => a.$3 != b.$3 ? a.$3 - b.$3 : gap(a.$2).compareTo(gap(b.$2)));
  return [for (final m in matches) m.$1];
}

// What "Best for you" weighs: the screen's own resolution (its shorter side, in pixels), how
// fast streams have been arriving here (bytes a second, from earlier films), and the film's
// running time, which with a stream's size tells how fast it has to arrive. On a phone, also
// whether it can decode a copy fast enough to play it smoothly.
class Viewing {
  const Viewing({
    this.languages = const [],
    this.anime = false,
    this.screen,
    this.speed,
    this.minutes,
    this.decodes,
  });

  // The sound languages wanted, most wanted first (sound_order.dart).
  final List<String> languages;
  // An anime's copy that names no language is taken to be in Japanese, as nearly all are.
  final bool anime;
  final int? screen;
  final double? speed;
  final int? minutes;
  final bool Function(StreamInfo)? decodes;
}

// A score where lower is better, for "Best for you": a copy that would stop to buffer on this
// connection goes down, then the viewer's sound language, then a picture as sharp as this screen
// can show and no sharper, from the cleanest source. Recordings made in a cinema and copies this
// player shows in wrong colours come last. Ties keep the add-ons' own order.
//
// [host]: how fast the copy's host is known to bring it (bytes a second, best_copies.dart's
// Weighing.hostSpeed). Then the copy comes at no more than that and the line's speed, and fits
// only with its bitrate within that over [hostMargin]; [need] is what it needs when its list says
// (HLS, DASH) rather than its size. With the host not known, the line's speed alone, as before.
int bestScore(StreamInfo i, [Viewing v = const Viewing(), double? host, double? need]) {
  var score = 0;
  if (i.camera) score += 1000;
  if (i.dolbyVisionOnly) score += 500;
  // A picture that freezes while the sound goes on is worse than a softer one.
  if (v.decodes != null && !v.decodes!(i)) score += 400;
  final speed = v.speed;
  final needs = needFor(i, v.minutes) ?? need;
  if (host != null && host > 0 && needs != null) {
    final reach = speed != null && speed > 0 ? min(speed, host) : host;
    score += !fitsHost(needs, reach)
        ? 300
        : needs <= reach * 0.6
        ? 0
        : 40;
  } else if (needFor(i, v.minutes) case final n? when speed != null && speed > 0) {
    switch (fitOf(n, speed)) {
      case Fit.slow:
        score += 300;
      case Fit.fine || Fit.tight:
        score += 40;
      case Fit.roomy:
    }
  }
  if (v.languages.isNotEmpty) {
    // The first language wanted well before the rest; the next ones only above a language not
    // wanted.
    final place = placeIn(v.languages, heardIn(i, v));
    if (place != null) {
      score -= const [200, 40, 0][min(place, 2)];
    } else if (i.multiAudio) {
      score -= 120;
    } else if (i.languages.isNotEmpty) {
      score += 100;
    }
  }
  // Sharper than the screen only costs data; softer shows. On a phone (the only device that says
  // what it decodes) the extra data is also a heavier picture to decode on a small chip, so there
  // a sharper copy goes below one that matches the screen, even from a cleaner source.
  final target = (v.screen ?? 1080).clamp(720, 2160);
  final h = i.height;
  score += h == null
      ? 40
      : h > target
      ? (v.decodes != null ? 60 : 15)
      : ((target - h) / 12).round();
  score -= i.sourceRank * 8;
  // A torrent the add-on says no one is sharing won't start; one with only a couple is slow.
  final seeders = i.seeders;
  if (seeders != null) {
    if (seeders == 0) {
      score += 600;
    } else if (seeders < 3) {
      score += 60;
    }
  }
  return score;
}

// The languages a copy is heard in: what its name says, or Japanese for an anime's copy that
// says none.
Set<String> heardIn(StreamInfo i, Viewing v) =>
    i.languages.isEmpty && !i.multiAudio && v.anime ? const {'jpn'} : i.languages;

// A copy this viewer can listen to: in a language wanted, in several, or in one not said.
bool heardWell(StreamInfo i, Viewing v) =>
    v.languages.isEmpty ||
    i.languages.isEmpty ||
    i.multiAudio ||
    placeIn(v.languages, i.languages) != null;
