// The one stream tester. A copy is asked for a stretch from its middle (a web file), or its list
// and a few segments from the middle of it (HLS and DASH), and timed: how long until the first
// byte, and how fast the rest came. What it found is a verdict: whether the copy is there, how fast
// it comes, what it needs to play, and the sound languages its list names. Verdicts are kept for
// ten minutes per copy and fed to each host's memory (hosts.dart), so the player, Auto, the switch
// when a film falls behind, and downloads all judge copies the same way. Torrents get theirs from
// the helper's readings as they play (torrents.dart).
//
// The tests run on a thread of their own and never hold the film up: the player only skips a copy
// already known to be dead. Each test reads a few megabytes at most, one test per host at a time,
// within what the film may spend on them.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:xml/xml.dart';

import '../downloads/playlists.dart';
import 'fast_lane.dart' show accountOf, landingKnown, noteLanding, rememberList;
import 'hosts.dart';
import 'lane_worker.dart' show Lane;
import 'probe.dart';
import 'stream_info.dart';
import 'streams.dart';
import 'torrents.dart';

// What a copy's verdict comes to: plays with room (good), only just (tight), would pause (slow),
// or isn't there (dead). Null when it can't be weighed yet.
enum Rating { good, tight, slow, dead }

class Verdict {
  const Verdict({
    required this.at,
    this.alive,
    this.parts,
    this.bytes,
    this.speed,
    this.firstByte,
    this.need,
    this.languages = const {},
    this.read = 0,
    this.answer,
    this.peers,
    this.atLeast = false,
    this.live = false,
    this.drm = false,
    this.landed,
  });

  final DateTime at;
  // Where the test's request ended up after redirects, when it was sent on: a resolver's link
  // that lands on a debrid host is that service's (fast_lane.dart's accountOf).
  final String? landed;
  // The test stopped at its byte limit within moments: the host may well be faster, so the
  // speed is only "at least this", never a reason to call the copy slow.
  final bool atLeast;
  // A live stream (its list has no end), and a protected one (its list names a key system the
  // player can't use).
  final bool live, drm;
  // False: the copy isn't there. Null when it couldn't be told (a refusal, no answer in time).
  final bool? alive;
  // The host sends parts of the file, so the player can skip ahead in it.
  final bool? parts;
  // The file's whole size, when the host said.
  final int? bytes;
  // Bytes a second, timed from the first byte, and how long that first byte took.
  final double? speed;
  final Duration? firstByte;
  // Bytes a second the copy needs to play without pausing, when its list says (HLS, DASH).
  final double? need;
  // The sound languages a list names, as the three-letter codes StreamInfo uses.
  final Set<String> languages;
  // What the test cost, in bytes.
  final int read;
  // The host's first answer, for its memory.
  final HostAnswer? answer;
  // A torrent: how many are sharing it, as the helper last counted.
  final int? peers;

  bool get dead => alive == false;

  // Against what the copy needs: from its size and the film's length, or from its list. Good
  // when it came at [hostMargin] times that (fitsHost), as hosts are uneven.
  Rating? rate([double? needed]) {
    if (dead) return Rating.dead;
    final n = needed ?? need, s = speed;
    if (n == null || s == null || n <= 0 || s <= 0) return null;
    if (fitsHost(n, s)) return Rating.good;
    // A speed that's only a floor says a copy is too slow only when it's far under what the copy
    // needs (a third of it): a share of the line is never that far under, a host that keeps each
    // address to a trickle is.
    if (atLeast) return s * _clearlyUnder < n ? Rating.slow : null;
    return fitOf(n, s) == Fit.slow ? Rating.slow : Rating.tight;
  }

  static const _clearlyUnder = 3;

  // What a first-byte check said, by the player's rules (checkStream): only a clear no is dead.
  factory Verdict.fromAnswer(HostAnswer a, {String kind = 'file', required DateTime at}) {
    final bool? alive = a.gone || (kind == 'file' && a.html)
        ? false
        : a.answered && a.status! < 400
        ? true
        : null;
    return Verdict(
      at: at,
      alive: alive,
      parts: a.answered ? a.parts : null,
      bytes: a.total,
      firstByte: a.waited,
      answer: a,
    );
  }

  // A torrent, from one of the helper's readings and what the watch made of it ([why], from
  // TorrentWatch.read). Nobody sharing or sending it is dead; too slow is slow.
  factory Verdict.fromHealth(
    TorrentHealth h, {
    required DateTime at,
    int? minutes,
    double? average,
    String? why,
  }) {
    final need = minutes == null || minutes <= 0 || h.total <= 0 ? null : h.total / (minutes * 60);
    final speed = average ?? h.speed.toDouble();
    final nobody = why != null && why.startsWith('No one');
    return Verdict(
      at: at,
      alive: nobody ? false : (h.peers > 0 ? true : null),
      bytes: h.total > 0 ? h.total : null,
      speed: speed > 0 ? speed : null,
      need: need,
      peers: h.peers,
    );
  }

  // A torrent looked at before opening (Torrents.peek): people sending, or with the whole film,
  // mean it's there; nobody at all heard of after the wait means nobody shares it. A torrent not
  // running (a kept download that's paused, say on mobile data) has no peers to count, which
  // says nothing either way.
  factory Verdict.fromPeek(TorrentHealth h, {required DateTime at}) => Verdict(
    at: at,
    alive: !h.live
        ? null
        : h.peers > 0 || h.seeders > 0
        ? true
        : (h.seen == 0 && h.connecting == 0 ? false : null),
    bytes: h.total > 0 ? h.total : null,
    peers: max(h.peers, h.seeders),
  );

  // The same, its speed only "at least this" (a test that shared the line).
  Verdict asFloor() => Verdict(
    at: at,
    alive: alive,
    parts: parts,
    bytes: bytes,
    speed: speed,
    firstByte: firstByte,
    need: need,
    languages: languages,
    read: read,
    answer: answer,
    peers: peers,
    atLeast: true,
    live: live,
    drm: drm,
    landed: landed,
  );

  // A newer, plainer reading over an older, fuller one: what the older one measured stays,
  // unless the copy has since gone.
  Verdict over(Verdict? before) {
    if (before == null || dead) return this;
    return Verdict(
      at: at,
      alive: alive ?? before.alive,
      parts: parts ?? before.parts,
      bytes: bytes ?? before.bytes,
      speed: speed ?? before.speed,
      firstByte: firstByte ?? before.firstByte,
      need: need ?? before.need,
      languages: languages.isNotEmpty ? languages : before.languages,
      read: read,
      answer: answer ?? before.answer,
      peers: peers ?? before.peers,
      atLeast: speed != null ? atLeast : before.atLeast,
      live: live || before.live,
      drm: drm || before.drm,
      landed: landed ?? before.landed,
    );
  }
}

// How fast a copy has to arrive to play: its size over the film's length, or what its list says.
double? needOf(Stream s, int? minutes, [Verdict? v]) {
  final bytes = StreamInfo.of(s).bytes;
  if (bytes != null && minutes != null && minutes > 0) return bytes / (minutes * 60);
  return v?.need;
}

// --- Reading the lists ---

// One stretch to time: a segment, or part of one file.
typedef Sample = ({String url, int? from, int? to, double? seconds});

class ManifestRead {
  const ManifestRead({
    this.variant,
    this.need,
    this.languages = const {},
    this.samples = const [],
    this.live = false,
    this.drm = false,
  });

  // HLS: the picture's own list, to read next.
  final String? variant;
  final double? need;
  final Set<String> languages;
  // At most two, from the middle.
  final List<Sample> samples;
  // A list with no end (live), and one locked to a key system (Widevine, PlayReady, FairPlay).
  final bool live, drm;
}

// An HLS key line the player can't use: only plain AES-128 with the key at an address is.
bool _lockedKey(String line) {
  if (!line.startsWith('#EXT-X-KEY') && !line.startsWith('#EXT-X-SESSION-KEY')) return false;
  final a = _attributes(line);
  final method = (a['METHOD'] ?? '').toUpperCase();
  if (method == 'NONE') return false;
  final format = (a['KEYFORMAT'] ?? 'identity').toLowerCase();
  return method.startsWith('SAMPLE-AES') || format != 'identity';
}

