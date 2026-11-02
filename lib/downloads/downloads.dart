// Films saved to this device: a queue that downloads a few at a time, each in several parts at
// once ("boost"), with a speed limit, and picks up where it stopped after a restart.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../player/streams.dart' as s;
import '../player/torrents.dart';
import 'playlists.dart';

const _minPart = 4 * 1024 * 1024;
const _tries = 5;
const _idle = Duration(seconds: 30);
const _videoTypes = {'mp4', 'mkv', 'webm', 'avi', 'mov', 'm4v', 'ts', 'ogv'};

enum DownloadState { queued, downloading, paused, done, failed }

class Download {
  Download({
    required this.id,
    required this.slug,
    required this.title,
    required this.label,
    required this.url,
    required this.kind,
    required this.file,
    this.ep,
    this.headers = const {},
    this.addedAt = 0,
    this.fileIdx,
  });

  final String id, slug, title, label, url, kind;
  final String? ep;
  final int? fileIdx;
  final Map<String, String> headers;
  final int addedAt;
  String file;
  // A stream whose sound comes apart from its picture is saved as two files.
  String? audio;
  // For HLS and DASH, which arrive in many small pieces.
  int pieces = 0;
  int piecesDone = 0;
  int total = 0;
  int received = 0;
  bool ranges = false;
  DownloadState state = DownloadState.queued;
  String error = '';
  // [start, end, done] for each part. `end` is -1 when the size isn't known.
  List<List<int>> parts = [];
  double speed = 0;
  int _seen = 0;

  double get progress => pieces > 0
      ? piecesDone / pieces
      : total > 0
      ? (received / total).clamp(0, 1)
      : 0;
  bool get inPieces => kind == 'hls' || kind == 'dash';
  Duration? get left =>
      speed > 0 && total > 0 ? Duration(seconds: ((total - received) / speed).round()) : null;
  String get saveAs => ep == null ? slug : '$slug/$ep';

  Map<String, Object?> toJson() => {
    'id': id,
    'slug': slug,
    'title': title,
    'label': label,
    'url': url,
    'kind': kind,
    'file': file,
    'audio': audio,
    'pieces': pieces,
    'piecesDone': piecesDone,
    'ep': ep,
    'fileIdx': fileIdx,
    'headers': headers,
    'addedAt': addedAt,
    'total': total,
    'received': received,
    'ranges': ranges,
    'state': state == DownloadState.downloading ? DownloadState.queued.name : state.name,
    'error': error,
    'parts': parts,
  };

  static Download fromJson(Map<String, dynamic> j) =>
      Download(
          id: j['id'] as String,
          slug: j['slug'] as String,
          title: j['title'] as String,
          label: j['label'] as String? ?? '',
          url: j['url'] as String,
          kind: j['kind'] as String? ?? 'file',
          file: j['file'] as String,
          ep: j['ep'] as String?,
          fileIdx: j['fileIdx'] as int?,
          headers: (j['headers'] as Map? ?? const {}).cast<String, String>(),
          addedAt: j['addedAt'] as int? ?? 0,
        )
        ..audio = j['audio'] as String?
        ..pieces = j['pieces'] as int? ?? 0
        ..piecesDone = j['piecesDone'] as int? ?? 0
        ..total = j['total'] as int? ?? 0
        ..received = j['received'] as int? ?? 0
        ..ranges = j['ranges'] as bool? ?? false
        ..state = DownloadState.values.byName(j['state'] as String? ?? 'queued')
        ..error = j['error'] as String? ?? ''
        ..parts = [
          for (final p in (j['parts'] as List? ?? const []))
            (p as List).map((n) => n as int).toList(),
        ];
}

// Shares a speed limit between every connection. Zero means no limit.
class _Limiter {
  int perSecond = 0;
  double _tokens = 0;
  DateTime _last = DateTime.now();

  Future<void> take(int n) async {
    while (perSecond > 0) {
      final now = DateTime.now();
      _tokens = min(
        perSecond.toDouble(),
        _tokens + now.difference(_last).inMicroseconds / 1e6 * perSecond,
      );
      _last = now;
      if (_tokens >= n || _tokens >= perSecond) {
        _tokens -= n;
        return;
      }
      final wait = ((n - _tokens) / perSecond * 1000).ceil().clamp(5, 1000);
      await Future<void>.delayed(Duration(milliseconds: wait));
    }
  }
}

class _Stopped implements Exception {}

class _Gone implements Exception {}

class _Refused implements Exception {
  const _Refused(this.message);

  final String message;
}

class _Job {
  _Job(this.item);

  final Download item;
  final clients = <HttpClient>[];
  bool stopped = false;

