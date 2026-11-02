// What a stream offers, read from the text its add-on wrote ("1080p WEB-DL x265 HDR 5.1 Hindi
// 2.4 GB 👤 120"), so the chooser can sort and narrow the list. Add-ons write this freely, so
// anything not found is simply unknown.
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
final _avc = RegExp(r'\b(x264|h\.?264|avc)\b', caseSensitive: false);
// "5.1", also stuck to a format name as in "DDP5.1" or "AAC2.0".
final _channels = RegExp(r'(?<![\d.])([2-7])[ .]([01])(?:ch)?(?![\d])');
final _atmos = RegExp(r'\batmos\b', caseSensitive: false);
final _size = RegExp(r'(\d+(?:[.,]\d+)?)\s?(tb|gb|gib|mb|mib)\b', caseSensitive: false);
final _seeders = RegExp(r'(?:👤|seeders?:?|seeds?:?)\s?(\d+)', caseSensitive: false);

// Languages by the names and flags add-ons use, as the player's three-letter codes.
const _languageWords = <String, String>{
  'hindi': 'hin', 'english': 'eng', 'tamil': 'tam', 'telugu': 'tel', 'malayalam': 'mal',
  'kannada': 'kan', 'bengali': 'ben', 'marathi': 'mar', 'punjabi': 'pan', 'urdu': 'urd',
  'japanese': 'jpn', 'korean': 'kor', 'chinese': 'zho', 'mandarin': 'zho', 'spanish': 'spa',
  'french': 'fra', 'german': 'deu', 'italian': 'ita', 'russian': 'rus', 'portuguese': 'por',
  'arabic': 'ara', 'turkish': 'tur', 'thai': 'tha', 'indonesian': 'ind',
};
const _languageFlags = <String, String>{
  '🇮🇳': 'hin', '🇬🇧': 'eng', '🇺🇸': 'eng', '🇯🇵': 'jpn', '🇰🇷': 'kor', '🇨🇳': 'zho',
  '🇪🇸': 'spa', '🇲🇽': 'spa', '🇫🇷': 'fra', '🇩🇪': 'deu', '🇮🇹': 'ita', '🇷🇺': 'rus',
  '🇵🇹': 'por', '🇧🇷': 'por', '🇸🇦': 'ara', '🇹🇷': 'tur', '🇹🇭': 'tha', '🇮🇩': 'ind',
};
const languageLabels = <String, String>{
  'hin': 'Hindi', 'eng': 'English', 'tam': 'Tamil', 'tel': 'Telugu', 'mal': 'Malayalam',
  'kan': 'Kannada', 'ben': 'Bengali', 'mar': 'Marathi', 'pan': 'Punjabi', 'urd': 'Urdu',
  'jpn': 'Japanese', 'kor': 'Korean', 'zho': 'Chinese', 'spa': 'Spanish', 'fra': 'French',
  'deu': 'German', 'ita': 'Italian', 'rus': 'Russian', 'por': 'Portuguese', 'ara': 'Arabic',
  'tur': 'Turkish', 'tha': 'Thai', 'ind': 'Indonesian',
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
    int? bytes;
    for (final m in _size.allMatches(text)) {
      final n = double.parse(m[1]!.replaceAll(',', '.'));
      final unit = m[2]!.toLowerCase();
      final size = (n *
              switch (unit) {
                'tb' => 1e12,
                'gb' || 'gib' => 1e9,
                _ => 1e6,
              })
          .round();
      // Some add-ons give the season pack's size too; the film's own is the smaller one.
      if (bytes == null || size < bytes) bytes = size;
    }
    final languages = <String>{
      for (final e in _languageWords.entries)
        if (RegExp('\\b${e.key}\\b', caseSensitive: false).hasMatch(text)) e.value,
      for (final e in _languageFlags.entries)
        if (text.contains(e.key)) e.value,
    };
    return StreamInfo._(
      height: height,
      hdr: _hdr.hasMatch(text),
      dolbyVision: _dv.hasMatch(text),
      source: source,
      sourceRank: rank,
      codec: codec,
      channels: ch == null ? null : double.parse('${ch[1]}.${ch[2]}'),
      atmos: _atmos.hasMatch(text),
      bytes: bytes,
      languages: languages,
      multiAudio: _multi.hasMatch(text),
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

  String? get size => bytes == null ? null : _bytes(bytes!);

  String? get resolution => switch (height) {
    null => null,
    >= 4320 => '8K',
    >= 2160 => '4K',
    _ => '${height}p',
  };

  // "1080p, HDR, Web download, 2.4 GB, Hindi, 5.1" — whatever is known.
  String get summary => [
    ?resolution,
    if (dolbyVision) 'Dolby Vision' else if (hdr) 'HDR',
    ?source,
    if (bytes != null) _bytes(bytes!),
    for (final l in languages) languageLabels[l] ?? l,
    if (multiAudio && languages.length < 2) 'several languages',
    if (atmos) 'Atmos' else if (channels != null && channels! > 2) '$channels',
    if (seeders != null) '$seeders seeding',
  ].join(', ');

  static String _bytes(int n) =>
      n >= 1e9 ? '${(n / 1e9).toStringAsFixed(1)} GB' : '${(n / 1e6).round()} MB';
}

// What makes two offers the same stream: the same address, the same file name, or the same
// quality at exactly the same size.
String sameStream(Stream s, StreamInfo info) {
  final file = s.filename?.trim().toLowerCase();
  if (file != null && file.isNotEmpty) return 'file:$file';
  if (info.bytes != null) return 'size:${info.quality}:${info.bytes}';
  return 'url:${s.url}';
}

// How the chooser lists streams.
enum StreamSort { best, quality, smallest, largest, addon }

const streamSortLabels = {
  StreamSort.best: 'Best for you',
  StreamSort.quality: 'Picture quality',
  StreamSort.smallest: 'Smallest file',
  StreamSort.largest: 'Largest file',
  StreamSort.addon: 'Add-on',
};

// The resolutions to narrow to: everything, or one band.
const resolutionBands = {'': 'Any', '2160': '4K', '1080': '1080p', '720': '720p', 'lower': 'Lower'};

bool inBand(StreamInfo i, String band) => switch (band) {
  '' => true,
  'lower' => i.height != null && i.height! < 720,
  _ => i.height == int.parse(band) || (band == '2160' && (i.height ?? 0) > 2160),
};

// What "Best for you" weighs: the screen's own resolution (its shorter side, in pixels), how
// fast streams have been arriving here (bytes a second, from earlier films), and the film's
// running time, which with a stream's size tells how fast it has to arrive.
class Viewing {
  const Viewing({this.language = '', this.screen, this.speed, this.minutes});

  final String language;
  final int? screen;
  final double? speed;
  final int? minutes;
}

// A score where lower is better, for "Best for you": a copy that would stop to buffer on this
// connection goes down, then the viewer's sound language, then a picture as sharp as this screen
// can show and no sharper, from the cleanest source. Recordings made in a cinema and copies this
// player shows in wrong colours come last. Ties keep the add-ons' own order.
int bestScore(StreamInfo i, [Viewing v = const Viewing()]) {
  var score = 0;
  if (i.camera) score += 1000;
  if (i.dolbyVisionOnly) score += 500;
  final speed = v.speed, minutes = v.minutes, bytes = i.bytes;
  if (speed != null && speed > 0 && minutes != null && minutes > 0 && bytes != null) {
    final needed = bytes / (minutes * 60);
    if (needed > speed * 0.85) {
      score += 300;
    } else if (needed > speed * 0.6) {
      score += 40;
    }
  }
  if (v.language.isNotEmpty) {
    if (i.languages.contains(v.language)) {
      score -= 200;
    } else if (i.multiAudio) {
      score -= 120;
    } else if (i.languages.isNotEmpty) {
      score += 100;
    }
  }
  // Sharper than the screen only costs data; softer shows.
  final target = (v.screen ?? 1080).clamp(720, 2160);
  final h = i.height;
  score += h == null
      ? 40
      : h > target
      ? 15
      : ((target - h) / 12).round();
  score -= i.sourceRank * 8;
  return score;
}

// The streams in the chosen order, after the chosen narrowing. The original list order breaks
// every tie, as add-ons put their best first.
List<Stream> sortStreams(
  List<Stream> streams, {
  StreamSort by = StreamSort.best,
  Viewing viewing = const Viewing(),
  String band = '',
  String onlyLanguage = '',
  bool hideCamera = false,
}) {
  final info = {for (final s in streams) s: StreamInfo.of(s)};
  final kept = [
    for (final (i, s) in streams.indexed)
      if (inBand(info[s]!, band) &&
          (onlyLanguage.isEmpty || info[s]!.languages.contains(onlyLanguage)) &&
          !(hideCamera && info[s]!.camera))
        (i, s),
  ];
  int compare((int, Stream) a, (int, Stream) b) {
    final x = info[a.$2]!, y = info[b.$2]!;
    final order = switch (by) {
      StreamSort.best => bestScore(x, viewing) - bestScore(y, viewing),
      StreamSort.quality =>
        (y.height ?? 0) - (x.height ?? 0) != 0
            ? (y.height ?? 0) - (x.height ?? 0)
            : y.sourceRank - x.sourceRank != 0
            ? y.sourceRank - x.sourceRank
            : (y.hdr ? 1 : 0) - (x.hdr ? 1 : 0),
      // Streams with no size known go after those with one.
      StreamSort.smallest => (x.bytes ?? 1 << 62).compareTo(y.bytes ?? 1 << 62),
      StreamSort.largest => (y.bytes ?? -1).compareTo(x.bytes ?? -1),
      StreamSort.addon => a.$2.addon.toLowerCase().compareTo(b.$2.addon.toLowerCase()),
    };
    return order != 0 ? order : a.$1 - b.$1;
  }

  return (kept..sort(compare)).map((e) => e.$2).toList();
}