// Three-letter codes as StreamInfo writes them, from the two-letter and other spellings lists use.
const _codes = {
  'hi': 'hin',
  'en': 'eng',
  'ta': 'tam',
  'te': 'tel',
  'ml': 'mal',
  'kn': 'kan',
  'bn': 'ben',
  'mr': 'mar',
  'pa': 'pan',
  'ur': 'urd',
  'ja': 'jpn',
  'ko': 'kor',
  'zh': 'zho',
  'chi': 'zho',
  'es': 'spa',
  'fr': 'fra',
  'fre': 'fra',
  'de': 'deu',
  'ger': 'deu',
  'it': 'ita',
  'ru': 'rus',
  'pt': 'por',
  'ar': 'ara',
  'tr': 'tur',
  'th': 'tha',
  'id': 'ind',
};

String? languageCode(String? raw) {
  final code = raw?.trim().toLowerCase().split(RegExp('[-_]')).first ?? '';
  if (!RegExp(r'^[a-z]{2,3}$').hasMatch(code) || code == 'und' || code == 'mul') return null;
  return _codes[code] ?? code;
}

Map<String, String> _attributes(String line) => {
  for (final m in RegExp(r'([A-Z0-9-]+)=("([^"]*)"|[^,]*)').allMatches(line)) m[1]!: m[3] ?? m[2]!,
};

String _resolve(String base, String url) => Uri.parse(base).resolve(url.trim()).toString();

// The middle one and the one after it.
List<T> _middle<T>(List<T> all) {
  if (all.isEmpty) return const [];
  final at = all.length ~/ 2;
  return all.sublist(at, min(all.length, at + 3));
}

// The picture the fast lane would start on (lane_hls.dart's _choose), from [pictures] as bits a
// second and height: the sharpest the screen ([height]) shows that takes no more than [share] of
// the connection's speed ([bits], bits a second), or with no speed known, the sharpest the screen
// shows. Null when there are none.
T? pictureFor<T>(
  List<T> pictures, {
  required int Function(T) bitsOf,
  required int? Function(T) heightOf,
  int? height,
  int? bits,
  double share = 0.7,
}) {
  if (pictures.isEmpty) return null;
  final byRate = [...pictures]..sort((a, b) => bitsOf(a) - bitsOf(b));
  var fits = [
    for (final p in byRate)
      if (height == null || heightOf(p) == null || heightOf(p)! <= height) p,
  ];
  if (fits.isEmpty) fits = [byRate.first];
  if (bits == null || bits <= 0) return fits.last;
  return fits.lastWhere((p) => bitsOf(p) <= bits * share, orElse: () => fits.first);
}

// An HLS list: a main list names the pictures on offer and the sound languages, and the picture
// the fast lane would play for this screen ([height]) and speed ([bits], bits a second) is read
// next (with neither known, the sharpest, as a player chooses); a picture's own list names its
// segments.
ManifestRead readHls(String text, String url, {int? height, int? bits}) {
  final lines = const LineSplitter().convert(text).map((l) => l.trim()).toList();
  if (lines.any(_lockedKey)) return const ManifestRead(drm: true);
  if (lines.any((l) => l.startsWith('#EXT-X-STREAM-INF'))) {
    final pictures = <({int bits, int? height, String url})>[];
    for (var i = 0; i < lines.length; i++) {
      if (!lines[i].startsWith('#EXT-X-STREAM-INF')) continue;
      final a = _attributes(lines[i]);
      final next = lines.skip(i + 1).where((l) => l.isNotEmpty && !l.startsWith('#')).firstOrNull;
      if (next == null) continue;
      pictures.add((
        bits: int.tryParse(a['AVERAGE-BANDWIDTH'] ?? a['BANDWIDTH'] ?? '') ?? 0,
        height: int.tryParse(a['RESOLUTION']?.split('x').last ?? ''),
        url: _resolve(url, next),
      ));
    }
    final chosen = pictureFor(
      pictures,
      bitsOf: (p) => p.bits,
      heightOf: (p) => p.height,
      height: height,
      bits: bits,
    );
    final best = chosen?.bits ?? 0;
    return ManifestRead(
      variant: chosen?.url,
      need: best > 0 ? best / 8 : null,
      languages: {
        for (final l in lines)
          if (l.startsWith('#EXT-X-MEDIA') && l.contains('TYPE=AUDIO'))
            ?languageCode(_attributes(l)['LANGUAGE']),
      },
    );
  }
  final samples = <Sample>[];
  double? seconds;
  int? from, to;
  var next = 0;
  for (final line in lines) {
    if (line.isEmpty) continue;
    if (line.startsWith('#EXTINF:')) {
      seconds = double.tryParse(line.substring(8).split(',').first);
    } else if (line.startsWith('#EXT-X-BYTERANGE:')) {
      final [length, ...at] = line.substring(17).split('@');
      from = at.isEmpty ? next : int.tryParse(at.first);
      final n = int.tryParse(length);
      if (from != null && n != null) {
        to = from + n - 1;
        next = to + 1;
      } else {
        from = to = null;
      }
    } else if (!line.startsWith('#')) {
      samples.add((url: _resolve(url, line), from: from, to: to, seconds: seconds));
      from = to = seconds = null;
    }
  }
  // A list that doesn't say it ends, and doesn't say it's a whole film, is still being written.
  final live =
      samples.isNotEmpty &&
      !lines.contains('#EXT-X-ENDLIST') &&
      !lines.any((l) => l.startsWith('#EXT-X-PLAYLIST-TYPE') && l.endsWith('VOD'));
  return ManifestRead(samples: _middle(samples), live: live);
}

// A DASH list: the picture the fast lane would play for this screen ([height]) and speed ([bits],
// bits a second; with neither known, the sharpest) and the best sound say what the copy needs,
// every sound set names its language, and the picture's segments are found as a download finds
// them (playlists.dart).
Future<ManifestRead> readDash(String text, String url, {int? height, int? bits}) async {
  final XmlDocument mpd;
  try {
    mpd = XmlDocument.parse(text);
  } on XmlException {
    return const ManifestRead();
  }
  // Any ContentProtection: the player has no key system, and no key for plain CENC either.
  if (mpd.descendantElements.any((e) => e.name.local == 'ContentProtection')) {
    return const ManifestRead(drm: true);
  }
  final live = mpd.rootElement.getAttribute('type') == 'dynamic';
  String kind(XmlElement set) {
    final type =
        set.getAttribute('contentType') ??
        set.getAttribute('mimeType') ??
        set.findElements('Representation').firstOrNull?.getAttribute('mimeType') ??
        '';
    return type.split('/').first;
  }

  int top(Iterable<XmlElement> sets) => sets
      .expand((s) => s.findElements('Representation'))
      .map((r) => int.tryParse(r.getAttribute('bandwidth') ?? '') ?? 0)
      .fold(0, max);
  final sets = mpd.rootElement
      .findElements('Period')
      .take(1)
      .expand((p) => p.findElements('AdaptationSet'))
      .toList();
  final audio = sets.where((s) => kind(s) == 'audio');
  // A DASH stream's picture doesn't step, so the lane starts it with more room (half the speed).
  final picture = pictureFor(
    [
      for (final r
          in sets.where((s) => kind(s) == 'video').expand((s) => s.findElements('Representation')))
        (
          bits: int.tryParse(r.getAttribute('bandwidth') ?? '') ?? 0,
          height: int.tryParse(
            r.getAttribute('height') ?? r.parentElement?.getAttribute('height') ?? '',
          ),
        ),
    ],
    bitsOf: (p) => p.bits,
    heightOf: (p) => p.height,
    height: height,
    bits: bits,
    share: 0.5,
  );
  final need = (picture?.bits ?? 0) + top(audio);
  var samples = const <Sample>[];
  try {
    final plan = await planDash(url, (_) async => (text: text, url: url));
    final pieces = plan.video.pieces;
    samples = [
      for (final p in pieces.length == 1 ? pieces : _middle(pieces))
        (url: p.url, from: p.from, to: p.to, seconds: null),
    ];
  } on Object {
    // A live or protected stream still answered; it just isn't timed.
  }
  return ManifestRead(
    need: need > 0 ? need / 8 : null,
    languages: {
      for (final s in audio)
        ?languageCode(
          s.getAttribute('lang') ??
              s.findElements('Representation').firstOrNull?.getAttribute('lang'),
        ),
    },
    samples: samples,
    live: live,
  );
}

