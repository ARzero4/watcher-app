// Streams at the connection's full speed. Many hosts cap each connection, so one film read
// over one connection arrives slower than the line allows. The player reads a web file through
// this small server on 127.0.0.1 instead, which fetches the parts ahead of it from the host
// several at once, as a boosted download does, and hands them over in order. A host that
// won't give parts of a file is played directly, as before.
import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

// Where an MP4 keeps its index (the moov box), from the boxes at the start of the file in [head]:
// the index itself when it comes first, or else everything after the pictures and sound (the mdat
// box), as the index then follows them. Null for anything else, or when the start doesn't say.
({int from, int to})? mp4Index(Uint8List head, int total) {
  final bytes = ByteData.sublistView(head);
  var at = 0;
  while (at + 8 <= head.length) {
    var size = bytes.getUint32(at);
    final type = String.fromCharCodes(head, at + 4, at + 8);
    if (at == 0 && type != 'ftyp') return null;
    if (!RegExp(r'^[ -~]{4}$').hasMatch(type)) return null;
    var header = 8;
    if (size == 1) {
      if (at + 16 > head.length) return null;
      size = bytes.getUint64(at + 8);
      header = 16;
    } else if (size == 0) {
      size = total - at;
    }
    if (size < header) return null;
    final end = at + size;
    if (end > total) return null;
    if (type == 'moov') return (from: at, to: end - 1);
    if (end == total) return null;
    if (end > head.length) return type == 'mdat' ? (from: end, to: total - 1) : null;
    at = end;
  }
  return null;
}

class FastLane {
  FastLane._();

  static final shared = FastLane._();

  // Each part is fetched in one request; this many are fetched at once, and no more than this
  // far ahead of what the player has read, so a paused film doesn't keep downloading.
  static const part = 4 * 1024 * 1024;
  static const atOnce = 4;
  // About 48 MB ahead on a computer, 40 MB on a phone; the player keeps its own larger store.
  static final ahead = Platform.isAndroid ? 10 : 12;
  // A host that caps each connection is met with more of them: they're added while the total
  // keeps rising, up to this many, with enough parts ahead to keep them all busy.
  static final mostAtOnce = Platform.isAndroid ? 10 : 12;
  static final mostAhead = Platform.isAndroid ? 16 : 24;
  // Parts brought in are also kept in a file on this device, up to this much a film, so the
  // player reading the film again (as it does when the audio or subtitle track changes: it goes
  // back to where it is and reads on) gets it from here, not from the host. As much as the
  // player keeps ahead itself (engine.dart).
  static final keptOnDisk = (Platform.isAndroid ? 512 : 1024) * 1024 * 1024;
  // Where those files go; tests choose their own. Null keeps nothing on disk.
  static Future<Directory?> Function() diskFolder = () async {
    try {
      // The app's own cache, not the system's temporary folder: on many Linux systems that
      // one is kept in memory, and a film's parts would fill it.
      return Directory('${(await getApplicationCacheDirectory()).path}/watcher-lane');
    } on Object {
      // No app folder (tests): the system's.
      return Directory('${Directory.systemTemp.path}/watcher-lane');
    }
  };

  HttpServer? _server;
  Future<HttpServer>? _starting;
  final _sources = <String, _Source>{};
  final _random = Random.secure();
  // The film the player is reading now, named by [keepOnly].
  String? _kept;
  // Bytes brought in from hosts so far. The player reads from this server on the same device,
  // which is quicker than any connection, so this is what tells how fast the film arrives.
  int received = 0;

