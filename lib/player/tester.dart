// The one stream tester. A copy is asked for a stretch from its middle (a web file), or its list
// and a segment or two from the middle of it (HLS and DASH), and timed: how long until the first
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

import 'package:flutter/foundation.dart';
import 'package:xml/xml.dart';

import '../downloads/playlists.dart';
import 'fast_lane.dart' show debridHost;
import 'hosts.dart';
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
  });

  final DateTime at;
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

  // Against what the copy needs: from its size and the film's length, or from its list.
  Rating? rate([double? needed]) {
    if (dead) return Rating.dead;
    final n = needed ?? need, s = speed;
    if (n == null || s == null || n <= 0 || s <= 0) return null;
    return switch (fitOf(n, s)) {
      Fit.roomy || Fit.fine => Rating.good,
      // A speed that's only a floor can't say a copy is too slow.
      Fit.tight || Fit.slow when atLeast => null,
      Fit.tight => Rating.tight,
      Fit.slow => Rating.slow,
    };
  }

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
  // mean it's there; nobody at all heard of after the wait means nobody shares it.
  factory Verdict.fromPeek(TorrentHealth h, {required DateTime at}) => Verdict(
    at: at,
    alive: h.peers > 0 || h.seeders > 0 ? true : (h.seen == 0 && h.connecting == 0 ? false : null),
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
  return all.sublist(at, min(all.length, at + 2));
}