// --- Timing ---

// What one test asks for. Sent to the tester's thread, so plain values only.
class TestOrder {
  const TestOrder(
    this.url,
    this.kind, {
    this.headers = const {},
    this.bytes,
    this.cap = Tester.perTest,
    this.window = const Duration(milliseconds: 2500),
    this.limit = const Duration(seconds: 8),
    this.height,
    this.bits,
    this.connections = 3,
  });

  final String url, kind;
  // How many connections a web file's test reads over at once: one where the host allows few (a
  // debrid account, a host that refused more), so tests side by side stay within them.
  final int connections;
  // The screen's height and the connection's speed (bits a second), when known: an HLS or DASH
  // copy is judged by the picture the fast lane would choose with them.
  final int? height, bits;
  final Map<String, String> headers;
  // The file's size, when already known: the test then reads from its middle at once.
  final int? bytes;
  // The most a test reads, all its requests together, and for how long it reads.
  final int cap;
  final Duration window;
  // How long a host has to start answering.
  final Duration limit;
}

// The first moments of a read mostly measure the connection getting going (TCP's slow start),
// so the speed is timed from this long after the first byte, when the read lasts long enough.
const _warmUp = Duration(milliseconds: 300);

class _Timed {
  int? status;
  Duration? firstByte;
  int bytes = 0;
  // From the first byte to the last read.
  Duration took = Duration.zero;
  // How much had come by the end of the warm-up, and when that was.
  int warmBytes = 0;
  Duration? warmAt;
  int? total;
  String? type;
  bool unreachable = false, timedOut = false, ranged = false, fromStart = false;
  // Stopped at the byte limit rather than the time limit.
  bool capped = false;
  // Where the first answer came from after redirects; null when it wasn't sent on.
  Uri? landed;
  // Stopped from outside (another copy was chosen) before it was done.
  bool cancelled = false;

  // Whether the read went on long enough past the warm-up to time what came after it.
  bool get warm {
    final w = warmAt;
    return w != null && took - w >= _timedLeast && bytes - warmBytes >= 64 * 1024;
  }

  // What counts towards the speed: the bytes and time after the warm-up, or all of it for a
  // read too short to leave any out.
  ({int bytes, Duration took}) get measured =>
      warm ? (bytes: bytes - warmBytes, took: took - warmAt!) : (bytes: bytes, took: took);
}

// The least stretch after the warm-up that's timed on its own.
const _timedLeast = Duration(milliseconds: 100);

// Reads [stretches] of one host at once, over a connection each, and times them together from
// the first byte to the last, stopping at [cap] bytes or after [window]. The first answer's status
// and headers are the host's answer.
Future<_Timed> _timeRead(
  List<({Uri uri, int? from, int? to})> stretches,
  Map<String, String> headers, {
  required int cap,
  required Duration window,
  required Duration limit,
  BytesBuilder? keep,
  Future<void>? cancel,
}) async {
  final http = HttpClient()
    ..connectionTimeout = limit
    ..maxConnectionsPerHost = stretches.length
    ..userAgent = 'libmpv';
  final out = _Timed();
  final asked = Stopwatch()..start();
  final clock = Stopwatch();
  final done = Completer<void>();
  void stop() {
    if (!done.isCompleted) done.complete();
  }

  unawaited(
    cancel?.then((_) {
      if (done.isCompleted) return;
      out.cancelled = true;
      stop();
    }),
  );

  Future<void> one(({Uri uri, int? from, int? to}) s) async {
    try {
      final request = await http.getUrl(s.uri).timeout(limit);
      headers.forEach(request.headers.set);
      if (s.from != null) {
        request.headers.set(HttpHeaders.rangeHeader, 'bytes=${s.from}-${s.to ?? ''}');
      }
      final response = await request.close().timeout(limit);
      if (out.status == null) {
        out.landed = _landedAt(s.uri, response);
        out.status = response.statusCode;
        out.firstByte = asked.elapsed;
        out.type = response.headers.contentType?.mimeType;
        final range = response.headers.value(HttpHeaders.contentRangeHeader) ?? '';
        out.ranged = response.statusCode == 206;
        out.fromStart = out.ranged && range.startsWith('bytes ${s.from ?? 0}-');
        final total = out.ranged
            ? int.tryParse(range.split('/').last)
            : response.contentLength >= 0
            ? response.contentLength
            : null;
        out.total = total != null && total > 0 ? total : null;
      }
      if (response.statusCode >= 300 || (response.headers.contentType?.mimeType == 'text/html')) {
        unawaited(response.drain<void>().catchError((Object _) {}));
        return;
      }
      await for (final chunk in response) {
        if (done.isCompleted) break;
        if (!clock.isRunning) clock.start();
        out.bytes += chunk.length;
        keep?.add(chunk);
        if (out.warmAt == null && clock.elapsed >= _warmUp) {
          out.warmAt = clock.elapsed;
          out.warmBytes = out.bytes;
        }
        if (out.bytes >= cap) out.capped = true;
        if (clock.elapsed >= window || out.bytes >= cap) stop();
      }
    } on TimeoutException {
      out.timedOut = out.status == null;
    } on IOException {
      out.unreachable = out.status == null;
    } on Object {
      // This stretch tells nothing; the others still count.
    }
  }

  try {
    final all = Future.wait([for (final s in stretches) one(s)]).whenComplete(stop);
    await done.future.timeout(limit + window + const Duration(seconds: 2), onTimeout: () {});
    clock.stop();
    out.took = clock.elapsed;
    unawaited(all.catchError((Object _) => <void>[]));
    return out;
  } finally {
    http.close(force: true);
  }
}

// Where a request to [asked] ended up after its redirects; null when it wasn't sent on.
Uri? _landedAt(Uri asked, HttpClientResponse response) {
  if (response.redirects.isEmpty) return null;
  var to = asked;
  for (final hop in response.redirects) {
    to = to.resolveUri(hop.location);
  }
  return to;
}

double? _speedOf(int bytes, Duration took) {
  final seconds = took.inMicroseconds / 1e6;
  // Too little to tell; a fast line brings a whole small segment in a blink, which still counts.
  if (bytes < 64 * 1024 || seconds <= 0) return null;
  return bytes / seconds;
}

// A test that reached its byte limit before it got past the warm-up measured the connection
// getting going, not its speed: what it found is a floor, never a reason to call a copy slow.
bool _floor(bool capped, bool warm) => capped && !warm;

HostAnswer _answerOf(_Timed t, {bool? fromStart}) => HostAnswer(
  status: t.status,
  total: t.total,
  fromStart: fromStart ?? t.fromStart,
  type: t.type,
  waited: t.firstByte,
  unreachable: t.unreachable,
  timedOut: t.timedOut,
);

// A copy's test, on whichever thread it's called from. Never throws.
Future<Verdict> testCopy(TestOrder o, {DateTime Function() now = DateTime.now}) async {
  try {
    return switch (o.kind) {
      'hls' || 'dash' => await _testList(o, now),
      _ => await _testFile(o, now),
    };
  } on Object {
    return Verdict(at: now());
  }
}

