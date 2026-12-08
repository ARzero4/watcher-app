// What to fetch to save an HLS or DASH stream: the best picture's pieces in order, and the sound's
// when it comes as its own track. Pieces joined in order make a file the player reads: MPEG-TS
// pieces join as they are, and fragmented MP4 pieces follow their start piece.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';
import 'package:xml/xml.dart';

import '../player/sound_order.dart';

class Piece {
  const Piece(this.url, {this.from, this.to, this.key, this.iv});

  final String url;
  final int? from, to; // bytes, inclusive
  final String? key;
  final Uint8List? iv;
}

class Track {
  const Track(this.pieces, this.type, {this.start, this.id = ''});

  final Piece? start; // fMP4's initialisation piece
  final List<Piece> pieces;
  final String type; // file extension
  // Which of the stream's pictures or sounds this is, as its list describes it ('' for a stream
  // with only one): the same however the host's addresses change from one asking to the next.
  final String id;

  Track named(String id) => Track(pieces, type, start: start, id: id);
}

// Whether this device decodes a picture smoothly, by its codec (in the names
// player/decoders.dart uses: "H.264", "HEVC", "AV1", "VP9"), its height, and whether it's in
// ten-bit colour. What isn't known passes.
typedef Fits = bool Function({String? codec, int? height, bool tenBit});

// The rule player/decoders.dart's Decoders.decodes follows, without what playing has shown
// lately: the hardware decodes that codec that tall, or it's small enough to decode without.
bool decodesSmoothly(
  Map<String, ({int height, int tenBitHeight})> hardware, {
  String? codec,
  int? height,
  bool tenBit = false,
}) {
  if (height == null) return true;
  final assumed = codec ?? (height >= 2160 ? 'HEVC' : 'H.264');
  final chip = hardware[assumed];
  final most = chip == null ? 0 : (tenBit ? chip.tenBitHeight : chip.height);
  if (most == 0) return height <= 1080 && !tenBit;
  return height <= most;
}

// The picture's codec and whether it's ten-bit, from a list's codecs ("avc1.640028,mp4a.40.2",
// "hvc1.2.4.L150.B0", "av01.0.08M.10"); a null codec when none of them is a picture's.
({String? codec, bool tenBit}) pictureCodec(String? codecs) {
  for (final one in (codecs ?? '').split(',')) {
    final parts = one.trim().toLowerCase().split('.');
    String at(int i) => i < parts.length ? parts[i] : '';
    switch (parts.first) {
      case 'avc1' || 'avc3':
        // High 10 is profile 110.
        final profile = at(1).length >= 2 ? int.tryParse(at(1).substring(0, 2), radix: 16) : null;
        return (codec: 'H.264', tenBit: profile == 110);
      case 'hvc1' || 'hev1':
        // Main 10 is profile 2, after any letter for its profile space.
        return (codec: 'HEVC', tenBit: at(1).replaceAll(RegExp('[a-c]'), '') == '2');
      case 'dvh1' || 'dvhe':
        // Dolby Vision on HEVC is always ten-bit or more.
        return (codec: 'HEVC', tenBit: true);
      case 'av01':
        return (codec: 'AV1', tenBit: (int.tryParse(at(3)) ?? 8) >= 10);
      case 'vp09':
        return (codec: 'VP9', tenBit: (int.tryParse(at(3)) ?? 8) >= 10);
    }
  }
  return (codec: null, tenBit: false);
}

// What a list that doesn't follow its own rules (a line missing, a number that isn't one) says,
// rather than an error that reads as the host not answering, which would be tried again.
const _unreadable = PlaylistError('This stream’s list couldn’t be read.');