  // The address the player should open: this server's, or the host's own when it can't help.
  // [mirrors] are other hosts offering what looks like the same file: each is checked to be the
  // same, byte for byte where sampled, and then parts come from all of them at once. Nothing is
  // let go here: the player names the film it went on with by [keepOnly], or gives back an
  // address it no longer wants by [discard], as a slow answer may arrive after it moved on.
  Future<String> wrap(
    String url,
    Map<String, String> headers, {
    List<({String url, Map<String, String> headers})> mirrors = const [],
  }) async {
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.isScheme('http') && !uri.isScheme('https')) return url;
    final probe = await _probe(uri, headers);
    if (probe == null) return url;
    final HttpServer server;
    try {
      server = await (_starting ??= _start());
    } on Object {
      return url;
    }
    // The copy warmed up for a switch, or the one playing when it opens again, keeps its parts:
    // they're what make the switch quick.
    final warmed = _sources.entries.where((e) => e.value.uri == uri).firstOrNull;
    final id = warmed?.key ?? _newId();
    final source = _sources[id] ??= _Source(uri, headers, probe.total, probe.type);
    source.claims++;
    // Looked for once per film: a reconnect opens it again with the same mirrors.
    if (mirrors.isNotEmpty) unawaited(source.addMirrors(mirrors));
    final name = uri.pathSegments.isEmpty ? 'film' : uri.pathSegments.last;
    return 'http://127.0.0.1:${server.port}/$id/${Uri.encodeComponent(name)}';
  }

  // One film plays at a time: the one at [address] stays, and parts kept for any other are let
  // go. An address that isn't this server's (a film read directly) lets go of them all.
  void keepOnly(String address) {
    final id = _idOf(address);
    _kept = id;
    for (final key in _sources.keys.where((k) => k != id).toList()) {
      _sources.remove(key)!.close();
    }
  }

  // An address from [wrap] the player didn't go on with: its parts are let go, unless another
  // wrap or the film playing is using them.
  void discard(String address) {
    final id = _idOf(address);
    final source = id == null ? null : _sources[id];
    if (source == null) return;
    source.claims--;
    _letGoIfUnused(id!);
  }

  // A copy warmed for a switch that didn't happen: its parts are let go.
  void unwarm(String url) {
    final uri = Uri.tryParse(url);
    for (final e in _sources.entries.where((e) => e.value.uri == uri).toList()) {
      e.value.unpin();
      _letGoIfUnused(e.key);
    }
  }

  void _letGoIfUnused(String id) {
    final source = _sources[id];
    if (source == null || id == _kept || source.claims > 0 || source.busy) return;
    _sources.remove(id)!.close();
  }

  String _newId() => List.generate(16, (_) => _random.nextInt(16).toRadixString(16)).join();

  // Which film an address of this server's names, or null for any other address.
  String? _idOf(String address) {
    final uri = Uri.tryParse(address);
    final port = _server?.port;
    if (uri == null || port == null || uri.host != '127.0.0.1' || uri.port != port) return null;
    return uri.pathSegments.firstOrNull;
  }

  // Gets another copy ready while one plays, so switching to it doesn't stop to load: its start
  // and end (where a film keeps its header and index) and the stretch from [fraction] of the way
  // through, enough for about [seconds] of it. An MP4 whose index is bigger than one part gets
  // all of its index. True once they've arrived; false when the host won't give parts, or they
  // don't arrive within [limit].
  Future<bool> warm(
    String url,
    Map<String, String> headers, {
    required double fraction,
    required int bytesPerSecond,
    int seconds = 20,
    Duration limit = const Duration(seconds: 25),
  }) async {
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.isScheme('http') && !uri.isScheme('https')) return false;
    final probe = await _probe(uri, headers);
    if (probe == null) return false;
    try {
      await (_starting ??= _start());
    } on Object {
      return false;
    }
    final id = _sources.entries.where((e) => e.value.uri == uri).firstOrNull?.key ?? _newId();
    final source = _sources[id] ??= _Source(uri, headers, probe.total, probe.type);
    final total = probe.total;
    final at = (fraction.clamp(0.0, 1.0) * total).floor().clamp(0, total - 1) ~/ part;
    final more = (bytesPerSecond * seconds / part).ceil().clamp(1, ahead);
    final last = (total - 1) ~/ part;
    var pieces = const <_Part>[];
    final clock = Stopwatch()..start();
    Future<void> arrived(Iterable<_Part> which) =>
        Future.wait([for (final p in which) p.beyond(p.length - 1)]).timeout(limit - clock.elapsed);
    try {
      final wanted = {0, last, for (var k = at; k <= min(at + more, last); k++) k};
      pieces = source.pin(wanted);
      // The start says where an MP4 keeps its index; when that's more than the last part, the
      // rest of it is fetched too, unless it's too big to hold ahead.
      final head = pieces.first;
      await arrived([head]);
      final index = head.skip == 0 ? mp4Index(head.data, total) : null;
      if (index != null) {
        final rest = {for (var k = index.from ~/ part; k <= index.to ~/ part; k++) k};
        if (rest.length <= ahead) pieces = source.pin({...wanted, ...rest});
      }
      await arrived(pieces);
      return true;
    } on Object {
      // No switch: what was fetched for it is let go, and the copy too if nothing else uses it,
      // so tries that keep failing don't pile up parts.
      source.unpin(pieces);
      _letGoIfUnused(id);
      return false;
    }
  }

  // Parts kept for a film the player has left.
  void release() {
    for (final s in _sources.values) {
      s.close();
    }
    _sources.clear();
    _kept = null;
  }

  Future<HttpServer> _start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) => unawaited(_serve(request)));
    _server = server;
    return server;
  }

  // The file's size and type, if the host gives parts of it; null if it doesn't.
  static Future<({int total, String? type})?> _probe(Uri uri, Map<String, String> headers) async {
    final http = _client();
    try {
      final request = await http.getUrl(uri);
      _send(request, headers, 'bytes=0-0');
      final response = await request.close().timeout(const Duration(seconds: 8));
      unawaited(response.drain<void>().catchError((Object _) {}));
      if (response.statusCode != 206) return null;
      final type = response.headers.contentType;
      if (type?.mimeType == 'text/html') return null;
      final range = response.headers.value(HttpHeaders.contentRangeHeader) ?? '';
      final total = int.tryParse(range.split('/').last);
      if (!range.startsWith('bytes 0-') || total == null || total <= part) return null;
      return (total: total, type: type?.toString());
    } on Object {
      return null;
    } finally {
      http.close(force: true);
    }
  }

  Future<void> _serve(HttpRequest request) async {
    final response = request.response;
    final segments = request.uri.pathSegments;
    final source = segments.isEmpty ? null : _sources[segments.first];
    if (source == null || (request.method != 'GET' && request.method != 'HEAD')) {
      response.statusCode = HttpStatus.notFound;
      await response.close();
      return;
    }
    final total = source.total;
    final asked = _range(request.headers.value(HttpHeaders.rangeHeader), total);
    if (asked == null) {
      response
        ..statusCode = HttpStatus.requestedRangeNotSatisfiable
        ..headers.set(HttpHeaders.contentRangeHeader, 'bytes */$total');
      await response.close();
      return;
    }
    final (from, to, ranged) = asked;
    response.statusCode = ranged ? HttpStatus.partialContent : HttpStatus.ok;
    response.headers
      ..set(HttpHeaders.acceptRangesHeader, 'bytes')
      ..contentLength = to - from + 1;
    if (source.type != null) response.headers.set(HttpHeaders.contentTypeHeader, source.type!);
    if (ranged) response.headers.set(HttpHeaders.contentRangeHeader, 'bytes $from-$to/$total');
    if (request.method == 'HEAD') {
      await response.close();
      return;
    }
    var at = from;
    final reader = Object();
    try {
      while (at <= to) {
        final index = at ~/ part;
        final piece = source.read(reader, index, at - index * part);
        // Handed over as it arrives, so the film starts on the first bytes, not a whole part.
        final offset = at - piece.from;
        await piece.beyond(offset);
        final end = min(piece.filled, to - piece.from + 1);
        response.add(Uint8List.sublistView(piece.data, offset, end));
        // Waits while the player isn't reading, so nothing runs far ahead of it.
        await response.flush();
        at = piece.from + end;
      }
      await response.close();
    } on Object {
      // The player let go (a seek, or the film closed), or the host failed; the player asks
      // again from where it is.
      try {
        await response.close();
      } on Object {
        // Already gone.
      }
    } finally {
      source.leave(reader);
    }
  }

  // "bytes=a-b", "bytes=a-" or none, within the file; the last value says it was a range.
  static (int, int, bool)? _range(String? header, int total) {
    if (header == null) return (0, total - 1, false);
    final m = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(header.trim());
    if (m == null) return (0, total - 1, false);
    final a = int.tryParse(m[1]!), b = int.tryParse(m[2]!);
    if (a == null) {
      // The last b bytes.
      if (b == null || b == 0) return null;
      return (max(0, total - b), total - 1, true);
    }
    if (a >= total) return null;
    return (a, min(b ?? total - 1, total - 1), true);
  }

  static HttpClient _client() => HttpClient()
    ..connectionTimeout = const Duration(seconds: 10)
    ..idleTimeout = const Duration(seconds: 20)
    ..userAgent = 'libmpv';

  static void _send(HttpClientRequest request, Map<String, String> headers, String range) {
    headers.forEach(request.headers.set);
    request.headers.set(HttpHeaders.rangeHeader, range);
  }

  // For the player's Stream details: the film playing through the lane, how many hosts it comes
  // from, how many connections it may use and how many are fetching now, and how much of it is
  // here ahead of the player.
  ({int hosts, int connections, int fetching, int ahead})? get playing => _sources[_kept]?.summary;

  // Development only: the address the server listens on.
  int? get port => _server?.port;

  // Development only: how many films have parts kept, and how many parts in all.
  int get films => _sources.length;
  int get parts => _sources.values.fold(0, (n, s) => n + s._parts.length);
  // Development only: how many parts hold memory, and how many hosts each film comes from.
  int get held =>
      _sources.values.fold(0, (n, s) => n + s._parts.values.where((p) => p.held).length);
  List<int> get hosts => [for (final s in _sources.values) s.hosts.length];
}