// A web file: from a third of the way in (the start is often kept close to hand by the host, and
// the middle is what a film plays from), over three connections, as the fast lane reads.
Future<Verdict> _testFile(TestOrder o, DateTime Function() now) async {
  final uri = Uri.parse(o.url);
  var total = o.bytes;
  HostAnswer? first;
  var spent = 0;
  if (total == null) {
    first = await askHost(uri, o.headers, limit: o.limit);
    spent += 1024;
    final told = Verdict.fromAnswer(first, at: now());
    if (told.dead || !first.answered || first.status! >= 400) {
      return Verdict(at: now(), alive: told.alive, firstByte: first.waited, answer: first);
    }
    total = first.total;
  }
  final connections = max(1, o.connections);
  final share = (o.cap / connections).ceil();
  Future<_Timed> read(int? total) {
    final from = total != null && total > o.cap * 4 ? total ~/ 3 : 0;
    return _timeRead(
      [
        for (var k = 0; k < connections; k++)
          (uri: uri, from: from + k * share, to: from + (k + 1) * share - 1),
      ],
      o.headers,
      cap: o.cap,
      window: o.window,
      limit: o.limit,
    );
  }

  var t = await read(total);
  // The size an add-on gave was more than the file's (the read began past its end): the host is
  // asked for the real one and the test made again, rather than the copy taken for broken.
  if (first == null && t.status == 416) {
    first = await askHost(uri, o.headers, limit: o.limit);
    spent += 1024;
    total = first.total;
    if (first.answered && first.status! < 400) t = await read(total);
  }
  final answer = first ?? _answerOf(t);
  final html = t.type == 'text/html';
  final bool? alive = answer.gone || html
      ? false
      : t.status != null && t.status! < 400
      ? true
      : null;
  final m = t.measured;
  return Verdict(
    at: now(),
    alive: alive,
    parts: t.status == null ? first?.parts : t.ranged,
    bytes: total ?? (t.ranged ? t.total : null),
    speed: alive == true ? _speedOf(m.bytes, m.took) : null,
    atLeast: _floor(t.capped, t.warm),
    firstByte: first?.waited ?? t.firstByte,
    read: spent + t.bytes,
    answer: answer,
    landed: t.landed?.toString(),
  );
}

// An HLS or DASH copy: its list (how long that took is the host's answer), then up to three of
// the picture's segments from the middle, read at once as the fast lane fetches them.
Future<Verdict> _testList(TestOrder o, DateTime Function() now) async {
  const listCap = 2 * 1024 * 1024;
  Future<(_Timed, String)> list(String url) async {
    final http = HttpClient()
      ..connectionTimeout = o.limit
      ..userAgent = 'libmpv';
    final t = _Timed();
    final asked = Stopwatch()..start();
    try {
      final request = await http.getUrl(Uri.parse(url)).timeout(o.limit);
      o.headers.forEach(request.headers.set);
      final response = await request.close().timeout(o.limit);
      t.landed = _landedAt(Uri.parse(url), response);
      t.status = response.statusCode;
      t.firstByte = asked.elapsed;
      t.type = response.headers.contentType?.mimeType;
      if (response.statusCode >= 400) {
        unawaited(response.drain<void>().catchError((Object _) {}));
        return (t, '');
      }
      final bytes = <int>[];
      await for (final chunk in response.timeout(o.limit)) {
        bytes.addAll(chunk);
        if (bytes.length > listCap) break;
      }
      t.bytes = bytes.length;
      return (t, utf8.decode(bytes, allowMalformed: true));
    } on TimeoutException {
      t.timedOut = t.status == null;
      return (t, '');
    } on IOException {
      t.unreachable = t.status == null;
      return (t, '');
    } finally {
      http.close(force: true);
    }
  }

  final (head, text) = await list(o.url);
  final answer = _answerOf(head);
  var spent = head.bytes;
  Verdict plain(bool? alive) =>
      Verdict(at: now(), alive: alive, firstByte: head.firstByte, read: spent, answer: answer);
  if (answer.gone) return plain(false);
  if (!answer.answered || answer.status! >= 400) return plain(null);
  final looksRight = o.kind == 'hls' ? text.contains('#EXTM3U') : text.contains('<MPD');
  if (!looksRight) return plain(false);
  var read = o.kind == 'hls'
      ? readHls(text, o.url, height: o.height, bits: o.bits)
      : await readDash(text, o.url, height: o.height, bits: o.bits);
  final languages = read.languages;
  final need = read.need;
  if (read.variant != null) {
    final (t, inner) = await list(read.variant!);
    spent += t.bytes;
    if (t.status != null && t.status! < 400) read = readHls(inner, read.variant!);
  }
  // A protected stream is there, but the player can't show it: nothing more to time.
  if (read.drm) {
    return Verdict(
      at: now(),
      alive: true,
      drm: true,
      firstByte: head.firstByte,
      read: spent,
      answer: answer,
    );
  }
  // The segments are read at once, each over a connection of its own, as the fast lane fetches
  // a stream's segments several at once: one at a time would show one connection's speed.
  final samples = read.samples;
  var bytes = 0, got = 0;
  var took = Duration.zero;
  var capped = false, warm = false;
  double? segmentNeed;
  Duration? firstSegment;
  if (samples.isNotEmpty && o.cap >= 64 * 1024) {
    final t = await _timeRead(
      [for (final s in samples) (uri: Uri.parse(s.url), from: s.from, to: s.to)],
      o.headers,
      cap: o.cap,
      window: o.window,
      limit: o.limit,
    );
    firstSegment = t.firstByte;
    if (t.status != null && t.status! < 400) {
      final m = t.measured;
      bytes = m.bytes;
      took = m.took;
      got = t.bytes;
      warm = t.warm;
      capped = t.capped;
      // Segments all read whole, their lengths known, say what the picture needs.
      final seconds = samples.fold(0.0, (n, s) => n + (s.seconds ?? 0));
      final whole = !t.capped && t.took < o.window && samples.every((s) => (s.seconds ?? 0) > 0);
      if (whole && seconds > 0) segmentNeed = t.bytes / seconds;
    }
  }
  return Verdict(
    at: now(),
    alive: true,
    speed: _speedOf(bytes, took),
    atLeast: _floor(capped, warm),
    // Waiting for a segment is what starting and skipping ahead feel like; the list's own wait
    // when there was none.
    firstByte: firstSegment ?? head.firstByte,
    need: need ?? segmentNeed,
    languages: languages,
    read: spent + got,
    answer: answer,
    live: read.live,
    landed: head.landed?.toString(),
  );
}

// A test on a short-lived thread of its own, so reading and counting bytes never touches the
// screen's. If that thread can't start, the test runs here.
Future<Verdict> testOffThread(TestOrder o) async {
  try {
    return await Isolate.run(() => testCopy(o));
  } on Object {
    return testCopy(o);
  }
}

// --- The tester ---

class Tester extends ChangeNotifier {
  Tester({
    this.hosts,
    DateTime Function()? clock,
    Future<Verdict> Function(TestOrder)? run,
    this.peek,
  }) : now = clock ?? DateTime.now,
       _run = run ?? testOffThread;

  final Hosts? hosts;
  // Torrents are looked at by the helper (Torrents.peek), the first [peeks] of them side by
  // side; none, where there's no helper.
  final Future<TorrentHealth?> Function(String url)? peek;
  static const peeks = 6;
  final DateTime Function() now;
  final Future<Verdict> Function(TestOrder) _run;
  final _verdicts = <String, Verdict>{};
  final _testing = <String>{};

  // A copy's verdict is kept this long: stream addresses expire, and a host changes.
  static const keep = Duration(minutes: 10);
  // The most one test reads, and how many copies one call tests: the one playing and the next
  // three.
  static const perTest = 4 * 1024 * 1024;
  static const most = 4;

  Verdict? of(String url) {
    final v = _verdicts[url];
    if (v == null) return null;
    if (now().difference(v.at) < keep) return v;
    _verdicts.remove(url);
    return null;
  }

  bool knownDead(String url) => of(url)?.dead ?? false;

  // A verdict from elsewhere: a first-byte check, or a torrent's reading.
  void heard(String url, Verdict v) {
    _sweep();
    _verdicts[url] = v.over(of(url));
    notifyListeners();
  }

