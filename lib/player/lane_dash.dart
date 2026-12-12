// DASH through the fast lane. The player's own DASH reader opens a new connection for every
// segment, never reads ahead, plays only one part of a stream made of several (Periods), and
// reads a stream kept as one file per track as one huge segment. So the lane turns a DASH list
// into HLS lists of the same segments (the same fragmented MP4 bytes, from the same host) and
// the stream is then carried exactly as an HLS one (lane_hls.dart): one picture and one sound
// offered, segments fetched several at once and well ahead, failed ones tried again.
//
// A live DASH stream, or a protected one, isn't turned: it plays directly, as before.
part of 'fast_lane.dart';

// One track of one Period: its picture size, kinds of streams and language, its start piece and
// its segments, each with how long it plays. A track kept as one file finds its segments from
// its index ([index]), read only when the track is wanted. One kept as one file with no index
// ([whole]) would be a single segment the size of the film, which the lane would have to hold in
// memory all at once (1-3 GB): it isn't carried (see _dashToHls).
class _DashTrack {
  _DashTrack({
    required this.kind,
    required this.bandwidth,
    this.width,
    this.height,
    this.codecs,
    this.language = 'und',
    this.start,
    required this.segs,
    this.index,
  }) : whole = index == null && segs.length == 1 && segs.first.length == null;

  final String kind; // video, audio
  final int bandwidth;
  final int? width, height;
  final String? codecs;
  final String language;
  final _Seg? start;
  final List<_Seg> segs;
  final Future<List<_Seg>> Function()? index;
  final bool whole;

  Future<List<_Seg>>? _found;
  // Its index is read once; one that didn't come (a host busy a moment) is read again the next
  // time the track is wanted, rather than the track having none for the rest of the film.
  Future<List<_Seg>> segments() {
    if (index == null) return Future.value(segs);
    final found = _found ??= index!();
    unawaited(
      found.then<void>(
        (_) {},
        onError: (Object _) {
          if (identical(_found, found)) _found = null;
        },
      ),
    );
    return found;
  }
}

// Seconds from an ISO 8601 length ("PT1H2M3.5S", "P0Y0M0DT1H2M3S"); null for none. Years and
// months (nearly always 0 in a film's list) count as 365 and 30 days.
double? _isoSeconds(String? iso) {
  if (iso == null) return null;
  const n = r'(\d+(?:\.\d+)?)';
  final m = RegExp(
    '^P(?:${n}Y)?(?:${n}M)?(?:${n}W)?(?:${n}D)?(?:T(?:${n}H)?(?:${n}M)?(?:${n}S)?)?\$',
  ).firstMatch(iso.trim());
  if (m == null) return null;
  double at(int i) => double.tryParse(m[i] ?? '') ?? 0;
  return (at(1) * 365 + at(2) * 30 + at(3) * 7 + at(4)) * 86400 + at(5) * 3600 + at(6) * 60 + at(7);
}

// Development only: [_isoSeconds].
double? isoSecondsOf(String? iso) => _isoSeconds(iso);

// The segments a sidx box lists, as byte ranges of the file with how long each plays. [at] is
// where [b] starts in the file. Null when there's no sidx, or it points to further sidx boxes.
List<(int, int, double)>? sidxSegments(Uint8List b, int at) {
  final d = ByteData.sublistView(b);
  var box = 0;
  while (box + 8 <= b.length && String.fromCharCodes(b, box + 4, box + 8) != 'sidx') {
    final size = d.getUint32(box);
    if (size < 8) return null;
    box += size;
  }
  if (box + 32 > b.length) return null;
  final size = d.getUint32(box);
  final version = b[box + 8];
  var p = box + 16;
  final scale = d.getUint32(p);
  p += 4;
  final int first;
  if (version == 0) {
    first = d.getUint32(p + 4);
    p += 8;
  } else {
    if (p + 16 > b.length) return null;
    first = d.getUint64(p + 8);
    p += 16;
  }
  final count = d.getUint16(p + 2);
  p += 4;
  if (scale == 0 || p + count * 12 > b.length) return null;
  var offset = at + box + size + first;
  final out = <(int, int, double)>[];
  for (var i = 0; i < count; i++, p += 12) {
    final reference = d.getUint32(p);
    if (reference >> 31 == 1) return null;
    final length = reference & 0x7fffffff;
    out.add((offset, offset + length - 1, d.getUint32(p + 4) / scale));
    offset += length;
  }
  return out;
}

// [template] with its $...$ names filled in.
String _dashFill(String template, XmlElement rep, {int? number, int? time}) => template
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