// One part of the file, filled in place as it arrives. Readers wait for the bytes past where
// they are, not for the whole part.
class _Part {
  // [skip] bytes at its start aren't fetched: a reader that jumped into the middle of a part
  // gets its first bytes at once instead of after everything before them.
  _Part(this.from, this.length, [this.skip = 0]) : filled = skip;

  final int from, length;
  final int skip;
  // The bytes, set aside only once its fetch starts: parts waiting their turn hold no memory,
  // which on a phone with many queued would be over 100 MB.
  Uint8List? _data;
  Uint8List get data => _data ??= Uint8List(length);
  bool get held => _data != null;
  int filled;
  bool started = false;
  // Fetched ahead for a switch: kept, whoever is reading, until a reader reaches it.
  bool pinned = false;
  // Let go because no reader is near it any more: its fetch stops.
  bool dropped = false;
  Object? _error;
  Completer<void> _changed = Completer<void>();

  bool get done => filled == length;

  void add(List<int> chunk) {
    final n = min(chunk.length, length - filled);
    data.setRange(filled, filled + n, chunk);
    filled += n;
    _tell();
  }

  void fail(Object error) {
    _error = error;
    _tell();
  }

  void _tell() {
    final was = _changed;
    _changed = Completer<void>();
    was.complete();
  }