  void stop() {
    stopped = true;
    for (final c in clients) {
      c.close(force: true);
    }
  }
}

class Downloads extends ChangeNotifier {
  Downloads(this.file) {
    try {
      final saved = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      items = [
        for (final j in (saved['items'] as List? ?? const []))
          Download.fromJson(j as Map<String, dynamic>),
      ];
      final settings = (saved['settings'] as Map? ?? const {}).cast<String, Object?>();
      boost = settings['boost'] as int? ?? boost;
      atOnce = settings['atOnce'] as int? ?? atOnce;
      limit = settings['limit'] as int? ?? limit;
      folder = settings['folder'] as String? ?? '';
      wifiOnly = settings['wifiOnly'] as bool? ?? wifiOnly;
    } on FileSystemException {
      // Nothing saved yet.
    } on FormatException {
      // A damaged list: start again rather than refuse to open.
    }
    _limiter.perSecond = limit;
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
    scheduleMicrotask(pump);
  }

  final File file;
  List<Download> items = [];
  int boost = 4;
  int atOnce = 2;
  int limit = 0;
  String folder = '';
  // Phones: downloads wait for Wi-Fi unless this is turned off. The phone reports the
  // connection through setNetwork; anywhere else it's never asked, so nothing waits.
  bool wifiOnly = true;
  bool onWifi = true;
  final _jobs = <String, _Job>{};
  final _limiter = _Limiter();
  late final Timer _ticker;
  int _ticks = 0;

  Iterable<Download> get active => items.where((d) => d.state == DownloadState.downloading);
  Iterable<Download> get waiting => items.where((d) => d.state == DownloadState.queued);
  double get speed => active.fold(0.0, (n, d) => n + d.speed);

  // Everything the app can play can be saved. A link opens elsewhere, so there's nothing here.
  static bool canSave(s.Stream stream) => stream.playsHere;

  // The sound language to keep when a stream offers several, from the player's settings.
  String language = '';

  Future<String> get place async {
    if (folder.isNotEmpty) return folder;
    // A phone keeps films in the app's own storage, which needs no permission and goes with
    // the app if it's removed.
    final base = Platform.isAndroid
        ? await getExternalStorageDirectory() ?? await getApplicationDocumentsDirectory()
        : await getDownloadsDirectory() ?? await getApplicationDocumentsDirectory();
    return '${base.path}${Platform.pathSeparator}Watcher';
  }

  bool get mayDownload => !wifiOnly || onWifi;

  void save() {
    file.writeAsStringSync(
      jsonEncode({
        'items': items.map((d) => d.toJson()).toList(),
        'settings': {
          'boost': boost,
          'atOnce': atOnce,
          'limit': limit,
          'folder': folder,
          'wifiOnly': wifiOnly,
        },
      }),
    );
  }

  void setSettings({int? boost, int? atOnce, int? limit, String? folder, bool? wifiOnly}) {
    this.boost = boost ?? this.boost;
    this.atOnce = atOnce ?? this.atOnce;
    this.limit = limit ?? this.limit;
    this.folder = folder ?? this.folder;
    this.wifiOnly = wifiOnly ?? this.wifiOnly;
    _limiter.perSecond = this.limit;
    _hold();
    save();
    notifyListeners();
    pump();
  }

  // The phone's connection changed. Off Wi-Fi, what's downloading goes back to waiting.
  void setNetwork(bool wifi) {
    if (wifi == onWifi) return;
    onWifi = wifi;
    _hold();
    save();
    pump();
  }

  void _hold() {
    if (mayDownload) return;
    for (final d in active.toList()) {
      _jobs.remove(d.id)?.stop();
      d
        ..state = DownloadState.queued
        ..speed = 0;
    }
  }

  // The finished copy of a title or episode on this device, if there is one.
  Download? copyOf(String saveAs) {
    for (final d in items) {
      if (d.saveAs == saveAs && d.state == DownloadState.done && File(d.file).existsSync()) {
        return d;
      }
    }
    return null;
  }

  bool has(String url) => items.any((d) => d.url == url && d.state != DownloadState.failed);