// An address from [from] with an element's BaseURL, if it has one.
Uri _dashBase(Uri from, XmlElement e) {
  final b = e.findElements('BaseURL').firstOrNull?.innerText.trim();
  return b == null || b.isEmpty ? from : from.resolve(b);
}

// A DASH list as HLS: the main list's text, and each track's list by its address (made up, as
// it's never asked of a host), made when it's wanted. [bytes] fetches part of a file, for a
// track indexed by a sidx box: only the tracks played are looked up, so a stream offering many
// pictures as one file each costs one request each for the picture and sound played, all at
// once. Null for what the lane can't carry: a live or protected stream, a list that doesn't
// read, or one whose pictures or sounds are all kept as one file with no index.
Future<({String main, Map<Uri, Future<String?> Function()> lists})?> _dashToHls(
  String text,
  Uri at,
  Future<Uint8List?> Function(Uri u, int from, int to) bytes,
) async {
  final XmlElement root;
  try {
    root = XmlDocument.parse(text).rootElement;
  } on Object {
    return null;
  }
  if (root.name.local != 'MPD' || root.getAttribute('type') == 'dynamic') return null;
  if (root.findAllElements('ContentProtection').isNotEmpty) return null;
  final whole = _isoSeconds(root.getAttribute('mediaPresentationDuration'));
  final base = _dashBase(at, root);
  final periods = root.findElements('Period').toList();
  if (periods.isEmpty) return null;
  // Each Period's start and length.
  final starts = <double>[];
  for (final (i, p) in periods.indexed) {
    starts.add(
      _isoSeconds(p.getAttribute('start')) ??
          (i == 0
              ? 0
              : starts[i - 1] + (_isoSeconds(periods[i - 1].getAttribute('duration')) ?? 0)),
    );
  }
  final tracks = <List<_DashTrack>>[];
  for (final (i, period) in periods.indexed) {
    final length =
        _isoSeconds(period.getAttribute('duration')) ??
        (i + 1 < periods.length
            ? (_isoSeconds(periods[i + 1].getAttribute('start')) ?? 0) - starts[i]
            : (whole ?? 0) - starts[i]);
    final made = <_DashTrack>[];
    final periodBase = _dashBase(base, period);
    for (final set in period.findElements('AdaptationSet')) {
      for (final rep in set.findElements('Representation')) {
        final track = _dashTrack(
          period,
          set,
          rep,
          _dashBase(_dashBase(periodBase, set), rep),
          length,
          bytes,
        );
        if (track == null) continue;
        made.add(track);
      }
    }
    // A track kept as one file with no index is left out when the Period has others of its
    // kind; when it has none, the stream plays directly, as the player reads such a file well
    // enough itself.
    for (final kind in ['video', 'audio']) {
      final all = made.where((t) => t.kind == kind);
      if (all.isNotEmpty && all.every((t) => t.whole)) return null;
    }
    made.removeWhere((t) => t.whole);
    tracks.add(made);
  }
  final first = tracks.first;
  // The pictures, softest first, each followed through every Period by the one in the same
  // place among that Period's pictures.
  List<_DashTrack> sorted(List<_DashTrack> t, String kind) =>
      t.where((x) => x.kind == kind).toList()..sort((a, b) => a.bandwidth - b.bandwidth);
  final pictures = [
    for (var j = 0; j < sorted(first, 'video').length; j++)
      [
        for (final t in tracks)
          if (sorted(t, 'video') case final v when v.isNotEmpty) v[min(j, v.length - 1)],
      ],
  ];
  // The sound tracks, one a language, the best of each.
  final languages = <String>[];
  for (final t in first.where((x) => x.kind == 'audio')) {
    if (!languages.contains(t.language)) languages.add(t.language);
  }
  final sounds = [
    for (final language in languages)
      [
        for (final t in tracks)
          if (sorted(t, 'audio') case final a when a.isNotEmpty)
            (a.where((x) => x.language == language).lastOrNull ?? a.last),
      ],
  ];
  if (pictures.isEmpty && sounds.isEmpty) return null;
  final lists = <Uri, Future<String?> Function()>{};
  Uri listAt(int i) => at.replace(fragment: 'watcher-$i');
  final out = StringBuffer('#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-INDEPENDENT-SEGMENTS\n');
  for (final (i, sound) in sounds.indexed) {
    final u = listAt(lists.length);
    lists[u] = () => _dashList(sound);
    final language = sound.first.language;
    out.writeln(
      '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",LANGUAGE="$language",NAME="$language",'
      'DEFAULT=${i == 0 ? 'YES' : 'NO'},AUTOSELECT=YES,URI="$u"',
    );
  }
  final heard = sounds.isEmpty ? null : sounds.first.first.codecs;
  for (final picture in pictures.isEmpty ? [sounds.first] : pictures) {
    final u = listAt(lists.length);
    lists[u] = () => _dashList(picture);
    final t = picture.first;
    final codecs = [?t.codecs, if (pictures.isNotEmpty) ?heard].join(',');
    out.writeln(
      '#EXT-X-STREAM-INF:BANDWIDTH=${t.bandwidth},AVERAGE-BANDWIDTH=${t.bandwidth}'
      '${t.width != null && t.height != null ? ',RESOLUTION=${t.width}x${t.height}' : ''}'
      '${codecs.isEmpty ? '' : ',CODECS="$codecs"'}'
      '${pictures.isNotEmpty && sounds.isNotEmpty ? ',AUDIO="aud"' : ''}',
    );
    out.writeln('$u');
  }
  return (main: '$out', lists: lists);
}