  // Verdicts past [keep] go, now and then, rather than piling up a title page at a time.
  DateTime _swept = DateTime(0);
  void _sweep() {
    final t = now();
    if (t.difference(_swept) < const Duration(minutes: 1)) return;
    _swept = t;
    _verdicts.removeWhere((_, v) => t.difference(v.at) >= keep);
  }

  @visibleForTesting
  int get kept => _verdicts.length;

  void answered(String url, HostAnswer a, {String kind = 'file'}) =>
      heard(url, Verdict.fromAnswer(a, kind: kind, at: now()));

  // Asked again by hand: what was known about these is forgotten.
  void forget(Iterable<String> urls) => urls.forEach(_verdicts.remove);

  // The most copies one round tests on a debrid account (or at an address not yet seen to land
  // anywhere, which may be a resolver for one): each test of a resolver's link has the service
  // fetch that torrent for the account.
  static const perAccount = 3;

  // A debrid copy its add-on marks as not yet on the service ("[RD download]", "⬇", "⏳",
  // "uncached"): opening its link would have the service start fetching the torrent into the
  // person's account. Never tested before Play, only opened when chosen.
  static bool uncached(Stream s) {
    final said = '${s.name} ${s.raw['title'] ?? ''} ${s.raw['description'] ?? ''}';
    return _uncached.hasMatch(said);
  }

  static final _uncached = RegExp(
    r'\[[A-Z]{2,3}[^\]]{0,4}download\]|\bun-?cached\b|not cached|⬇|⏳',
    caseSensitive: false,
  );

  // Web files and lists; not a live stream or a protected one, once known.
  static bool testable(Stream s) =>
      (s.kind == 'file' || s.kind == 'hls' || s.kind == 'dash') &&
      !s.live &&
      !s.drm &&
      (s.url.startsWith('http://') || s.url.startsWith('https://'));

  // How much a test of a copy reads: enough to show it comes at half again what it needs over
  // the test's time, at least 1 MB, and at most [cap]. With its need unknown, [cap].
  static int sizeFor(double? need, int cap, {Duration window = const Duration(seconds: 2)}) {
    if (need == null || need <= 0) return cap;
    final enough = (need * 1.5 * window.inMilliseconds / 1000).ceil();
    return min(cap, max(1024 * 1024, enough));
  }

  // Tests [copies] (the one playing first, then those after it): up to [count] of them, at once
  // across hosts and [perHost] at a time on each host; on a debrid account (wherever its links
  // land) or a host the lane learned refuses more than so many connections, as many as that
  // allows, over one connection each, a debrid account's counted with the lane's own (roomFor).
  // Each reads at most [cap] bytes (less when [need]
  // says the copy needs less to be judged) and all of them no more than [budget]. Copies with a
  // fresh verdict that's timed or dead aren't tested again. Gives what was spent. An HLS or DASH
  // copy is judged by the picture the fast lane would choose for [viewing]'s screen and speed.
  //
  // Tests side by side share the line, so each sees only its part of it. The order stays right
  // (a host slower than its share shows its own speed, one given its share shows the share), so
  // when several were timed, they're kept as "at least this fast", never a reason to call the
  // copy slow, unless one came far below its share of the line's speed ([viewing]'s): only those
  // speeds are the host's own.
  //
  // [alongside]: a film plays meanwhile, so every speed found is shared with it and only "at
  // least this fast". The copy playing ([playing]) isn't tested at all: what the player measures
  // of it ([playingSpeed], bytes a second) stands for it. Nor is any other copy on its debrid
  // account, whose few connections the film is using.
  //
  // [still]: whether to go on, asked before each test starts. Tests made before Play (a title
  // page's) stop when a player opens, as they'd share its line and its debrid account; one
  // under way runs to its end, a few seconds at most.
  //
  // At most [perAccount] copies are tested on each debrid account (or address not yet known to
  // land anywhere), and none an add-on marks as not on its debrid service yet ([uncached]),
  // unless [skipUncached] is false: each test of one has the service fetch it into the account.
  // Torrents are peeked at too, unless [metered] or [still] says not.
  //
  // [tested]: told of each copy as its test ends, with what was found. [before]: a wait before
  // a copy's test starts, when it gives one (the copy Play would start on being got ready on the
  // same debrid account, whose few connections that takes).
  Future<int> ahead(
    List<Stream> copies, {
    int budget = 16 * 1024 * 1024,
    int count = most,
    int cap = perTest,
    double? Function(Stream)? need,
    int perHost = 1,
    Viewing? viewing,
    bool alongside = false,
    String? playing,
    double playingSpeed = 0,
    bool Function()? still,
    void Function(Stream, Verdict)? tested,
    Future<void>? Function(Stream)? before,
    int perAccount = perAccount,
    bool skipUncached = true,
    bool metered = false,
  }) async {
    if (playing != null && playingSpeed > 0) {
      heard(playing, Verdict(at: now(), alive: true, speed: playingSpeed, atLeast: true));
    }
    final busy = playing == null ? null : debridOf(playing);
    final picked = <Stream>[];
    for (final s in copies) {
      if (picked.length >= count) break;
      if (!testable(s) || _testing.contains(s.url) || s.url == playing) continue;
      if (skipUncached && uncached(s)) continue;
      if (alongside && busy != null && debridOf(s.url) == busy) continue;
      final known = of(s.url);
      if (known != null && (known.dead || known.speed != null)) continue;
      picked.add(s);
    }
    // By host (where its link was seen to land, when it was), and a debrid account's links
    // together, whichever hosts they come from.
    final byHost = <String, List<Stream>>{};
    for (final s in picked) {
      final landed = of(s.url)?.landed ?? s.url;
      (byHost[debridOf(s.url) ?? Hosts.hostOf(landed) ?? s.url] ??= []).add(s);
    }
    var left = budget;
    _testing.addAll(picked.map((s) => s.url));
    final together = byHost.length > 1 || (perHost > 1 && picked.length > 1);
    final timed = <Stream>[];
    final speed = viewing?.speed;
    final bits = speed == null || speed <= 0 ? null : (speed * 8).round();
    // Tests begun on each debrid account (or address whose landing isn't known): asked as each
    // starts, as where a resolver's links land is learnt from its first.
    final begun = <String, int>{};
    void tally(String? key) {
      if (key != null) begun[key] = (begun[key] ?? 0) + 1;
    }

    Future<void> one(Stream s, {int connections = 3}) async {
      try {
        final hold = before?.call(s);
        if (hold != null) await hold.catchError((Object _) {});
        // Each test takes its share up front and gives back what it didn't use.
        if (left < 256 * 1024 || !(still?.call() ?? true)) return;
        final key = checkKey(s.url);
        if (key != null && (begun[key] ?? 0) >= perAccount) return;
        // On a debrid account, its connections are counted with the lane's (a copy being got
        // ready, a film): none is taken past its most.
        tally(key);
        final got = await roomFor(s.url, connections);
        if (got == null) return;
        final share = min(sizeFor(need?.call(s), cap), left);
        left -= share;
        final known = of(s.url);
        final Verdict v;
        try {
          v = await _run(
            TestOrder(
              s.url,
              s.kind,
              headers: s.headers,
              bytes: known?.bytes ?? s.bytes,
              cap: share,
              height: viewing?.screen,
              bits: bits,
              connections: got,
            ),
          );
        } finally {
          roomBack(s.url, got);
        }
        left += max(0, share - v.read);
        _found(s, v, toHost: !together && !alongside, floor: alongside);
        // Its link was seen to land on a debrid account: counted there too.
        final landed = checkKey(s.url);
        if (landed != key) tally(landed);
        if (v.speed != null) timed.add(s);
        tested?.call(s, v);
      } on Object {
        // Nothing learnt; the copy plays or not as before.
      } finally {
        _testing.remove(s.url);
      }
    }

    Future<void> host(List<Stream> list) async {
      final waiting = [...list];
      try {
        // Where links from a host land isn't known until one is asked: its first test goes
        // alone, so a resolver's links that land on a debrid host aren't tested several at once.
        final first = Uri.tryParse(waiting.first.url);
        if (perHost > 1 && waiting.length > 1 && (first == null || !landingKnown(first))) {
          await one(waiting.removeAt(0));
        }
        // A debrid account allows a few connections at once, and a host that refused more than
        // so many keeps to what it allowed: tests there read over one connection each, as many at
        // once as it allows. Anywhere else, [perHost] at once over a few connections each.
        final capped = debridOf(list.first.url) != null
            ? perAccount
            : limitAt(of(list.first.url)?.landed ?? list.first.url);
        final lanes = max(1, capped ?? perHost);
        final connections = capped != null ? 1 : 3;
        Future<void> next() async {
          while (waiting.isNotEmpty) {
            await one(waiting.removeAt(0), connections: connections);
          }
        }

        // Counted first: each lane takes its first copy as it starts.
        final starting = min(lanes, waiting.length);
        await Future.wait([for (var k = 0; k < starting; k++) next()]);
      } finally {
        // None is left marked as under test, whatever went wrong: it's tested another time.
        _testing.removeAll(waiting.map((s) => s.url));
      }
    }

    await Future.wait([
      ...byHost.values.map(host),
      _peekTorrents(copies, still: still, metered: metered),
    ]);
    if (together && !alongside) _shared(timed, speed);
    return budget - left;
  }

