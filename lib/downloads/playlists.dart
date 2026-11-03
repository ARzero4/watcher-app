// What to fetch to save an HLS or DASH stream: the best picture's pieces in order, and the sound's
// when it comes as its own track. Pieces joined in order make a file the player reads: MPEG-TS
// pieces join as they are, and fragmented MP4 pieces follow their start piece.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';
import 'package:xml/xml.dart';

class Piece {
  const Piece(this.url, {this.from, this.to, this.key, this.iv});

  final String url;
  final int? from, to; // bytes, inclusive
  final String? key;
  final Uint8List? iv;
}

class Track {
  const Track(this.pieces, this.type, {this.start});

  final Piece? start; // fMP4's initialisation piece
  final List<Piece> pieces;
  final String type; // file extension
}

class Plan {
  const Plan(this.video, [this.audio]);

  final Track video;
  final Track? audio;
}

class PlaylistError implements Exception {
  const PlaylistError(this.message);

  final String message;
}

// A list's text, and the address it came from in the end: after a redirect, the pieces it names
// are found from there, not from the address first asked.
typedef Fetched = ({String text, String url});
typedef Fetch = Future<Fetched> Function(String url);

Future<Fetched> fetchText(String url, Map<String, String> headers) async {
  final http = HttpClient()..userAgent = 'libmpv';
  try {
    final request = await http.getUrl(Uri.parse(url));
    headers.forEach(request.headers.set);
    final response = await request.close().timeout(const Duration(seconds: 30));
    if (response.statusCode >= 400) {
      throw PlaylistError('The host answered ${response.statusCode}.');
    }
    var at = Uri.parse(url);
    for (final hop in response.redirects) {
      at = at.resolveUri(hop.location);
    }
    // A host that sends the headers and then goes quiet stops the plan rather than holds it.
    final text = await response.transform(utf8.decoder).join().timeout(const Duration(seconds: 30));
    return (text: text, url: at.toString());
  } finally {
    http.close(force: true);
  }
}

String _resolve(String base, String url) => Uri.parse(base).resolve(url.trim()).toString();

Map<String, String> _attributes(String line) => {
  for (final m in RegExp(r'([A-Z0-9-]+)=("([^"]*)"|[^,]*)').allMatches(line)) m[1]!: m[3] ?? m[2]!,
};

// --- HLS ---

Future<Plan> planHls(String address, Fetch fetch, {String language = ''}) async {
  final (:text, :url) = await fetch(address);
  if (!text.contains('#EXT-X-STREAM-INF')) return Plan(_hlsTrack(url, text));
  final lines = const LineSplitter().convert(text);
  var best = -1, bestUrl = '', group = '';
  for (var i = 0; i < lines.length - 1; i++) {
    if (!lines[i].startsWith('#EXT-X-STREAM-INF')) continue;
    final a = _attributes(lines[i]);
    final bandwidth = int.tryParse(a['BANDWIDTH'] ?? '') ?? 0;
    final next = lines.skip(i + 1).firstWhere((l) => l.trim().isNotEmpty && !l.startsWith('#'));
    if (bandwidth > best) {
      best = bandwidth;
      bestUrl = _resolve(url, next);
      group = a['AUDIO'] ?? '';
    }
  }
  final sounds = [
    for (final l in lines)
      if (l.startsWith('#EXT-X-MEDIA') && l.contains('TYPE=AUDIO')) _attributes(l),
  ].where((a) => a['GROUP-ID'] == group && a['URI'] != null).toList();
  final sound =
      sounds.where((a) => _speaks(a['LANGUAGE'], language)).firstOrNull ??
      sounds.where((a) => a['DEFAULT'] == 'YES').firstOrNull ??
      sounds.firstOrNull;
  final picture = await fetch(bestUrl);
  final video = _hlsTrack(picture.url, picture.text);
  if (sound == null) return Plan(video);
  final heard = await fetch(_resolve(url, sound['URI']!));
  return Plan(video, _hlsTrack(heard.url, heard.text));
}

bool _speaks(String? language, String wanted) {
  if (language == null || wanted.isEmpty) return false;
  final l = language.toLowerCase();
  return l == wanted || l.startsWith(wanted.substring(0, 2));
}