  // Waits until there are bytes past [offset]; throws if the part couldn't be had.
  Future<void> beyond(int offset) async {
    while (filled <= offset) {
      if (_error != null) throw _error!;
      await _changed.future;
    }
  }
}

// One host a film's parts come from, with its own count of connections. A host that caps each
// connection gets more of them while that raises its speed; one that refuses gets fewer.
class _Host {
  _Host(this.uri, this.headers)
    : http = FastLane._client()..maxConnectionsPerHost = FastLane.mostAtOnce + 2;

  final Uri uri;
  final Map<String, String> headers;
  // Room for the parts readers wait on beyond those fetched ahead.
  final HttpClient http;
  int allowed = FastLane.atOnce;
  int running = 0;
  // Finding how many connections the host is worth: bytes so far, the speed at the last step,
  // and whether adding one still helps.
  int bytes = 0, counted = 0;
  double before = 0;
  bool growing = true;
  // Parts it failed in a row; after a few it's left alone for a while, and the others carry on.
  // A host dropped as the device moved from Wi-Fi to mobile data often answers again.
  int failures = 0;
  DateTime? _restUntil;
  static const _rest = Duration(seconds: 45);

  bool get gone => _restUntil != null && DateTime.now().isBefore(_restUntil!);

  void rest() {
    _restUntil = DateTime.now().add(_rest);
    failures = 0;
  }

  bool get free => !gone && running < allowed;

  // Every two seconds while every connection is busy: one more if the last one raised its speed
  // by a tenth, and no more once one didn't, so the host's own limit is found and kept to.
  bool tune() {
    final rate = (bytes - counted) / 2;
    counted = bytes;
    if (gone || !growing || running < allowed || rate <= 0) return false;
    if (before > 0 && rate < before * 1.1) {
      growing = false;
      return false;
    }
    before = rate;
    if (allowed >= FastLane.mostAtOnce) return false;
    allowed++;
    return true;
  }
}