T _read<T>(T Function() read) {
  try {
    return read();
  } on PlaylistError {
    rethrow;
  } on FormatException {
    throw _unreadable;
  } on Error {
    // A missing line or attribute, a number out of range.
    throw _unreadable;
  }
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

// On [client] when given (a download's kept-open connections, left open after), else on its own.
Future<Fetched> fetchText(String url, Map<String, String> headers, {HttpClient? client}) async {
  final http = client ?? (HttpClient()..userAgent = 'libmpv');
  try {
    final request = await http.getUrl(Uri.parse(url));
    headers.forEach(request.headers.set);
    final response = await request.close().timeout(const Duration(seconds: 30));
    if (response.statusCode >= 400) {
      unawaited(response.drain<void>().catchError((Object _) {}));
      throw PlaylistError('The host answered ${response.statusCode}.');
    }
    var at = Uri.parse(url);
    for (final hop in response.redirects) {
      at = at.resolveUri(hop.location);
    }
    // A client that leaves compressed answers as they came (a download's) has them undone here.
    final body = response.compressionState == HttpClientResponseCompressionState.compressed
        ? response.transform(gzip.decoder)
        : response;
    // A host that sends the headers and then goes quiet stops the plan rather than holds it.
    final String text;
    try {
      text = await body.transform(utf8.decoder).join().timeout(const Duration(seconds: 30));
    } on FormatException {
      // Not text at all.
      throw _unreadable;
    }
    return (text: text, url: at.toString());
  } finally {
    if (client == null) http.close(force: true);
  }
}

String _resolve(String base, String url) => Uri.parse(base).resolve(url.trim()).toString();

Map<String, String> _attributes(String line) => {
  for (final m in RegExp(r'([A-Z0-9-]+)=("([^"]*)"|[^,]*)').allMatches(line)) m[1]!: m[3] ?? m[2]!,
};

// --- HLS ---

// The sharpest picture [fits] says the device decodes smoothly (any, without [fits]); when it
// says none does, the lightest, which is likeliest to play.
Future<Plan> planHls(String address, Fetch fetch, {String language = '', Fits? fits}) async {
  final (:text, :url) = await fetch(address);
  if (!text.contains('#EXT-X-STREAM-INF')) return Plan(_read(() => _hlsTrack(url, text)));
  final (bestUrl, group, sound, id) = _read(() {
    final lines = const LineSplitter().convert(text);
    final pictures = <({int bandwidth, String url, String group, bool fits, String id})>[];
    for (var i = 0; i < lines.length - 1; i++) {
      if (!lines[i].startsWith('#EXT-X-STREAM-INF')) continue;
      final a = _attributes(lines[i]);
      final next = lines.skip(i + 1).firstWhere((l) => l.trim().isNotEmpty && !l.startsWith('#'));
      final (:codec, :tenBit) = pictureCodec(a['CODECS']);
      final height = int.tryParse((a['RESOLUTION'] ?? '').toLowerCase().split('x').last);
      pictures.add((
        bandwidth: int.tryParse(a['BANDWIDTH'] ?? '') ?? 0,
        url: _resolve(url, next),
        group: a['AUDIO'] ?? '',
        fits: fits == null || fits(codec: codec, height: height, tenBit: tenBit),
        id: [a['BANDWIDTH'], a['RESOLUTION'], a['CODECS']].map((v) => v ?? '').join('/'),
      ));
    }
    if (pictures.isEmpty) throw _unreadable;
    final playable = pictures.where((p) => p.fits).toList();
    final chosen = playable.isNotEmpty
        ? playable.reduce((a, b) => b.bandwidth > a.bandwidth ? b : a)
        : pictures.reduce((a, b) => b.bandwidth < a.bandwidth ? b : a);
    final sounds = [
      for (final l in lines)
        if (l.startsWith('#EXT-X-MEDIA') && l.contains('TYPE=AUDIO')) _attributes(l),
    ].where((a) => a['GROUP-ID'] == chosen.group && a['URI'] != null).toList();
    final sound =
        _inFirstLanguage(sounds, (a) => a['LANGUAGE'], language).firstOrNull ??
        sounds.where((a) => a['DEFAULT'] == 'YES').firstOrNull ??
        sounds.firstOrNull;
    return (chosen.url, chosen.group, sound, chosen.id);
  });
  final picture = await fetch(bestUrl);
  final video = _read(() => _hlsTrack(picture.url, picture.text)).named(id);
  if (sound == null) return Plan(video);
  final heard = await fetch(_resolve(url, sound['URI']!));
  final soundId = [group, sound['LANGUAGE'], sound['NAME']].map((v) => v ?? '').join('/');
  return Plan(video, _read(() => _hlsTrack(heard.url, heard.text)).named(soundId));
}

// The sound tracks in the first language of [order] ("hin,eng", most wanted first) that any of
// them is in; empty when none is.
List<T> _inFirstLanguage<T>(Iterable<T> tracks, String? Function(T) language, String order) {
  for (final wanted in order.split(',')) {
    final found = [
      for (final t in tracks)
        if (sameSound(language(t) ?? '', wanted)) t,
    ];
    if (found.isNotEmpty) return found;
  }
  return const [];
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
      final at = _resolve(url, a['URI']!);
      // A track has one start piece, given before its pieces. The same one said again (after
      // a break in the list) changes nothing; another one part way (an advert spliced in, a
      // change of format) would need its own start, and joined it makes a broken file.
      if (start != null && (start.url != at || start.from != f || start.to != t) ||
          start == null && pieces.isNotEmpty) {
        throw const PlaylistError('This stream changes format part way, so it can’t be saved.');
      }
      if (start != null) continue;
      // A key given before the start piece encrypts it too, and it's decrypted like the rest.
      // The list must say its IV; one that doesn't gets the first piece's number, as a piece's.
      start = Piece(
        at,
        from: f,
        to: t,
        key: key,
        iv: key == null ? null : iv ?? _sequenceIv(sequence),
      );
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

// The sharpest picture [fits] says the device decodes smoothly (any, without [fits]); when it
// says none does, the lightest, which is likeliest to play.
Future<Plan> planDash(String address, Fetch fetch, {String language = '', Fits? fits}) async {
  final (:text, :url) = await fetch(address);
  final XmlDocument mpd;
  try {
    mpd = XmlDocument.parse(text);
  } on XmlException {
    throw _unreadable;
  }
  return _read(() => _dashPlan(mpd, url, language, fits));
}

Plan _dashPlan(XmlDocument mpd, String url, String language, Fits? fits) {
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

  int bandwidth(XmlElement rep) => int.tryParse(rep.getAttribute('bandwidth') ?? '') ?? 0;

  // The highest bandwidth of those [fit] lets through, or the lowest when it lets none through.
  (XmlElement, XmlElement)? best(
    Iterable<XmlElement> candidates, [
    bool Function(XmlElement set, XmlElement rep)? fit,
  ]) {
    final all = [
      for (final set in candidates)
        for (final rep in set.findElements('Representation')) (set, rep),
    ];
    if (all.isEmpty) return null;
    final playable = all.where((c) => fit?.call(c.$1, c.$2) ?? true).toList();
    return playable.isNotEmpty
        ? playable.reduce((a, b) => bandwidth(b.$2) > bandwidth(a.$2) ? b : a)
        : all.reduce((a, b) => bandwidth(b.$2) < bandwidth(a.$2) ? b : a);
  }

  bool decodes(XmlElement set, XmlElement rep) {
    if (fits == null) return true;
    final (:codec, :tenBit) = pictureCodec(
      rep.getAttribute('codecs') ?? set.getAttribute('codecs'),
    );
    final height = int.tryParse(rep.getAttribute('height') ?? set.getAttribute('height') ?? '');
    return fits(codec: codec, height: height, tenBit: tenBit);
  }

  String id(XmlElement rep) => '${rep.getAttribute('id') ?? ''}/${bandwidth(rep)}';

  final video = best(sets.where((s) => kind(s) == 'video'), decodes);
  if (video == null) throw const PlaylistError('This stream has no picture to save.');
  final audioSets = sets.where((s) => kind(s) == 'audio').toList();
  final spoken = _inFirstLanguage(audioSets, (s) => s.getAttribute('lang'), language);
  final audio = best(spoken.isNotEmpty ? spoken : audioSets);
  return Plan(
    _dashTrack(base, video.$1, video.$2, length).named(id(video.$2)),
    audio == null ? null : _dashTrack(base, audio.$1, audio.$2, length).named(id(audio.$2)),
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
    // A piece, or the start, may be a byte range of the file (mediaRange, range) rather than a
    // file of its own, or of the track's one file when it names none.
    Piece piece(String? media, String? range) {
      final m = range == null ? null : RegExp(r'^\s*(\d+)\s*-\s*(\d+)\s*$').firstMatch(range);
      if (range != null && m == null) throw _unreadable;
      return Piece(
        _resolve(at, media ?? ''),
        from: m == null ? null : int.parse(m[1]!),
        to: m == null ? null : int.parse(m[2]!),
      );
    }

    final init = list.findElements('Initialization').firstOrNull;
    final initUrl = init?.getAttribute('sourceURL'), initRange = init?.getAttribute('range');
    return Track(
      [
        for (final s in list.findElements('SegmentURL'))
          piece(s.getAttribute('media'), s.getAttribute('mediaRange')),
      ],
      type,
      start: initUrl == null && initRange == null ? null : piece(initUrl, initRange),
    );
  }
  // One whole file per track.
  return Track([Piece(at)], type);
}