  Future<void> add({
    required String slug,
    required String title,
    required s.Stream stream,
    String? ep,
    int? year,
  }) async {
    if (has(stream.url)) return;
    final name = [
      title,
      if (ep != null)
        () {
          final [season, episode] = ep.split(':');
          return 'S${season.padLeft(2, '0')}E${episode.padLeft(2, '0')}';
        }()
      else if (year != null)
        '($year)',
    ].join(' ').replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '').trim();
    final hint = (stream.filename ?? Uri.tryParse(stream.url)?.path ?? '').toLowerCase();
    final found = RegExp(r'\.([a-z0-9]{2,4})$').firstMatch(hint)?[1];
    final type = found != null && _videoTypes.contains(found) ? found : 'mkv';
    final into = await place;
    var path = '$into${Platform.pathSeparator}$name.$type';
    for (var n = 2; items.any((d) => d.file == path) || File(path).existsSync(); n++) {
      path = '$into${Platform.pathSeparator}$name ($n).$type';
    }
    items.add(
      Download(
        id: '${DateTime.now().microsecondsSinceEpoch}',
        slug: slug,
        title: title,
        label: [if (ep != null) s.episodeLabel(ep), stream.name].join(', '),
        url: stream.url,
        kind: stream.kind,
        file: path,
        ep: ep,
        headers: stream.headers,
        fileIdx: stream.fileIdx,
        addedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    save();
    notifyListeners();
    pump();
  }

  void pump() {
    if (!mayDownload) {
      notifyListeners();
      return;
    }
    for (final d in waiting.toList()) {
      if (active.length >= atOnce) break;
      d.state = DownloadState.downloading;
      d.error = '';
      final job = _Job(d);
      _jobs[d.id] = job;
      unawaited(_run(job));
    }
    notifyListeners();
  }

  void pause(Download d) {
    _jobs.remove(d.id)?.stop();
    if (d.state != DownloadState.done) d.state = DownloadState.paused;
    d.speed = 0;
    save();
    pump();
  }

  void resume(Download d) {
    if (d.state == DownloadState.done) return;
    d.state = DownloadState.queued;
    save();
    pump();
  }

  void pauseAll() {
    for (final d in [...items]) {
      if (d.state == DownloadState.downloading || d.state == DownloadState.queued) pause(d);
    }
  }

  void resumeAll() {
    for (final d in items) {
      if (d.state == DownloadState.paused || d.state == DownloadState.failed) {
        d.state = DownloadState.queued;
      }
    }
    save();
    pump();
  }

  // Earlier in the queue goes first.
  void move(Download d, int by) {
    final at = items.indexOf(d);
    final to = (at + by).clamp(0, items.length - 1);
    if (at == to) return;
    items
      ..removeAt(at)
      ..insert(to, d);
    save();
    notifyListeners();
  }

  Future<void> remove(Download d, {bool deleteFile = true}) async {
    _jobs.remove(d.id)?.stop();
    items.remove(d);
    save();
    notifyListeners();
    pump();
    if (deleteFile) await deleteFiles(d);
  }

  // Everything one download put on disk: the film, its sound and any unfinished parts.
  static Future<void> deleteFiles(Download d) async {
    for (final path in [d.file, '${d.file}.part', ?d.audio]) {
      try {
        await File(path).delete();
      } on FileSystemException {
        // Already gone, or the player still has it open.
      }
    }
    try {
      await Directory('${d.file}.pieces').delete(recursive: true);
    } on FileSystemException {
      // Never had pieces.
    }
  }

  void _tick() {
    if (active.isEmpty) return;
    for (final d in active) {
      d.speed = d.speed * 0.6 + (d.received - d._seen) * 0.4;
      d._seen = d.received;
    }
    if (++_ticks % 5 == 0) save();
    notifyListeners();
  }

  Future<void> _run(_Job job) async {
    final d = job.item;
    d._seen = d.received;
    try {
      var address = d.url;
      if (d.kind == 'torrent') {
        address = await (await Torrents.shared)?.open(d.url, file: d.fileIdx) ?? (throw _Gone());
      }
      await File(d.file).parent.create(recursive: true);
      if (d.inPieces) {
        await _runPieces(job, address);
        if (job.stopped) return;
        d
          ..state = DownloadState.done
          ..total = d.received
          ..speed = 0;
        return;
      }
      final part = File('${d.file}.part');
      if (d.parts.isEmpty || !await part.exists()) await _plan(job, address, part);
      await Future.wait([
        for (final p in d.parts)
          if (p[1] < 0 || p[2] < p[1] - p[0] + 1) _fetch(job, address, part, p),
      ]);
      if (job.stopped) return;
      await part.rename(d.file);
      d
        ..state = DownloadState.done
        ..received = d.total = max(d.total, d.received)
        ..speed = 0;
    } on _Stopped {
      return;
    } on _Gone {
      d.state = DownloadState.failed;
      d.error = 'The link stopped working. Remove this and choose the stream again.';
    } on _Refused catch (e) {
      d.state = DownloadState.failed;
      d.error = e.message;
    } on Object {
      if (job.stopped) return;
      d.state = DownloadState.failed;
      d.error = 'The host stopped answering. Try again later.';
    } finally {
      if (_jobs[d.id] == job) _jobs.remove(d.id);
      d.speed = 0;
      save();
      pump();
    }
  }

  HttpClient _client(_Job job) {
    final c = HttpClient()
      ..connectionTimeout = _idle
      ..userAgent = 'libmpv';
    job.clients.add(c);
    return c;
  }

  // How big the film is, and whether the host sends parts of it, decide how it's split.
  Future<void> _plan(_Job job, String address, File part) async {
    final d = job.item;
    final http = _client(job);
    final request = await http.getUrl(Uri.parse(address));
    d.headers.forEach(request.headers.set);
    request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-0');
    final response = await request.close().timeout(_idle);
    await response.drain<void>().catchError((_) {});
    if (const {401, 403, 404, 410}.contains(response.statusCode)) throw _Gone();
    final range = response.headers.value(HttpHeaders.contentRangeHeader) ?? '';
    final total = int.tryParse(range.split('/').last) ?? response.contentLength;
    d.ranges = response.statusCode == 206 && total > 0;
    d.total = max(total, 0);
    d.received = 0;
    final pieces = d.ranges ? max(1, min(boost, d.total ~/ _minPart)) : 1;
    final size = d.ranges ? (d.total / pieces).ceil() : 0;
    d.parts = [
      if (d.ranges)
        for (var i = 0; i < pieces; i++) [i * size, min(d.total, (i + 1) * size) - 1, 0]
      else
        [0, -1, 0],
    ];
    final raf = await part.open(mode: FileMode.write);
    if (d.ranges) await raf.truncate(d.total);
    await raf.close();
  }

  Future<void> _fetch(_Job job, String address, File part, List<int> p) async {
    final d = job.item;
    for (var attempt = 1; ; attempt++) {
      if (job.stopped) throw _Stopped();
      final from = p[0] + p[2];
      final http = _client(job);
      RandomAccessFile? raf;
      try {
        final request = await http.getUrl(Uri.parse(address));
        d.headers.forEach(request.headers.set);
        if (d.ranges) request.headers.set(HttpHeaders.rangeHeader, 'bytes=$from-${p[1]}');
        final response = await request.close().timeout(_idle);
        if (const {401, 403, 404, 410}.contains(response.statusCode)) throw _Gone();
        if (d.ranges && response.statusCode != 206) throw const HttpException('No parts');
        if (!d.ranges) {
          // Without parts, a retry starts again from the beginning.
          d.received -= p[2];
          p[2] = 0;
        }
        raf = await part.open(mode: FileMode.append);
        await raf.setPosition(d.ranges ? from : 0);
        await for (final chunk in response.timeout(_idle)) {
          if (job.stopped) throw _Stopped();
          await _limiter.take(chunk.length);
          await raf.writeFrom(chunk);
          p[2] += chunk.length;
          d.received += chunk.length;
        }
        if (!d.ranges) d.total = d.received;
        return;
      } on _Stopped {
        rethrow;
      } on _Gone {
        rethrow;
      } on Object {
        if (job.stopped) throw _Stopped();
        if (attempt >= _tries) rethrow;
        await Future<void>.delayed(Duration(seconds: 2 << attempt));
      } finally {
        await raf?.close();
        http.close(force: true);
        job.clients.remove(http);
      }
    }
  }

  // HLS and DASH: every piece of the picture, and of the sound when it's separate, several at a
  // time, then joined in order into one file each.
  Future<void> _runPieces(_Job job, String address) async {
    final d = job.item;
    Future<String> fetch(String url) => fetchText(url, d.headers);
    final Plan plan;
    try {
      plan = d.kind == 'hls'
          ? await planHls(address, fetch, language: language)
          : await planDash(address, fetch, language: language);
    } on PlaylistError catch (e) {
      throw _Refused(e.message);
    }
    final base = d.file.replaceFirst(RegExp(r'\.[a-z0-9]+$'), '');
    d.file = '$base.${plan.video.type}';
    d.audio = plan.audio == null ? null : '$base.sound.${plan.audio!.type}';
    final folder = Directory('$base.pieces');
    await folder.create(recursive: true);
    final tracks = [('v', plan.video), if (plan.audio != null) ('a', plan.audio!)];
    final wanted = <(String, Piece)>[
      for (final (tag, track) in tracks) ...[
        if (track.start != null) ('$tag-start', track.start!),
        for (final (i, p) in track.pieces.indexed) ('$tag-$i', p),
      ],
    ];
    d.pieces = wanted.length;
    final missing = <(String, Piece)>[];
    var done = 0;
    for (final w in wanted) {
      final f = File('${folder.path}/${w.$1}');
      if (await f.exists()) {
        done++;
      } else {
        missing.add(w);
      }
    }
    d.piecesDone = done;
    final keys = <String, Future<Uint8List>>{};
    var next = 0;
    Future<void> worker() async {
      while (next < missing.length) {
        if (job.stopped) throw _Stopped();
        final (name, piece) = missing[next++];
        final bytes = await _piece(job, piece, keys);
        final into = File('${folder.path}/$name.tmp');
        await into.writeAsBytes(bytes, flush: true);
        await into.rename('${folder.path}/$name');
        d.piecesDone++;
        d.total = d.piecesDone > 0 ? d.received * d.pieces ~/ d.piecesDone : 0;
      }
    }

    await Future.wait([for (var i = 0; i < max(1, boost); i++) worker()]);
    for (final (tag, track) in tracks) {
      final out = await File(tag == 'v' ? d.file : d.audio!).open(mode: FileMode.write);
      try {
        for (final name in [
          if (track.start != null) '$tag-start',
          for (var i = 0; i < track.pieces.length; i++) '$tag-$i',
        ]) {
          await out.writeFrom(await File('${folder.path}/$name').readAsBytes());
        }
      } finally {
        await out.close();
      }
    }
    await folder.delete(recursive: true);
  }

  Future<Uint8List> _piece(_Job job, Piece piece, Map<String, Future<Uint8List>> keys) async {
    final d = job.item;
    for (var attempt = 1; ; attempt++) {
      if (job.stopped) throw _Stopped();
      try {
        var bytes = await _bytes(job, piece.url, piece.from, piece.to, count: true);
        if (piece.key != null) {
          // Only a key that arrived is kept: a failed fetch is tried again with the next attempt
          // instead of failing every piece after it.
          final fetching = keys[piece.key!] ??= _bytes(job, piece.key!, null, null);
          final Uint8List key;
          try {
            key = await fetching;
          } on Object {
            if (identical(keys[piece.key!], fetching)) keys.remove(piece.key!);
            rethrow;
          }
          if (key.length != 16) throw const PlaylistError('The stream’s key isn’t one this can use.');
          bytes = decrypt(bytes, key, piece.iv!);
        }
        return bytes;
      } on _Stopped {
        rethrow;
      } on _Gone {
        rethrow;
      } on Object {
        if (job.stopped) throw _Stopped();
        if (attempt >= _tries) rethrow;
        await Future<void>.delayed(Duration(seconds: 2 << attempt));
        d.error = '';
      }
    }
  }

  Future<Uint8List> _bytes(_Job job, String url, int? from, int? to, {bool count = false}) async {
    final d = job.item;
    final http = _client(job);
    try {
      final request = await http.getUrl(Uri.parse(url));
      d.headers.forEach(request.headers.set);
      if (from != null) request.headers.set(HttpHeaders.rangeHeader, 'bytes=$from-$to');
      final response = await request.close().timeout(_idle);
      if (const {401, 403, 404, 410}.contains(response.statusCode)) throw _Gone();
      if (response.statusCode >= 400) throw HttpException('${response.statusCode}');
      final buffer = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(_idle)) {
        if (job.stopped) throw _Stopped();
        await _limiter.take(chunk.length);
        buffer.add(chunk);
        if (count) d.received += chunk.length;
      }
      return buffer.takeBytes();
    } finally {
      http.close(force: true);
      job.clients.remove(http);
    }
  }

  @override
  void dispose() {
    _ticker.cancel();
    for (final job in _jobs.values) {
      job.stop();
    }
    save();
    super.dispose();
  }
}

// "1.2 GB", for sizes and speeds.
String bytes(num n) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = n.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  return '${value >= 100 || unit == 0 ? value.round() : value.toStringAsFixed(1)} ${units[unit]}';
}

String timeLeft(Duration d) {
  if (d.inHours > 0) return '${d.inHours} h ${d.inMinutes % 60} min left';
  if (d.inMinutes > 0) return '${d.inMinutes} min left';
  return '${d.inSeconds} s left';
}

// A phone has no file manager to point at; the page doesn't offer it there.
Future<void> showInFolder(String path) => Platform.isAndroid || Platform.isIOS
    ? Future<void>.value()
    : Platform.isWindows
    ? Process.start('explorer.exe', ['/select,', path], mode: ProcessStartMode.detached)
    : Platform.isMacOS
    ? Process.start('open', ['-R', path], mode: ProcessStartMode.detached)
    : Process.start('xdg-open', [File(path).parent.path], mode: ProcessStartMode.detached);