Track _hlsTrack(String url, String text) {
  if (!text.contains('#EXT-X-ENDLIST')) {
    throw const PlaylistError('This is a live stream, which has no end to save.');
  }
  final lines = const LineSplitter().convert(text);
  var sequence = 0;
  String? key;
  Uint8List? iv;
  Piece? start;
  int? from, to;
  var next = 0; // where a byte range without an offset begins
  final pieces = <Piece>[];
  for (final raw in lines) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    if (line.startsWith('#EXT-X-MEDIA-SEQUENCE:')) {
      sequence = int.tryParse(line.split(':')[1]) ?? 0;
    } else if (line.startsWith('#EXT-X-KEY:')) {
      final a = _attributes(line);
      final method = a['METHOD'] ?? 'NONE';
      if (method == 'NONE') {
        key = null;
        iv = null;
      } else if (method == 'AES-128') {
        key = _resolve(url, a['URI'] ?? '');
        iv = a['IV'] == null ? null : _hex(a['IV']!);
      } else {
        throw const PlaylistError('This stream is protected, so it can’t be saved.');
      }
    } else if (line.startsWith('#EXT-X-MAP:')) {
      final a = _attributes(line);
      final range = a['BYTERANGE'];
      final (f, t) = range == null ? (null, null) : _range(range, 0);
      start = Piece(_resolve(url, a['URI']!), from: f, to: t);
    } else if (line.startsWith('#EXT-X-BYTERANGE:')) {
      (from, to) = _range(line.split(':')[1], next);
      next = to + 1;
    } else if (!line.startsWith('#')) {
      final number = sequence + pieces.length;
      pieces.add(
        Piece(
          _resolve(url, line),
          from: from,
          to: to,
          key: key,
          iv: key == null ? null : iv ?? _sequenceIv(number),
        ),
      );
      from = to = null;
    }
  }
  if (pieces.isEmpty) throw const PlaylistError('This stream lists nothing to save.');
  final path = Uri.parse(pieces.first.url).path.toLowerCase();
  final type = start != null || path.endsWith('.m4s') || path.endsWith('.mp4') ? 'mp4' : 'ts';
  return Track(pieces, type, start: start);
}

(int, int) _range(String text, int next) {
  final [length, ...at] = text.split('@');
  final from = at.isEmpty ? next : int.parse(at.first);
  return (from, from + int.parse(length) - 1);
}

Uint8List _hex(String text) {
  final digits = text.replaceFirst(RegExp('^0[xX]'), '').padLeft(32, '0');
  return Uint8List.fromList([
    for (var i = 0; i < 32; i += 2) int.parse(digits.substring(i, i + 2), radix: 16),
  ]);
}

Uint8List _sequenceIv(int n) {
  final iv = Uint8List(16);
  for (var i = 15; i >= 8 && n > 0; i--, n >>= 8) {
    iv[i] = n & 0xff;
  }
  return iv;
}

// AES-128 in CBC with PKCS#7 padding, as HLS uses.
Uint8List decrypt(Uint8List data, Uint8List key, Uint8List iv) {
  final cipher = PaddedBlockCipherImpl(PKCS7Padding(), CBCBlockCipher(AESEngine()))
    ..init(false, PaddedBlockCipherParameters(ParametersWithIV(KeyParameter(key), iv), null));
  return cipher.process(data);
}

// --- DASH ---

Future<Plan> planDash(String address, Fetch fetch, {String language = ''}) async {
  final (:text, :url) = await fetch(address);
  final XmlDocument mpd;
  try {
    mpd = XmlDocument.parse(text);
  } on XmlException {
    throw const PlaylistError('This stream’s list couldn’t be read.');
  }
  final root = mpd.rootElement;
  if (root.getAttribute('type') == 'dynamic') {
    throw const PlaylistError('This is a live stream, which has no end to save.');
  }
  final period = root.findElements('Period').firstOrNull;
  if (period == null) throw const PlaylistError('This stream lists nothing to save.');
  // Only the first period is saved, so its own length counts when it gives one.
  final length = _seconds(
    period.getAttribute('duration') ?? root.getAttribute('mediaPresentationDuration'),
  );
  final base = _base(_base(url, root), period);
  final sets = period.findElements('AdaptationSet').toList();
  if (sets.any((s) => s.findElements('ContentProtection').isNotEmpty)) {
    throw const PlaylistError('This stream is protected, so it can’t be saved.');
  }
  String kind(XmlElement set) {
    final rep = set.findElements('Representation').firstOrNull;
    final type =
        set.getAttribute('contentType') ??
        set.getAttribute('mimeType') ??
        rep?.getAttribute('mimeType') ??
        '';
    return type.startsWith('audio')
        ? 'audio'
        : type.startsWith('video')
        ? 'video'
        : type;
  }

  (XmlElement, XmlElement)? best(Iterable<XmlElement> candidates) {
    (XmlElement, XmlElement)? found;
    var top = -1;
    for (final set in candidates) {
      for (final rep in set.findElements('Representation')) {
        final bandwidth = int.tryParse(rep.getAttribute('bandwidth') ?? '') ?? 0;
        if (bandwidth > top) {
          top = bandwidth;
          found = (set, rep);
        }
      }
    }
    return found;
  }

  final video = best(sets.where((s) => kind(s) == 'video'));
  if (video == null) throw const PlaylistError('This stream has no picture to save.');
  final audioSets = sets.where((s) => kind(s) == 'audio').toList();
  final spoken = audioSets.where((s) => _speaks(s.getAttribute('lang'), language));
  final audio = best(spoken.isNotEmpty ? spoken : audioSets);
  return Plan(
    _dashTrack(base, video.$1, video.$2, length),
    audio == null ? null : _dashTrack(base, audio.$1, audio.$2, length),
  );
}