// One film's parts, and the hosts they come from. The same file offered by more than one host
// (several add-ons often find the same release) is fetched from all of them at once, so their
// speeds add up, and when one fails mid-film the others carry on with nothing lost. The player
// can read from two places at once (the start of a file and its index at the end), so each
// reader keeps the parts around it, and only parts no reader needs are let go.
class _Source {
  _Source(this.uri, Map<String, String> headers, this.total, this.type) {
    hosts.add(_Host(uri, headers));
    disk = _DiskParts.open(FastLane.keptOnDisk ~/ FastLane.part);
    _tuner = Timer.periodic(const Duration(seconds: 2), (_) {
      if (hosts.map((h) => h.tune()).toList().contains(true)) _pump();
    });
  }

  final Uri uri;
  final int total;
  final String? type;
  final hosts = <_Host>[];
  final _parts = <int, _Part>{};
  // Parts kept on this device (see FastLane.keptOnDisk).
  late final _DiskParts disk;
  // Where each reader is, by part.
  final _readers = <Object, int>{};
  late final Timer _tuner;
  bool _closed = false;
  // Wraps that handed this film's address out and haven't been named or given back yet.
  int claims = 0;
  // Mirrors were looked for, or are being.
  bool _mirrored = false;
  // Parts fetched for a switch stay while the player settles on this copy (its header, its index,
  // then where the film is), until this time after it starts reading; then only those near a
  // reader do, wherever it landed.
  DateTime? _pinsEnd;

  bool get busy => _readers.isNotEmpty || _parts.values.any((p) => p.pinned);

  ({int hosts, int connections, int fetching, int ahead}) get summary {
    final at = _readers.values.fold<int?>(null, (m, k) => m == null || k < m ? k : m) ?? 0;
    return (
      hosts: hosts.where((h) => !h.gone).length,
      connections: _allowed,
      fetching: _parts.values.where((p) => p.started && p.filled < p.length).length,
      ahead: _parts.entries
          .where((e) => e.key >= at)
          .fold(0, (n, e) => n + e.value.filled - e.value.skip),
    );
  }

  int get _allowed => hosts.where((h) => !h.gone).fold(0, (n, h) => n + h.allowed);
  int get _ahead => max(FastLane.ahead, min(_allowed * 2, FastLane.mostAhead));
  int get _last => (total - 1) ~/ FastLane.part;

  // Adds hosts that offer this same file. Each must give the same size and the same bytes at the
  // start and in the middle, so a different release of the same name never gets mixed in.
  Future<void> addMirrors(List<({String url, Map<String, String> headers})> mirrors) async {
    if (_mirrored) return;
    _mirrored = true;
    final first = hosts.first;
    final samples = [0, total ~/ 2];
    Future<List<int>?> sample(_Host h, int at) async {
      try {
        final request = await h.http.getUrl(h.uri);
        FastLane._send(request, h.headers, 'bytes=$at-${at + 65535}');
        final response = await request.close().timeout(const Duration(seconds: 10));
        final range = response.headers.value(HttpHeaders.contentRangeHeader) ?? '';
        if (response.statusCode != 206 || range != 'bytes $at-${at + 65535}/$total') {
          unawaited(response.drain<void>().catchError((Object _) {}));
          return null;
        }
        final got = BytesBuilder(copy: false);
        await response.timeout(const Duration(seconds: 10)).forEach(got.add);
        return got.takeBytes();
      } on Object {
        return null;
      }
    }

    final mine = [for (final at in samples) await sample(first, at)];
    // The first host didn't answer: the next wrap (a reconnect) may look again.
    if (mine.contains(null)) {
      _mirrored = false;
      return;
    }
    // Each host once, however many add-ons offer it.
    final seen = <Uri>{};
    await Future.wait([
      for (final m in mirrors)
        () async {
          final uri = Uri.tryParse(m.url);
          if (uri == null || hosts.any((h) => h.uri == uri) || !seen.add(uri)) return;
          final candidate = _Host(uri, m.headers);
          for (final (i, at) in samples.indexed) {
            final theirs = await sample(candidate, at);
            if (theirs == null || !_same(theirs, mine[i]!)) {
              candidate.http.close(force: true);
              return;
            }
          }
          if (_closed || hosts.any((h) => h.uri == uri)) {
            candidate.http.close(force: true);
            return;
          }
          hosts.add(candidate);
          _pump();
        }(),
    ]);
  }