// An HLS list: a main list names the pictures on offer and the sound languages, and the sharpest
// picture (the one the player wants) is read next; a picture's own list names its segments.
ManifestRead readHls(String text, String url) {
  final lines = const LineSplitter().convert(text).map((l) => l.trim()).toList();
  if (lines.any(_lockedKey)) return const ManifestRead(drm: true);
  if (lines.any((l) => l.startsWith('#EXT-X-STREAM-INF'))) {
    var best = -1;
    String? variant;
    for (var i = 0; i < lines.length; i++) {
      if (!lines[i].startsWith('#EXT-X-STREAM-INF')) continue;
      final a = _attributes(lines[i]);
      final bits = int.tryParse(a['AVERAGE-BANDWIDTH'] ?? a['BANDWIDTH'] ?? '') ?? 0;
      final next = lines.skip(i + 1).where((l) => l.isNotEmpty && !l.startsWith('#')).firstOrNull;
      if (next != null && bits > best) {
        best = bits;
        variant = _resolve(url, next);
      }
    }
    return ManifestRead(
      variant: variant,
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

// A DASH list: the sharpest picture and the best sound (what the player wants) say what the copy
// needs, every sound set names its language, and the picture's segments are found as a download
// finds them (playlists.dart).
Future<ManifestRead> readDash(String text, String url) async {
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
  final bits = top(sets.where((s) => kind(s) == 'video')) + top(audio);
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
    need: bits > 0 ? bits / 8 : null,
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
  });

  final String url, kind;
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

  Future<void> one(({Uri uri, int? from, int? to}) s) async {
    try {
      final request = await http.getUrl(s.uri).timeout(limit);
      headers.forEach(request.headers.set);
      if (s.from != null) {
        request.headers.set(HttpHeaders.rangeHeader, 'bytes=${s.from}-${s.to ?? ''}');
      }
      final response = await request.close().timeout(limit);
      if (out.status == null) {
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
  const connections = 3;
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
  );
}

// An HLS or DASH copy: its list (how long that took is the host's answer), then at most two of
// the picture's segments from the middle, one after another as a player fetches them.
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
  var read = o.kind == 'hls' ? readHls(text, o.url) : await readDash(text, o.url);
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
  var bytes = 0, got = 0, segmentNeed = 0.0;
  var took = Duration.zero;
  var capped = false, warm = false;
  Duration? firstSegment;
  for (final s in read.samples) {
    final left = o.cap - got;
    if (left < 64 * 1024) break;
    final t = await _timeRead(
      [(uri: Uri.parse(s.url), from: s.from, to: s.to)],
      o.headers,
      cap: left,
      window: o.window,
      limit: o.limit,
    );
    firstSegment ??= t.firstByte;
    if (t.status == null || t.status! >= 400) break;
    final m = t.measured;
    bytes += m.bytes;
    got += t.bytes;
    took += m.took;
    warm = warm || t.warm;
    capped = t.capped;
    // A segment read whole, with its length known, says what the picture needs.
    final whole = t.total == null || t.bytes >= t.total!;
    if (whole && s.seconds != null && s.seconds! > 0) {
      segmentNeed = max(segmentNeed, t.bytes / s.seconds!);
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
    need: need ?? (segmentNeed > 0 ? segmentNeed : null),
    languages: languages,
    read: spent + got,
    answer: answer,
    live: read.live,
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
    _verdicts[url] = v.over(of(url));
    notifyListeners();
  }

  void answered(String url, HostAnswer a, {String kind = 'file'}) =>
      heard(url, Verdict.fromAnswer(a, kind: kind, at: now()));

  // Asked again by hand: what was known about these is forgotten.
  void forget(Iterable<String> urls) => urls.forEach(_verdicts.remove);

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
  // across hosts and [perHost] at a time on each host (one on a debrid host, which allows few
  // connections), each reading at most [cap] bytes (less when [need] says the copy needs less to
  // be judged) and all of them no more than [budget]. Copies with a fresh verdict that's timed
  // or dead aren't tested again. Gives what was spent.
  //
  // Tests side by side share the line, so each sees only its part of it. The order stays right
  // (a host slower than its share shows its own speed, one given its share shows the share), so
  // when several were timed, those that came near the fastest are kept as "at least this fast",
  // never a reason to call the copy slow, and only the slower ones' speeds go to the host.
  Future<int> ahead(
    List<Stream> copies, {
    int budget = 16 * 1024 * 1024,
    int count = most,
    int cap = perTest,
    double? Function(Stream)? need,
    int perHost = 1,
  }) async {
    final picked = <Stream>[];
    for (final s in copies) {
      if (picked.length >= count) break;
      if (!testable(s) || _testing.contains(s.url)) continue;
      final known = of(s.url);
      if (known != null && (known.dead || known.speed != null)) continue;
      picked.add(s);
    }
    final byHost = <String, List<Stream>>{};
    for (final s in picked) {
      (byHost[Hosts.hostOf(s.url) ?? s.url] ??= []).add(s);
    }
    var left = budget;
    _testing.addAll(picked.map((s) => s.url));
    final together = byHost.length > 1 || (perHost > 1 && picked.length > 1);
    final timed = <Stream>[];
    Future<void> one(Stream s) async {
      try {
        // Each test takes its share up front and gives back what it didn't use.
        if (left < 256 * 1024) return;
        final share = min(sizeFor(need?.call(s), cap), left);
        left -= share;
        final known = of(s.url);
        final v = await _run(
          TestOrder(s.url, s.kind, headers: s.headers, bytes: known?.bytes ?? s.bytes, cap: share),
        );
        left += max(0, share - v.read);
        _found(s, v, toHost: !together);
        if (v.speed != null) timed.add(s);
      } on Object {
        // Nothing learnt; the copy plays or not as before.
      } finally {
        _testing.remove(s.url);
      }
    }

    Future<void> host(List<Stream> list) async {
      final waiting = [...list];
      final lanes = debridHost(Uri.parse(list.first.url)) ? 1 : max(1, perHost);
      Future<void> next() async {
        while (waiting.isNotEmpty) {
          await one(waiting.removeAt(0));
        }
      }

      await Future.wait([for (var k = 0; k < min(lanes, waiting.length); k++) next()]);
    }

    await Future.wait([...byHost.values.map(host), _peekTorrents(copies)]);
    if (together) _shared(timed);
    return budget - left;
  }

  // After tests that ran side by side: see [ahead].
  void _shared(List<Stream> timed) {
    final speeds = {for (final s in timed) s.url: ?of(s.url)?.speed};
    if (speeds.isEmpty) return;
    final best = speeds.values.reduce(max);
    for (final s in timed) {
      final speed = speeds[s.url];
      if (speed == null) continue;
      if (speeds.length > 1 && speed >= best * 0.5) {
        _verdicts[s.url] = of(s.url)!.asFloor();
      } else {
        hosts?.measured(s.url, speed);
      }
    }
    notifyListeners();
  }

  // Torrents not yet known about: whether anyone shares them, so one nobody does is passed over
  // before the player waits on it. Costs no film data.
  Future<void> _peekTorrents(List<Stream> copies) async {
    final look = peek;
    if (look == null) return;
    final torrents = [
      for (final s in copies)
        if (s.kind == 'torrent' && of(s.url) == null && !_testing.contains(s.url)) s,
    ].take(peeks).toList();
    _testing.addAll(torrents.map((s) => s.url));
    Future<void> one(Stream s) async {
      try {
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

  // [toHost]: the speed is the host's own, not a share of the line (see [ahead]).
  void _found(Stream s, Verdict v, {bool toHost = true}) {
    final a = v.answer;
    if (a != null) hosts?.heard(s.url, a);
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

  // What a race's small read found (see [race]), kept as a test's would be.
  void raced(Stream s, Verdict v) => _found(s, v);
}

// --- Racing at Play ---

// A small first read of a copy, as Play is pressed and nothing is known of it yet: the first
// quarter megabyte of a web file (bytes the player wants first anyway), or a list. Says whether
// it's there, whether its host gives parts, its size and how long the first byte took. Never
// throws.
Future<Verdict> quickRead(
  Stream s, {
  int bytes = 256 * 1024,
  Duration limit = const Duration(seconds: 4),
  DateTime Function() now = DateTime.now,
}) async {
  final uri = Uri.tryParse(s.url);
  if (uri == null) return Verdict(at: now());
  try {
    final list = s.kind == 'hls' || s.kind == 'dash';
    final t = await _timeRead(
      [(uri: uri, from: list ? null : 0, to: list ? null : bytes - 1)],
      s.headers,
      cap: bytes,
      window: const Duration(seconds: 2),
      limit: limit,
    );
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
      // What the small read came at, so a slow start can move to a copy that came faster. A
      // quarter megabyte on one connection is mostly the connection getting going: a floor.
      speed: alive == true && !list ? _speedOf(t.measured.bytes, t.measured.took) : null,
      atLeast: _floor(t.capped, t.warm),
      firstByte: t.firstByte,
      read: t.bytes,
      answer: answer,
    );
  } on Object {
    return Verdict(at: now());
  }
}

// Play pressed with nothing tested yet: the best copies are asked at once, Happy Eyeballs
// fashion (RFC 8305): the first straight away, the next [gap] later, the one after [gap] after
// that, each with a small read ([look]). The first that answers well plays; copies not yet asked
// by then aren't. Each answer goes to [found], the winner's or not. Null when none answers well
// within [limit]: the film then opens as it always has.
Future<Stream?> race(
  List<Stream> copies,
  Future<Verdict> Function(Stream) look, {
  Duration gap = const Duration(milliseconds: 250),
  Duration limit = const Duration(seconds: 5),
  void Function(Stream, Verdict)? found,
}) {
  if (copies.isEmpty) return Future.value();
  final won = Completer<Stream?>();
  var left = copies.length;
  void lost() {
    if (--left == 0 && !won.isCompleted) won.complete(null);
  }

  for (final (i, s) in copies.indexed) {
    Future<void>.delayed(gap * i, () async {
      if (won.isCompleted) return lost();
      Verdict v;
      try {
        v = await look(s);
      } on Object {
        return lost();
      }
      found?.call(s, v);
      if (v.alive == true && !won.isCompleted) won.complete(s);
      lost();
    });
  }
  return won.future.timeout(limit, onTimeout: () => null);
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

// --- Keeping up while a film plays ---

// Moving to a copy on another host is the most disruptive thing the player does (a new
// connection, often another container, a seek and the decoder started again), so it stays rare:
// never for speed with 25 s or more loaded, at least a minute and a half on a copy, a candidate
// 1.3 times as fast as what arrives now ([margin]), and a longer wait after each move away: 2,
// 5, then 15 minutes. A film stopped to load is rescued without waiting (watch_page.dart).
class Moves {
  Moves({DateTime Function()? clock}) : now = clock ?? DateTime.now;

  final DateTime Function() now;
  static const least = Duration(seconds: 90);
  static const waits = [Duration(minutes: 2), Duration(minutes: 5), Duration(minutes: 15)];
  // Loaded this far ahead, a copy is keeping up, whatever its speed says.
  static const enough = 25.0;
  static const margin = 1.3;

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
  bool may({double ahead = 0, bool forSpeed = true}) {
    if (forSpeed && ahead >= enough) return false;
    final since = _since, last = _last;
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