String _base(String from, XmlElement e) {
  final b = e.findElements('BaseURL').firstOrNull?.innerText.trim();
  return b == null || b.isEmpty ? from : _resolve(from, b);
}

double _seconds(String? iso) {
  if (iso == null) return 0;
  final m = RegExp(r'P(?:(\d+)D)?T?(?:(\d+)H)?(?:(\d+)M)?(?:([\d.]+)S)?').firstMatch(iso);
  if (m == null) return 0;
  double n(int i) => double.tryParse(m[i] ?? '') ?? 0;
  return n(1) * 86400 + n(2) * 3600 + n(3) * 60 + n(4);
}

String _fill(String template, XmlElement rep, {int? number, int? time}) => template
    .replaceAllMapped(RegExp(r'\$(RepresentationID|Number|Time|Bandwidth)(%0(\d+)d)?\$'), (m) {
      final value = switch (m[1]) {
        'RepresentationID' => rep.getAttribute('id') ?? '',
        'Bandwidth' => rep.getAttribute('bandwidth') ?? '',
        'Number' => '$number',
        _ => '$time',
      };
      return m[3] == null ? value : value.padLeft(int.parse(m[3]!), '0');
    })
    .replaceAll(r'$$', r'$');

Track _dashTrack(String base, XmlElement set, XmlElement rep, double length) {
  final at = _base(_base(base, set), rep);
  final mime = rep.getAttribute('mimeType') ?? set.getAttribute('mimeType') ?? '';
  final type = mime.contains('webm') ? 'webm' : 'mp4';
  final template =
      rep.findElements('SegmentTemplate').firstOrNull ??
      set.findElements('SegmentTemplate').firstOrNull;
  if (template != null) {
    final scale = int.tryParse(template.getAttribute('timescale') ?? '') ?? 1;
    final first = int.tryParse(template.getAttribute('startNumber') ?? '') ?? 1;
    final media = template.getAttribute('media') ?? '';
    final init = template.getAttribute('initialization');
    final pieces = <Piece>[];
    final timeline = template.findElements('SegmentTimeline').firstOrNull;
    if (timeline != null) {
      var time = 0, number = first;
      final list = timeline.findElements('S').toList();
      for (final (i, s) in list.indexed) {
        time = int.tryParse(s.getAttribute('t') ?? '') ?? time;
        final d = int.parse(s.getAttribute('d')!);
        var repeat = int.tryParse(s.getAttribute('r') ?? '') ?? 0;
        if (repeat < 0 && d > 0) {
          // -1 repeats until the next entry's start, or else until the period ends.
          final next = i + 1 < list.length
              ? int.tryParse(list[i + 1].getAttribute('t') ?? '')
              : null;
          final offset = int.tryParse(template.getAttribute('presentationTimeOffset') ?? '') ?? 0;
          final end = next ?? (length > 0 ? offset + (length * scale).round() : null);
          if (end == null) throw const PlaylistError('This stream’s length isn’t known.');
          repeat = ((end - time) / d).ceil() - 1;
        }
        for (var i = 0; i <= repeat; i++) {
          pieces.add(Piece(_resolve(at, _fill(media, rep, number: number++, time: time))));
          time += d;
        }
      }
    } else {
      final d = int.tryParse(template.getAttribute('duration') ?? '') ?? 0;
      if (d <= 0 || length <= 0) throw const PlaylistError('This stream’s length isn’t known.');
      final count = (length * scale / d).ceil();
      for (var n = first; n < first + count; n++) {
        pieces.add(Piece(_resolve(at, _fill(media, rep, number: n, time: (n - first) * d))));
      }
    }
    return Track(pieces, type, start: init == null ? null : Piece(_resolve(at, _fill(init, rep))));
  }
  final list =
      rep.findElements('SegmentList').firstOrNull ?? set.findElements('SegmentList').firstOrNull;
  if (list != null) {
    final init = list.findElements('Initialization').firstOrNull?.getAttribute('sourceURL');
    return Track(
      [
        for (final s in list.findElements('SegmentURL'))
          Piece(_resolve(at, s.getAttribute('media') ?? '')),
      ],
      type,
      start: init == null ? null : Piece(_resolve(at, init)),
    );
  }
  // One whole file per track.
  return Track([Piece(at)], type);
}