  static bool _same(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  bool _near(int k, int behind, int before) =>
      _readers.values.any((at) => k >= at - behind && k <= at + before);

  // A reader is at byte [offset] of part [index]: that one and those after it are fetched, and
  // parts no reader is near any more (after a seek) are let go.
  _Part read(Object reader, int index, int offset) {
    // A film let go while a reader waited to send more: nothing more comes for it.
    if (_closed) throw const HttpException('Stopped');
    final alone = !_readers.entries.any((r) => r.key != reader && r.value == index);
    _readers[reader] = index;
    final now = DateTime.now();
    if (_pinsEnd == null) {
      if (_parts.values.any((p) => p.pinned)) _pinsEnd = now.add(const Duration(seconds: 20));
    } else if (now.isAfter(_pinsEnd!)) {
      for (final p in _parts.values) {
        p.pinned = false;
      }
      _pinsEnd = null;
    }
    _letGoFar();
    // A part that won't reach this byte for a while, or never will (its fetch began later in
    // it), is fetched again from here, unless another reader is using it.
    final old = _parts[index];
    if (old != null &&
        (old.skip > offset || (alone && old.filled + 1024 * 1024 < offset && !old.done))) {
      _parts.remove(index);
      old
        ..dropped = true
        ..fail(const HttpException('Replaced'));
    }
    if (!_parts.containsKey(index)) {
      final from = index * FastLane.part;
      _parts[index] = _Part(from, min(FastLane.part, total - from), offset);
    }
    for (var k = index; k <= min(index + _ahead, _last); k++) {
      _parts.putIfAbsent(k, () {
        final from = k * FastLane.part;
        return _Part(from, min(FastLane.part, total - from));
      });
    }
    // The part a reader is waiting on starts now, even with every connection busy fetching
    // ahead: after a seek, or when the player looks at the end of the file for its index.
    final here = _parts[index]!..pinned = false;
    if (!here.started && !_closed) _start(index, here, _pick(urgent: true));
    _pump();
    return here;
  }

  void leave(Object reader) => _readers.remove(reader);

  // Parts no reader is near any more (after a seek), and not kept for a switch, are let go.
  void _letGoFar() {
    for (final k
        in _parts.keys.where((k) => !_parts[k]!.pinned && !_near(k, 1, _ahead * 2)).toList()) {
      _parts.remove(k)!
        ..dropped = true
        ..fail(const HttpException('Let go'));
    }
  }

  // Parts fetched ahead of anyone reading them, for a switch to this copy. Only the latest
  // switch's are kept: an earlier try's are let go first.
  List<_Part> pin(Set<int> indices) {
    if (_closed) throw const HttpException('Stopped');
    for (final e in _parts.entries) {
      if (!indices.contains(e.key)) e.value.pinned = false;
    }
    _pinsEnd = null;
    _letGoFar();
    final pinned = [
      for (final k in indices)
        _parts.putIfAbsent(k, () {
          final from = k * FastLane.part;
          return _Part(from, min(FastLane.part, total - from));
        })..pinned = true,
    ];
    _pump();
    return pinned;
  }

  // A switch given up: its parts (all of them, if none are named) are let go, unless a reader
  // is near them.
  void unpin([Iterable<_Part>? which]) {
    for (final p in which ?? _parts.values) {
      p.pinned = false;
    }
    _pinsEnd = null;
    if (!_closed) _letGoFar();
  }

  // The host with the most room; for a part a reader waits on, any that's still in use.
  _Host? _pick({bool urgent = false}) {
    final open = hosts.where((h) => urgent ? !h.gone : h.free).toList();
    if (open.isEmpty) return null;
    return open.reduce((a, b) => a.running / a.allowed <= b.running / b.allowed ? a : b);
  }

  void _pump() {
    // Parts kept on this device need no host: all those wanted start at once.
    for (final k in _parts.keys.toList()) {
      final piece = _parts[k]!;
      if (!piece.started && disk.has(k) && (piece.pinned || _near(k, 0, _ahead))) {
        _start(k, piece, null);
      }
    }
    while (!_closed) {
      final host = _pick();
      if (host == null) return;
      // The part the nearest reader needs soonest goes first.
      final waiting = _parts.keys
          .where((k) => !_parts[k]!.started && (_parts[k]!.pinned || _near(k, 0, _ahead)))
          .toList();
      if (waiting.isEmpty) return;
      final k = waiting.reduce((a, b) => _soon(a) <= _soon(b) ? a : b);
      _start(k, _parts[k]!, host);
    }
  }

  void _start(int k, _Part piece, _Host? host) {
    if (disk.has(k)) {
      piece.started = true;
      unawaited(_fromDisk(k, piece));
      return;
    }
    if (host == null) return;
    piece.started = true;
    unawaited(
      _fetch(piece, host)
          // A whole part is kept on this device for a read again.
          .then((_) {
            if (piece.done && piece.skip == 0 && !piece.dropped) disk.keep(k, piece.data);
          })
          .catchError((Object e) {
            // Asked for again from scratch next time.
            if (identical(_parts[k], piece)) _parts.remove(k);
            piece.fail(e);
          })
          .whenComplete(_pump),
    );
  }

  // A part read from this device's copy; if that's gone meanwhile, from a host after all.
  Future<void> _fromDisk(int k, _Part piece) async {
    final bytes = await disk.take(k, piece.length);
    if (_closed || piece.dropped) return;
    if (bytes == null) {
      piece.started = false;
      _pump();
      return;
    }
    piece.add(Uint8List.sublistView(bytes, piece.skip));
  }

  int _soon(int k) => _readers.values.where((at) => k >= at).map((at) => k - at).fold(1 << 30, min);

  // Fetches a part, and after a dropped connection carries on from the byte it reached, from
  // another host if this one keeps failing.
  Future<void> _fetch(_Part piece, _Host first) async {
    var host = first;
    host.running++;
    Object? last;
    var tries = 0;
    try {
      while (!piece.done) {
        if (_closed || piece.dropped) throw const HttpException('Stopped');
        if (tries >= 2) {
          final other = hosts.where((h) => !h.gone && h != host).toList();
          if (++host.failures >= 3 && other.isNotEmpty) host.rest();
          if (other.isNotEmpty) {
            host.running--;
            host = other.reduce((a, b) => a.running / a.allowed <= b.running / b.allowed ? a : b);
            host.running++;
            tries = 0;
          } else if (tries >= 4) {
            throw last ?? const HttpException('Stopped');
          }
        }
        if (tries > 0) await Future<void>.delayed(Duration(milliseconds: 400 * tries));
        final before = piece.filled;
        final from = piece.from + piece.filled;
        final to = piece.from + piece.length - 1;
        try {
          final request = await host.http.getUrl(host.uri);
          FastLane._send(request, host.headers, 'bytes=$from-$to');
          final response = await request.close().timeout(const Duration(seconds: 15));
          final status = response.statusCode;
          final range = response.headers.value(HttpHeaders.contentRangeHeader) ?? '';
          if (status != 206 || !range.startsWith('bytes $from-')) {
            unawaited(response.drain<void>().catchError((Object _) {}));
          }
          if (status == 429 || status == 503 || status == 403) {
            // Too many at once for this host: fewer from now on.
            host
              ..allowed = max(1, host.allowed - 1)
              ..growing = false;
            throw HttpException('Host answered $status');
          }
          if (status != 206 || !range.startsWith('bytes $from-')) {
            throw HttpException('Host answered $status for bytes $from-$to');
          }
          await for (final chunk in response.timeout(const Duration(seconds: 20))) {
            if (_closed || piece.dropped) break;
            piece.add(chunk);
            host.bytes += chunk.length;
            FastLane.shared.received += chunk.length;
            if (piece.done) break;
          }
          if (!piece.done) last = HttpException('Bytes $from-$to came short');
        } on Object catch (e) {
          last = e;
        }
        // Tries count only while nothing arrives.
        if (piece.filled > before) {
          tries = 0;
          host.failures = 0;
        } else {
          tries++;
        }
      }
    } finally {
      host.running--;
    }
  }

  void close() {
    _closed = true;
    _tuner.cancel();
    disk.close();
    for (final piece in _parts.values) {
      piece
        ..dropped = true
        ..fail(const HttpException('Stopped'));
    }
    _parts.clear();
    _readers.clear();
    for (final h in hosts) {
      h.http.close(force: true);
    }
  }
}

// A film's parts kept in one file on this device: so many 4 MB slots, each holding one part,
// the one used longest ago reused when all are taken. File work happens one step at a time, in
// order; anything that goes wrong leaves the part to come from a host instead.
class _DiskParts {
  _DiskParts._(this.slots);