  // After tests that ran side by side: see [ahead]. [line] is the line's speed, when known.
  void _shared(List<Stream> timed, double? line) {
    final speeds = {for (final s in timed) s.url: ?of(s.url)?.speed};
    if (speeds.isEmpty) return;
    final best = speeds.values.reduce(max);
    // Each test's fair share of the line; a copy far under it was held back by its own host.
    final share = line == null || line <= 0 ? null : line / speeds.length;
    for (final s in timed) {
      final speed = speeds[s.url];
      if (speed == null) continue;
      final own =
          share != null && speed < share * 0.5 && (speeds.length == 1 || speed < best * 0.5);
      if (own) {
        hosts?.measured(s.url, speed);
      } else {
        _verdicts[s.url] = of(s.url)!.asFloor();
      }
    }
    notifyListeners();
  }

  // Torrents not yet known about: whether anyone shares them, so one nobody does is passed over
  // before the player waits on it. Costs no film data.
  // Not where data costs, nor once [still] says the tests are no longer wanted (Play pressed):
  // each peek joins the torrent's swarm.
  Future<void> _peekTorrents(
    List<Stream> copies, {
    bool Function()? still,
    bool metered = false,
  }) async {
    final look = peek;
    if (look == null || metered || !(still?.call() ?? true)) return;
    final torrents = [
      for (final s in copies)
        if (s.kind == 'torrent' && of(s.url) == null && !_testing.contains(s.url)) s,
    ].take(peeks).toList();
    _testing.addAll(torrents.map((s) => s.url));
    Future<void> one(Stream s) async {
      try {
        if (!(still?.call() ?? true)) return;
        final h = await look(s.url);
        if (h != null) heard(s.url, Verdict.fromPeek(h, at: now()));
      } on Object {
        // Nothing learnt; the torrent is judged once it opens, as before.
      } finally {
        _testing.remove(s.url);
      }
    }

    await Future.wait(torrents.map(one));
  }

  // [toHost]: the speed is the host's own, not a share of the line (see [ahead]). [floor]: it's
  // only "at least this fast" (a film played meanwhile).
  void _found(Stream s, Verdict v, {bool toHost = true, bool floor = false}) {
    final a = v.answer;
    if (a != null) hosts?.heard(s.url, a);
    // Where its link lands says which debrid account, if any, counts its connections.
    final uri = Uri.tryParse(s.url);
    final landed = v.landed == null ? null : Uri.tryParse(v.landed!);
    if (uri != null && (landed != null || a?.answered == true)) noteLanding(uri, landed ?? uri);
    if (floor && v.speed != null) v = v.asFloor();
    final speed = v.speed;
    if (speed != null && toHost) hosts?.measured(s.url, speed);
    // What the host said goes on the copy itself, for "Best for you" and the sound language.
    // A live or protected stream is marked on the copy too: the player then plays it directly,
    // or doesn't offer it.
    try {
      if (s.bytes == null && v.bytes != null && s.kind == 'file') s.raw['size'] = v.bytes;
      if (v.languages.isNotEmpty) s.raw['soundLanguages'] = v.languages.toList();
      if (v.live) s.raw['live'] = true;
      if (v.drm) s.raw['drm'] = true;
    } on UnsupportedError {
      // A fixed list from the app itself; it goes without.
    }
    _verdicts[s.url] = v.over(of(s.url));
    notifyListeners();
  }

  // What a race's small read found (see [race]), kept as a test's would be. Read beside every
  // other copy's, its speed is a share of the line, not the host's own.
  void raced(Stream s, Verdict v) => _found(s, v, toHost: false, floor: true);
}

// --- Racing at Play ---

// A small first read of a copy, as Play is pressed: the first megabyte of a web file (bytes the
// player wants first anyway), or a list. Says whether it's there, whether its host gives parts,
// its size, how long the first byte took and how fast the bytes after it came. With what the copy
// needs known ([need], bytes a second), the read stops once it's clear they can't come at
// [hostMargin] times that, so a slow host costs no more than that. [stop]: another copy was
// chosen; the read ends there, its speed untold. [via]: the address to read from instead (the
// fast lane's for the copy, which has opened it: the bytes come as the lane brings them from the
// host, and stay there for the player). Never throws.
Future<Verdict> quickRead(
  Stream s, {
  int bytes = 1024 * 1024,
  Duration limit = const Duration(seconds: 4),
  double? need,
  Future<void>? stop,
  String? via,
  DateTime Function() now = DateTime.now,
}) async {
  final uri = Uri.tryParse(via ?? s.url);
  if (uri == null) return Verdict(at: now());
  try {
    final list = s.kind == 'hls' || s.kind == 'dash';
    final kept = list ? BytesBuilder(copy: false) : null;
    final t = await _timeRead(
      [(uri: uri, from: list ? null : 0, to: list ? null : bytes - 1)],
      via != null ? const {} : s.headers,
      cap: bytes,
      window: list ? const Duration(seconds: 2) : _readFor(bytes, need),
      limit: limit,
      keep: kept,
      cancel: stop,
    );
    // A list read whole is handed to the lane with the stream (fast_lane.dart's takeList), so
    // opening it doesn't ask for it again.
    if (kept != null && via == null && t.status == 200 && !t.capped && kept.isNotEmpty) {
      rememberList(s.url, utf8.decode(kept.takeBytes(), allowMalformed: true), t.landed ?? uri);
    }
    final answer = _answerOf(t);
    final html = t.type == 'text/html';
    final bool? alive = answer.gone || html
        ? false
        : answer.answered && answer.status! < 400 && t.bytes > 0
        ? true
        : null;
    return Verdict(
      at: now(),
      alive: alive,
      parts: list || !answer.answered ? null : answer.parts,
      bytes: list ? null : answer.total,
      // How fast its first bytes came, all of them from the first byte on: that is what the
      // film's start waits on. Read beside other copies' reads, a share of the line: a floor.
      speed: alive == true && !list && !t.cancelled ? _rateOf(t) : null,
      atLeast: true,
      firstByte: t.firstByte,
      read: t.bytes,
      answer: answer,
      landed: t.landed?.toString(),
    );
  } on Object {
    return Verdict(at: now());
  }
}

// How long a quick read of [bytes] runs from its first byte: as long as they take at
// [hostMargin] times [need], a little over for the first bytes' timing, and 2 s with no need known.
Duration _readFor(int bytes, double? need) {
  if (need == null || need <= 0) return const Duration(seconds: 2);
  final ms = (bytes / (need * hostMargin) * 1000).round() + 100;
  return Duration(milliseconds: ms.clamp(200, 3000));
}