// One track's HLS list: its Periods one after another, each after a break, with its own start
// piece. Null when it couldn't be made.
Future<String?> _dashList(List<_DashTrack> parts) async {
  final List<List<_Seg>> segs;
  try {
    segs = await Future.wait([for (final t in parts) t.segments()]);
  } on Object {
    return null;
  }
  final longest = segs.expand((s) => s).map((s) => s.seconds).fold(1.0, max);
  final out = StringBuffer(
    '#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:${longest.ceil()}\n'
    '#EXT-X-MEDIA-SEQUENCE:0\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXT-X-INDEPENDENT-SEGMENTS\n',
  );
  for (final (i, t) in parts.indexed) {
    if (i > 0) out.writeln('#EXT-X-DISCONTINUITY');
    final start = t.start;
    if (start != null) {
      final range = start.from == null ? '' : ',BYTERANGE="${start.length}@${start.from}"';
      out.writeln('#EXT-X-MAP:URI="${start.uri}"$range');
    }
    for (final s in segs[i]) {
      out.writeln('#EXTINF:${s.seconds.toStringAsFixed(3)},');
      if (s.from != null && s.to != null) out.writeln('#EXT-X-BYTERANGE:${s.length}@${s.from}');
      out.writeln('${s.uri}');
    }
  }
  out.writeln('#EXT-X-ENDLIST');
  return '$out';
}

// The most segments one track may have: over 100 hours of 4-second segments. A list that
// claims more (a huge repeat count, a tiny segment length over a long film) is a broken one, and
// making each would take the lane's memory and time.
const _dashMostSegments = 100000;