  static _DiskParts open(int slots) {
    final parts = _DiskParts._(slots);
    parts._file = () async {
      try {
        final dir = await FastLane.diskFolder();
        if (dir == null) return null;
        await dir.create(recursive: true);
        // Files left by a run that ended without closing its films go, once each run.
        if (!_tidied) {
          _tidied = true;
          await for (final f in dir.list()) {
            if (f is File && f.path.endsWith('.parts')) {
              await f.delete().catchError((Object _) => f);
            }
          }
        }
        final file = File(
          '${dir.path}/${DateTime.now().microsecondsSinceEpoch}-${parts.hashCode}.parts',
        );
        parts._path = file.path;
        return await file.open(mode: FileMode.write);
      } on Object {
        return null;
      }
    }();
    return parts;
  }

  static bool _tidied = false;

  final int slots;
  late final Future<RandomAccessFile?> _file;
  String? _path;
  bool _closed = false;
  Future<void> _last = Future.value();
  // Which part each slot holds, which slot each part is in, and when each slot was last used.
  final _slotOf = <int, int>{};
  final _partIn = <int, int>{};
  final _used = <int, int>{};
  var _clock = 0;

  bool has(int k) => !_closed && _slotOf.containsKey(k);

  Future<T> _then<T>(Future<T> Function(RandomAccessFile file) work, T none) {
    final done = Completer<T>();
    _last = _last.then((_) async {
      final file = await _file;
      if (file == null || _closed) return done.complete(none);
      try {
        done.complete(await work(file));
      } on Object {
        done.complete(none);
      }
    });
    return done.future;
  }