// Bytes a second over the whole read, from its first byte; null for too little to tell.
double? _rateOf(_Timed t) {
  if (t.bytes < 64 * 1024) return null;
  return t.bytes / max(t.took.inMicroseconds, 1000) * 1e6;
}

// Whether a copy's small read at Play ([race]) says it can start and keep going: it answered, and
// its first bytes came at [hostMargin] times what it needs ([need], bytes a second), or what it
// needs isn't known.
bool startsWell(Verdict? v, double? need) {
  if (v == null || v.alive != true) return false;
  final n = need ?? v.need;
  if (n == null || n <= 0) return true;
  final s = v.speed;
  return s != null && s >= n * hostMargin;
}

// Play pressed: every copy is asked at once, each with a small read ([look]), within what each
// host allows at once: [keyOf] says what a copy's connections count under (its debrid account, the
// host its link lands on), [most] how many reads that allows at once (null: no limit). The rest of
// a host's copies follow as its reads end. A copy passes when its read says so ([startsWell], with
// [need]). The best-ranked copy that passes plays as soon as every copy ranked above it has been
// heard of, or has had its head start over it: [leadOver] (a better copy, the one that passed;
// best_copies.dart's raceLead: a moment, and only for a copy clearly better), or with none given,
// until [limit]. By [limit], the best-ranked one that passed; with none, the one that came nearest
// to what it needs of those that answered; null with none answering. Each answer goes to [found].
// [slots]: how many of its key's places a copy's read takes (one opened through the fast lane, which
// may read it over several connections, takes them all); one by default. [atOnce]: how many reads
// run at once in all, whatever their keys allow (null: no such limit), so a slow line isn't
// shared between many copies' reads.
Future<Stream?> race(
  List<Stream> copies,
  Future<Verdict> Function(Stream) look, {
  Duration limit = const Duration(seconds: 5),
  double? Function(Stream)? need,
  String? Function(Stream)? keyOf,
  int? Function(String key)? most,
  int Function(Stream)? slots,
  Duration Function(Stream better, Stream passed)? leadOver,
  void Function(Stream, Verdict)? found,
  int? atOnce,
}) {
  if (copies.isEmpty) return Future.value();
  final won = Completer<Stream?>();
  final clock = Stopwatch()..start();
  Timer? again;
  final heard = <int, Verdict>{};
  final waiting = [for (var i = 0; i < copies.length; i++) i];
  final running = <String, int>{};
  var busy = 0;
  Timer? timer;
  void win(Stream? s) {
    if (won.isCompleted) return;
    timer?.cancel();
    again?.cancel();
    won.complete(s);
  }

  bool ok(int i) => startsWell(heard[i], need?.call(copies[i]));
  // Of those that answered, the one that came nearest to what it needs; the best ranked first
  // where that can't be told.
  Stream? nearest() {
    int? best;
    double ratio(int i) {
      final v = heard[i]!, n = need?.call(copies[i]) ?? v.need, s = v.speed;
      return n == null || n <= 0 || s == null ? 0 : s / n;
    }

    for (final i in heard.keys.toList()..sort()) {
      if (heard[i]!.alive != true) continue;
      if (best == null || ratio(i) > ratio(best)) best = i;
    }
    return best == null ? null : copies[best];
  }

  void decide({bool end = false}) {
    if (won.isCompleted) return;
    for (var i = 0; i < copies.length; i++) {
      if (!heard.containsKey(i) || !ok(i)) continue;
      // The best-ranked that passed: better ones not heard of yet are waited for while their
      // head start over it lasts.
      var hold = Duration.zero;
      if (!end) {
        for (var j = 0; j < i; j++) {
          if (heard.containsKey(j)) continue;
          final lead = leadOver?.call(copies[j], copies[i]) ?? limit;
          if (lead > hold) hold = lead;
        }
      }
      final left = hold - clock.elapsed;
      if (left <= Duration.zero) return win(copies[i]);
      again?.cancel();
      again = Timer(left, decide);
      return;
    }
    if (end || heard.length == copies.length) win(nearest());
  }

  void pump() {
    for (var k = 0; k < waiting.length && !won.isCompleted;) {
      if (atOnce != null && busy >= atOnce) return;
      final s = copies[waiting[k]];
      final key = keyOf?.call(s);
      final cap = key == null ? null : most?.call(key);
      final taking = cap == null ? 1 : min(max(1, slots?.call(s) ?? 1), cap);
      final now = key == null ? 0 : running[key] ?? 0;
      if (key != null && cap != null && now > 0 && now + taking > cap) {
        k++;
        continue;
      }
      final i = waiting.removeAt(k);
      if (key != null) running[key] = now + taking;
      busy++;
      unawaited(() async {
        Verdict v;
        try {
          v = await look(s);
        } on Object {
          v = Verdict(at: DateTime.now());
        }
        if (key != null) running[key] = running[key]! - taking;
        busy--;
        heard[i] = v;
        found?.call(s, v);
        decide();
        pump();
      }());
    }
  }

  timer = Timer(limit, () => decide(end: true));
  pump();
  return won.future;
}

// What a copy's reads at Play count under, for [race]'s limits ([raceMost]): its debrid account,
// wherever its link comes from; an address not yet seen to land anywhere, which may be a resolver
// for one; or else the host its link lands on ([landed], when a read has seen it).
String? raceKey(String url, {String? landed}) {
  final account = debridOf(url);
  if (account != null) return 'debrid:$account';
  final unknown = checkKey(url);
  if (unknown != null) return unknown;
  final host = Hosts.hostOf(landed ?? url);
  return host == null ? null : 'host:$host';
}

// How many reads at Play run at once under a [raceKey]: a debrid account's few connections
// ([Tester.perAccount]); one at a time at an address whose links' landing isn't known yet, until
// the first says whether they land on a debrid account; on a host that refused more than so many
// connections, what it allowed (fast_lane.dart's learned limit); anywhere else, no limit.
int? raceMost(String key) {
  if (key.startsWith('debrid:')) return Tester.perAccount;
  if (key.startsWith('?')) return 1;
  if (key.startsWith('host:')) return limitAt('https://${key.substring(5)}/');
  return null;
}

// Room for [want] connections of a read made outside the fast lane (a test's), on the debrid
// account [url] belongs to: counted with the lane's own ([laneBorrow]) until
// given back ([roomBack]), so neither takes the account past its most. As many as there's room
// for, waiting up to [wait] for any; null when none came. Off a debrid account, [want] at once.
Future<int?> roomFor(String url, int want, {Duration wait = const Duration(seconds: 6)}) async {
  final account = debridOf(url);
  if (account == null) return want;
  final clock = Stopwatch()..start();
  while (true) {
    final got = await laneBorrow(account, want);
    if (got > 0) return got;
    if (clock.elapsed >= wait) return null;
    await Future<void>.delayed(const Duration(milliseconds: 200));
  }
}

void roomBack(String url, int n) {
  final account = debridOf(url);
  if (account != null && n > 0) laneGiveBack(account, n);
}

// The lane's count of a debrid account's connections (lane_worker.dart); tests stand in their own.
Future<int> Function(String account, int want) laneBorrow = Lane.shared.borrow;
void Function(String account, int n) laneGiveBack = Lane.shared.giveBack;

// How many connections at once the host at [url] allows, when it refused more than that lately
// (the fast lane's learned limit, Hosts.laneLimit); null when nothing says.
int? limitAt(String url) {
  final uri = Uri.tryParse(url);
  final said = uri == null ? null : Hosts.laneLimit?.call(uri);
  return said != null && said > 0 ? said : null;
}