// One Representation's start piece and segments, from whichever way the list gives them: a
// template (numbered or timed, with or without a timeline), a list of segments, or one file
// indexed by its sidx box (read when the track is wanted). Null for a track that's neither
// picture nor sound, or doesn't read.
_DashTrack? _dashTrack(
  XmlElement period,
  XmlElement set,
  XmlElement rep,
  Uri at,
  double length,
  Future<Uint8List?> Function(Uri u, int from, int to) bytes,
) {
  String? attr(String name) => rep.getAttribute(name) ?? set.getAttribute(name);
  final type = set.getAttribute('contentType') ?? attr('mimeType') ?? '';
  final kind = type.startsWith('video')
      ? 'video'
      : type.startsWith('audio')
      ? 'audio'
      : null;
  if (kind == null) return null;
  // Settings given at the Period, the AdaptationSet or the Representation: the nearest wins.
  XmlElement? nearest(String name) =>
      rep.findElements(name).firstOrNull ??
      set.findElements(name).firstOrNull ??
      period.findElements(name).firstOrNull;
  String? setting(String element, String name) {
    for (final e in [rep, set, period]) {
      final value = e.findElements(element).firstOrNull?.getAttribute(name);
      if (value != null) return value;
    }
    return null;
  }

  final segs = <_Seg>[];
  _Seg? start;
  Future<List<_Seg>> Function()? index;
  try {
    if (nearest('SegmentTemplate') != null) {
      int number(String name, int none) =>
          int.tryParse(setting('SegmentTemplate', name) ?? '') ?? none;
      final scale = number('timescale', 1);
      final media = setting('SegmentTemplate', 'media') ?? '';
      final init = setting('SegmentTemplate', 'initialization');
      var n = number('startNumber', 1);
      if (init != null) start = _Seg(at.resolve(_dashFill(init, rep)));
      final timeline = [rep, set, period]
          .map((e) => e.findElements('SegmentTemplate').firstOrNull)
          .whereType<XmlElement>()
          .map((t) => t.findElements('SegmentTimeline').firstOrNull)
          .whereType<XmlElement>()
          .firstOrNull;
      if (timeline != null) {
        final offset = number('presentationTimeOffset', 0);
        final entries = timeline.findElements('S').toList();
        var time = 0;
        for (final (i, s) in entries.indexed) {
          time = int.tryParse(s.getAttribute('t') ?? '') ?? time;
          final d = int.parse(s.getAttribute('d')!);
          if (d <= 0) return null;
          var repeat = int.tryParse(s.getAttribute('r') ?? '') ?? 0;
          if (repeat < 0) {
            // Repeats up to the next entry's start, or the Period's end.
            final next = i + 1 < entries.length
                ? int.tryParse(entries[i + 1].getAttribute('t') ?? '')
                : null;
            final end = next ?? offset + (length * scale).round();
            repeat = ((end - time) / d).ceil() - 1;
          }
          if (repeat >= _dashMostSegments - segs.length) return null;
          for (var j = 0; j <= repeat; j++) {
            segs.add(
              _Seg(
                at.resolve(_dashFill(media, rep, number: n++, time: time)),
                null,
                null,
                d / scale,
              ),
            );
            time += d;
          }
        }
      } else {
        final d = number('duration', 0);
        if (d <= 0 || length <= 0) return null;
        final count = (length * scale / d).ceil();
        if (count > _dashMostSegments) return null;
        for (var i = 0; i < count; i++) {
          final seconds = min(d / scale, length - i * d / scale);
          segs.add(
            _Seg(at.resolve(_dashFill(media, rep, number: n++, time: i * d)), null, null, seconds),
          );
        }
      }
    } else if (nearest('SegmentList') case final list?) {
      final scale = int.tryParse(list.getAttribute('timescale') ?? '') ?? 1;
      final d = int.tryParse(list.getAttribute('duration') ?? '');
      final init = list.findElements('Initialization').firstOrNull;
      if (init != null) {
        start = _rangeSeg(
          at.resolve(init.getAttribute('sourceURL') ?? ''),
          init.getAttribute('range'),
        );
      }
      final urls = list.findElements('SegmentURL').toList();
      if (urls.length > _dashMostSegments) return null;
      for (final s in urls) {
        final seconds = d != null ? d / scale : length / max(1, urls.length);
        final range = _rangeSeg(
          at.resolve(s.getAttribute('media') ?? ''),
          s.getAttribute('mediaRange'),
        );
        segs.add(_Seg(range.uri, range.from, range.to, seconds));
      }
    } else if (nearest('SegmentBase') case final b? when b.getAttribute('indexRange') != null) {
      // One file: its sidx box lists where each segment is.
      final [from, to] = b.getAttribute('indexRange')!.split('-').map(int.parse).toList();
      final init = b.findElements('Initialization').firstOrNull?.getAttribute('range');
      start = init == null ? _Seg(at, 0, from - 1) : _rangeSeg(at, init);
      // One that doesn't read leaves the track without a list, and the stream plays directly:
      // as one segment it would be the whole file, held in memory at once.
      index = () async {
        final got = await bytes(at, from, to);
        List<(int, int, double)>? found;
        try {
          found = got == null ? null : sidxSegments(got, from);
        } on Object {
          found = null;
        }
        if (found == null || found.isEmpty) throw const FormatException('No index');
        return [for (final (a, z, seconds) in found) _Seg(at, a, z, seconds)];
      };
    } else {
      // One whole file with no index: left out ([_DashTrack.whole]).
      segs.add(_Seg(at, null, null, length));
    }
  } on Object {
    return null;
  }
  if (segs.isEmpty && index == null) return null;
  return _DashTrack(
    kind: kind,
    bandwidth: int.tryParse(rep.getAttribute('bandwidth') ?? '') ?? 0,
    width: int.tryParse(attr('width') ?? ''),
    height: int.tryParse(attr('height') ?? ''),
    codecs: attr('codecs'),
    language: (rep.getAttribute('lang') ?? set.getAttribute('lang') ?? 'und').toLowerCase(),
    start: start,
    segs: segs,
    index: index,
  );
}

// A piece of [u], "from-to" when only those bytes are meant.
_Seg _rangeSeg(Uri u, String? range) {
  final m = RegExp(r'^(\d+)-(\d+)$').firstMatch(range?.trim() ?? '');
  if (m == null) return _Seg(u);
  return _Seg(u, int.parse(m[1]!), int.parse(m[2]!));
}