  void keep(int k, Uint8List data) {
    if (_closed || slots <= 0 || _slotOf.containsKey(k)) return;
    // A free slot, or the one used longest ago.
    int slot;
    if (_partIn.length < slots) {
      slot = _partIn.length;
      while (_partIn.containsKey(slot)) {
        slot = (slot + 1) % slots;
      }
    } else {
      slot = _used.entries.reduce((a, b) => a.value <= b.value ? a : b).key;
      _slotOf.remove(_partIn[slot]);
    }
    _partIn[slot] = k;
    _used[slot] = ++_clock;
    // Listed as kept only once written, so nothing reads a slot half written. A whole part's
    // bytes don't change any more, so they're written as they are, with no copy.
    unawaited(
      _then<bool>((file) async {
        await file.setPosition(slot * FastLane.part);
        await file.writeFrom(data);
        if (_partIn[slot] == k) _slotOf[k] = slot;
        return true;
      }, false),
    );
  }

  Future<Uint8List?> take(int k, int length) {
    final slot = _slotOf[k];
    if (slot == null) return Future.value(null);
    _used[slot] = ++_clock;
    return _then<Uint8List?>((file) async {
      if (_partIn[slot] != k) return null;
      await file.setPosition(slot * FastLane.part);
      final bytes = await file.read(length);
      return bytes.length == length ? bytes : null;
    }, null).then((bytes) {
      // A part that couldn't be read back is no longer counted as here, so it comes from a host
      // next time instead of being read from disk again and again.
      if (bytes == null && _slotOf[k] == slot) {
        _slotOf.remove(k);
        _partIn.remove(slot);
        _used.remove(slot);
      }
      return bytes;
    });
  }

  void close() {
    _closed = true;
    _slotOf.clear();
    unawaited(
      _last.then((_) async {
        final file = await _file;
        await file?.close().catchError((Object _) => file);
        final path = _path;
        if (path != null) await File(path).delete().catchError((Object _) => File(path));
      }),
    );
  }
}