// Copies in the order to offer or try them, by what's known: copies known to be dead are left
// out, those that come too slowly for what they need go after the rest, and those on hosts in
// trouble lately go last. Otherwise the order is kept.
List<T> byVerdicts<T>(
  List<T> copies,
  String Function(T) urlOf, {
  Hosts? hosts,
  Tester? tester,
  double? Function(T)? need,
}) {
  int rank(T c) {
    final url = urlOf(c);
    if (hosts?.troubled(url) ?? false) return 2;
    final r = tester?.of(url)?.rate(need?.call(c));
    return r == Rating.slow ? 1 : 0;
  }

  final kept = [
    for (final (i, c) in copies.indexed)
      if (!(tester?.knownDead(urlOf(c)) ?? false)) (i, c, rank(c)),
  ];
  kept.sort((a, b) => a.$3 != b.$3 ? a.$3 - b.$3 : a.$1 - b.$1);
  return [for (final k in kept) k.$2];
}

// The debrid service a copy's link belongs to, by its address or where links from it land
// (fast_lane.dart's accountOf); null for any other.
String? debridOf(String url) {
  final uri = Uri.tryParse(url);
  return uri == null ? null : accountOf(uri);
}

// What a first-byte check before Play is counted under, so only one runs at a time for it: its
// debrid account, wherever its link comes from; or, for a web link whose address hasn't been
// seen to land anywhere yet, that address (`?` and its origin), so a resolver's links aren't
// checked several at once before the first says whether they land on a debrid host. Null for
// any other, which needn't wait.
String? checkKey(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null || !uri.isScheme('http') && !uri.isScheme('https')) return null;
  final account = accountOf(uri);
  if (account != null) return account;
  return landingKnown(uri) ? null : '?${uri.scheme}://${uri.host}:${uri.port}';
}

// Of the first-byte checks waiting before Play ([urls], in the player's order), the one to start
// next: the first whose [checkKey] has no check under way already ([running], by key), as a
// debrid service counts every connection and bans an account that opens too many. The checks
// themselves go through the fast lane, which also keeps them within the account's budget beside
// the films' connections (FastLane.check). Null when every one waiting has to wait.
//
// [beside]: the copy opening, before its first picture. None on its host or its debrid account
// is checked yet: those would take the connections its start needs, and a host that takes only
// a few would refuse the film's own. (The player checks only [checksBeforePicture] then.)
int? nextCheck(List<String> urls, Map<String, int> running, {String? beside}) {
  for (final (i, url) in urls.indexed) {
    if (beside != null && sameSource(url, beside)) continue;
    final key = checkKey(url);
    if (key == null || (running[key] ?? 0) <= 0) return i;
  }
  return null;
}

// How many copies are checked before the first picture: the next one or two, so a copy to move
// to is known if this one fails, and the rest only once the film shows.
const checksBeforePicture = 2;

// Whether two links share what a host counts: the same address (scheme, name and port), or the
// same debrid account wherever their links land.
bool sameSource(String a, String b) {
  final x = Uri.tryParse(a), y = Uri.tryParse(b);
  if (x == null || y == null) return false;
  if (x.scheme == y.scheme && x.host == y.host && x.port == y.port) return true;
  final account = accountOf(x);
  return account != null && account == accountOf(y);
}

// --- Keeping up while a film plays ---

// Moving to a copy on another host is the most disruptive thing the player does (a new
// connection, often another container, a seek and the decoder started again), so it stays rare:
// never for speed with 25 s or more loaded, at least a minute and a half on a copy, a candidate
// 1.3 times as fast as what arrives now ([margin]), and a longer wait after each move away: 2,
// 5, then 15 minutes. A film stopped to load is rescued without waiting (watch_page.dart), and
// one that stopped twice in its copy's first minute and a half moves down at once ([badStart]).
class Moves {
  Moves({DateTime Function()? clock}) : now = clock ?? DateTime.now;

  final DateTime Function() now;
  static const least = Duration(seconds: 90);
  static const waits = [Duration(minutes: 2), Duration(minutes: 5), Duration(minutes: 15)];
  // Loaded this far ahead, a copy is keeping up, whatever its speed says.
  static const enough = 25.0;
  static const margin = 1.3;
  // Stops to load in a copy's first [least] that say it started badly.
  static const badStart = 2;

  DateTime? _since, _last;
  int _away = 0;

  // A copy started playing.
  void started() => _since = now();

  // The film moved off a copy (or tried to): the next move waits longer.
  void moved() {
    _last = now();
    _away++;
  }

  // How long after the last move the next may come.
  Duration get wait => _away == 0 ? Duration.zero : waits[min(_away, waits.length) - 1];

  // Whether a move may be made now, with [ahead] seconds loaded. [forSpeed]: a move because the
  // copy is too slow (a sharper copy when the line has room is a move too, but not for speed).
  // [stalls]: the stops to load lately. A copy that stopped [badStart] times in its first minute
  // and a half isn't going to settle: a move down may be made at once, whatever else says wait.
  bool may({double ahead = 0, bool forSpeed = true, int stalls = 0}) {
    final since = _since, last = _last;
    if (forSpeed && stalls >= badStart && since != null && now().difference(since) < least) {
      return true;
    }
    if (forSpeed && ahead >= enough) return false;
    if (since != null && now().difference(since) < least) return false;
    return last == null || now().difference(last) >= wait;
  }
}

// Watches the film's loaded stretch as it plays. When it keeps shrinking, is getting short, and
// the copy arrives slower than it needs, the film is falling behind and will soon stop to load:
// time to move to a copy known to be good, before it does. Only when a move may be made
// ([Moves]): not in a copy's first minute and a half, as a film fills its buffer then, and
// waiting longer after each move.
class KeepingUp {
  KeepingUp({DateTime Function()? clock})
    : now = clock ?? DateTime.now,
      moves = Moves(clock: clock);

  final DateTime Function() now;
  final Moves moves;
  // Below this many seconds loaded ahead, a shrinking stretch is a worry.
  static const short = 20.0;

  final _readings = <({double arriving, double ahead})>[];

  // A copy started playing.
  void started() {
    moves.started();
    _readings.clear();
  }

  // A move was made (or tried): the next waits its turn.
  void moved() {
    moves.moved();
    _readings.clear();
  }

  // Not playing (paused, loading after a skip): the readings so far say nothing of what's next.
  void pause() => _readings.clear();

  // A reading every few seconds while the film plays: how fast the copy arrives (bytes a second,
  // 0 when unknown), how many seconds are loaded ahead, and what the copy needs, when known.
  bool behind({required double arriving, required double ahead, double? need}) {
    _readings.add((arriving: arriving, ahead: ahead));
    if (_readings.length > 3) _readings.removeAt(0);
    if (!moves.may(ahead: ahead) || _readings.length < 3) return false;
    final [a, b, c] = _readings;
    final shrinking = a.ahead > b.ahead && b.ahead > c.ahead && c.ahead < short;
    if (!shrinking) return false;
    if (need == null || need <= 0) return true;
    return _readings.every((r) => r.arriving > 0 && fitOf(need, r.arriving) == Fit.slow);
  }
}

// The copy to move to when the film falls behind: one whose test says it comes fast enough for
// what it needs, and 1.3 times as fast as the copy playing arrives ([arriving], when known), no
// sharper than the copy playing where there's one, the best for this viewer among them. Null
// when none is known to be good: the film stays, and the others are tested.
Stream? keepUpWith(
  List<(Stream, StreamInfo)> others,
  StreamInfo playing, {
  required Verdict? Function(String url) verdictOf,
  int? minutes,
  Viewing viewing = const Viewing(),
  double arriving = 0,
}) {
  final good = [
    for (final c in others)
      if (verdictOf(c.$1.url) case final v?
          when v.rate(needOf(c.$1, minutes, v)) == Rating.good &&
              (arriving <= 0 || (v.speed ?? 0) >= arriving * Moves.margin))
        c,
  ];
  if (good.isEmpty) return null;
  final tall = playing.height;
  int sharper((Stream, StreamInfo) c) => tall != null && (c.$2.height ?? 0) > tall ? 1 : 0;
  good.sort((a, b) {
    final s = sharper(a) - sharper(b);
    return s != 0 ? s : bestScore(a.$2, viewing) - bestScore(b.$2, viewing);
  });
  return good.first.$1;
}
