// Films saved to this device: a queue that downloads a few at a time, each in several parts at
// once ("boost"), with a speed limit, and picks up where it stopped after a restart.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../data/safe_write.dart' show diskFull, writeSafely;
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
  // The sound language an HLS or DASH download was first planned with. A resumed one keeps it,
  // so its sound never mixes pieces of two tracks after the player's setting changes.
  String? language;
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
  // Where an HLS or DASH download keeps its pieces until they're joined: its own, by its ID, as
  // two downloads can share a name once one's ending changes.
  String get piecesFolder => '${file.replaceFirst(RegExp(r'\.[a-z0-9]+$'), '')}.$id.pieces';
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
    'language': language,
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
        ..language = j['language'] as String?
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

// Why a download couldn't be added, said to the viewer.
class DownloadProblem implements Exception {
  const DownloadProblem(this.message);

  final String message;

  @override
  String toString() => message;
}

// What to say when the films' folder can't be written to.
String _cantWrite(Object e) => e is FileSystemException && diskFull(e)
    ? 'This device is out of space. Free up some room and try again.'
    : 'The download folder can’t be written to. Check it’s there, or choose another in the download settings.';

// A file or folder name every system takes: no marks they refuse, no dots or spaces at the end
// (Windows drops them, and ".." means the folder above), and none of the names Windows keeps
// for devices, such as CON or COM1, even before an ending.
String safeName(String text) {
  final name = text
      .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '')
      .trim()
      .replaceFirst(RegExp(r'[. ]+$'), '');
  if (name.isEmpty) return 'Untitled';
  final device = RegExp(r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])$', caseSensitive: false);
  return device.hasMatch(name.split('.').first.trim()) ? '_$name' : name;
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
  // Done once the job has let go of every file it had open.
  final settled = Completer<void>();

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
      // One at a time: a damaged item is skipped, and the rest kept.
      for (final j in (saved['items'] as List? ?? const [])) {
        try {
          items.add(Download.fromJson(j as Map<String, dynamic>));
        } on Object {
          // Left out.
        }
      }
      final settings = (saved['settings'] as Map? ?? const {}).cast<String, Object?>();
      if (settings['boost'] case final int n) boost = n;
      if (settings['atOnce'] case final int n) atOnce = n;
      if (settings['limit'] case final int n) limit = n;
      if (settings['folder'] case final String f) folder = f;
      if (settings['wifiOnly'] case final bool w) wifiOnly = w;
    } on Object {
      // Nothing saved yet, or a damaged list: start again rather than refuse to open.
    }
    _limiter.perSecond = limit;
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
    scheduleMicrotask(pump);
  }

  final File file;
  List<Download> items = [];
  int boost = 4;
  int atOnce = 3;
  int limit = 0;
  String folder = '';
  // Phones: downloads wait for Wi-Fi unless this is turned off. The phone reports the
  // connection through setNetwork; anywhere else it's never asked, so nothing waits. A phone
  // starts as off Wi-Fi, so nothing queued starts on mobile data before its first report.
  bool wifiOnly = true;
  bool onWifi = !Platform.isAndroid;
  final _jobs = <String, _Job>{};
  // Downloads whose job hasn't finished winding down, stopped or not.
  final _unsettled = <String, _Job>{};
  // Copies being added (see _keyOf), so a second tap doesn't add the same one twice.
  final _adding = <String>{};
  final _limiter = _Limiter();
  int _lastId = 0;
  // Torrent downloads' addresses at the helper, which keeps each film until it's let go.
  final _kept = <String, String>{};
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

  // A full disk or a locked file leaves the list in memory: downloads carry on regardless.
  void save() {
    writeSafely(
      file,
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

  // A season pack is one torrent for every episode, told apart by the file inside it, so a copy
  // is its address, its file and its episode together.
  static String _keyOf(String url, int? fileIdx, String? ep) =>
      '$url\n${fileIdx ?? ''}\n${ep ?? ''}';

  bool has(s.Stream stream, {String? ep}) {
    final key = _keyOf(stream.url, stream.fileIdx, ep);
    return _adding.contains(key) ||
        items.any(
          (d) => _keyOf(d.url, d.fileIdx, d.ep) == key && d.state != DownloadState.failed,
        );
  }

  Future<void> add({
    required String slug,
    required String title,
    required s.Stream stream,
    String? ep,
    int? year,
    // How many seasons the series has: one folder for a single season, a folder for each when
    // there are more.
    int? seasons,
  }) async {
    if (has(stream, ep: ep)) return;
    final key = _keyOf(stream.url, stream.fileIdx, ep);
    // The same copy added again after it failed takes the failed one's place (and its name),
    // rather than sitting beside it.
    for (final old in items.where((d) => _keyOf(d.url, d.fileIdx, d.ep) == key).toList()) {
      await remove(old);
    }
    if (has(stream, ep: ep)) return;
    const clean = safeName;
    final name = [
      title,
      if (ep != null)
        () {
          final [season, episode] = ep.split(':');
          return 'S${season.padLeft(2, '0')}E${episode.padLeft(2, '0')}';
        }()
      else if (year != null)
        '($year)',
    ].join(' ');
    final hint = (stream.filename ?? Uri.tryParse(stream.url)?.path ?? '').toLowerCase();
    final found = RegExp(r'\.([a-z0-9]{2,4})$').firstMatch(hint)?[1];
    final type = found != null && _videoTypes.contains(found) ? found : 'mkv';
    _adding.add(key);
    final sep = Platform.pathSeparator;
    String into;
    try {
      into = await place;
      // A series keeps its episodes together: Show/Season 2/Show S02E05.mkv, or Show/... when
      // it has one season.
      if (ep != null) {
        into = '$into$sep${clean(title)}';
        if ((seasons ?? 1) > 1) into = '$into${sep}Season ${ep.split(':').first}';
        await Directory(into).create(recursive: true);
      }
    } on Object catch (e) {
      throw DownloadProblem(_cantWrite(e));
    } finally {
      _adding.remove(key);
    }
    final base = clean(name);
    var path = '$into$sep$base.$type';
    for (var n = 2; _taken(path); n++) {
      path = '$into$sep$base ($n).$type';
    }
    // By the clock, and never the same twice, even for a season added in one go.
    _lastId = max(_lastId + 1, DateTime.now().microsecondsSinceEpoch);
    items.add(
      Download(
        id: '$_lastId',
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

  // A name another download will write, or a file already there (one kept after its download
  // was removed, or anyone else's).
  bool _taken(String path, [Download? mine]) =>
      items.any((d) => d != mine && (d.file == path || d.audio == path)) ||
      File(path).existsSync();

  void pump() {
    if (!mayDownload) {
      notifyListeners();
      return;
    }
    for (final d in waiting.toList()) {
      if (active.length >= atOnce) break;
      // Paused and resumed quickly, the old job may still be writing: the new one waits for it,
      // and starts when it settles.
      if (_unsettled.containsKey(d.id)) continue;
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
    // A job paused a moment ago may still be winding down too.
    final running = _unsettled[d.id]?..stop();
    _letGo(d);
    items.remove(d);
    save();
    notifyListeners();
    pump();
    if (!deleteFile) return;
    // Windows won't delete a file that's still open, so the job lets go of its parts first. One
    // stuck waiting on a host is given a few seconds, then the files are tried anyway.
    await running?.settled.future.timeout(const Duration(seconds: 10), onTimeout: () {});
    await deleteFiles(d);
  }

  // Tells the torrent helper a download no longer needs its film, so it can delete it.
  void _letGo(Download d) {
    final at = _kept.remove(d.id);
    if (at != null) unawaited(Torrents.shared.then((t) => t?.close(at)));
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
      await Directory(d.piecesFolder).delete(recursive: true);
    } on FileSystemException {
      // Never had pieces.
    }
    // An episode's season and show folders go with their last episode. Only empty ones are
    // removed, so nothing else in them is ever touched.
    if (d.ep != null) {
      var folder = File(d.file).parent;
      for (var up = 0; up < 2; up++) {
        try {
          await folder.delete();
        } on FileSystemException {
          break;
        }
        if (!folder.path.split(Platform.pathSeparator).last.startsWith('Season ')) break;
        folder = folder.parent;
      }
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
    _unsettled[d.id] = job;
    try {
      var address = d.url;
      if (d.kind == 'torrent') {
        // Kept by the helper through any film played meanwhile, until the download lets go.
        address =
            await (await Torrents.shared)?.open(d.url, file: d.fileIdx, keep: true) ??
            (throw _Gone());
        _kept[d.id] = address;
        if (job.stopped) throw _Stopped();
      }
      await File(d.file).parent.create(recursive: true);
      if (job.stopped) throw _Stopped();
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
      // Every part whole before the film is put in place: one that ended short would leave
      // zeros inside a film that looks finished.
      final got = d.parts.fold(0, (n, p) => n + p[2]);
      if (d.parts.any((p) => p[1] >= 0 && p[2] < p[1] - p[0] + 1) ||
          (d.ranges && got != d.total)) {
        throw const HttpException('A part is missing');
      }
      await part.rename(d.file);
      d
        ..state = DownloadState.done
        ..received = d.total = max(d.total, d.received)
        ..speed = 0;
    } on Object catch (e) {
      // A stopped job's last error is no news: it was paused or removed on purpose.
      if (job.stopped) return;
      d.state = DownloadState.failed;
      d.error = switch (e) {
        _Gone() => 'The link stopped working. Remove this and choose the stream again.',
        _Refused(:final message) => message,
        // A full disk or a folder that went (a drive taken out) isn't the host's doing, and
        // trying again wouldn't help.
        FileSystemException() => _cantWrite(e),
        _ => 'The host stopped answering. Try again later.',
      };
    } finally {
      // A paused torrent stays with the helper, to carry on; a finished or failed one goes.
      // (One removed while the helper was opening it goes too.)
      if (d.state == DownloadState.done ||
          d.state == DownloadState.failed ||
          !items.contains(d)) {
        _letGo(d);
      }
      if (_jobs[d.id] == job) _jobs.remove(d.id);
      if (_unsettled[d.id] == job) _unsettled.remove(d.id);
      job.settled.complete();
      d.speed = 0;
      save();
      pump();
    }
  }

  // A stopped job opens nothing new.
  HttpClient _client(_Job job) {
    if (job.stopped) throw _Stopped();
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
    // Only the headers are wanted. A host that ignores the range would send the whole film, so
    // the connection is cut rather than read.
    http.close(force: true);
    job.clients.remove(http);
    if (job.stopped) throw _Stopped();
    if (const {401, 403, 404, 410}.contains(response.statusCode)) throw _Gone();
    if (response.statusCode >= 400) throw HttpException('${response.statusCode}');
    // A part's total comes only from "bytes 0-0/total"; "*" or nothing means it isn't known,
    // and a film of unknown size is fetched whole.
    final ranged = response.statusCode == 206;
    final range = response.headers.value(HttpHeaders.contentRangeHeader) ?? '';
    final total = ranged ? int.tryParse(range.split('/').last) ?? -1 : response.contentLength;
    d.ranges = ranged && total > 0;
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
        // Only the part asked for is written where it belongs: a whole film, a different part
        // or an error page in its place would make a broken film that looks finished.
        if (d.ranges) {
          final range = response.headers.value(HttpHeaders.contentRangeHeader) ?? '';
          if (response.statusCode != 206 || !range.startsWith('bytes $from-')) {
            throw const HttpException('No parts');
          }
        } else if (response.statusCode != 200) {
          throw HttpException('${response.statusCode}');
        }
        _refuseWebPage(response);
        if (!d.ranges) {
          // Without parts, a retry starts again from the beginning, on an emptied file.
          d.received -= p[2];
          p[2] = 0;
        }
        raf = await part.open(mode: d.ranges ? FileMode.append : FileMode.write);
        await raf.setPosition(d.ranges ? from : 0);
        final length = p[1] - p[0] + 1;
        await for (var chunk in response.timeout(_idle)) {
          if (job.stopped) throw _Stopped();
          // Nothing past the part's end, which is the next part's.
          if (d.ranges && chunk.length > length - p[2]) chunk = chunk.sublist(0, length - p[2]);
          await _limiter.take(chunk.length);
          await raf.writeFrom(chunk);
          p[2] += chunk.length;
          d.received += chunk.length;
          if (d.ranges && p[2] >= length) break;
        }
        if (d.ranges && p[2] < length) {
          // The host closed the part early. What arrived is kept, and the rest asked for at
          // once; only an answer that brought nothing counts as a failed try.
          if (p[0] + p[2] > from) attempt = 0;
          throw const HttpException('The part ended early');
        }
        if (!d.ranges && response.contentLength > 0 && p[2] < response.contentLength) {
          throw const HttpException('The film ended early');
        }
        if (!d.ranges) d.total = d.received;
        return;
      } on _Stopped {
        rethrow;
      } on _Gone {
        rethrow;
      } on _Refused {
        rethrow;
      } on FileSystemException {
        // The disk, not the host: trying again wouldn't help.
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
    Future<Fetched> fetch(String url) => fetchText(url, d.headers);
    // The sound chosen the first time is the one a resumed download carries on with.
    final speaks = d.language ??= language;
    final Plan plan;
    try {
      plan = d.kind == 'hls'
          ? await planHls(address, fetch, language: speaks)
          : await planDash(address, fetch, language: speaks);
    } on PlaylistError catch (e) {
      throw _Refused(e.message);
    }
    final base = d.file.replaceFirst(RegExp(r'\.[a-z0-9]+$'), '');
    final named = '$base.${plan.video.type}';
    if (d.file != named) {
      // The first time, the ending changes from the .mkv it was added as, so the name is
      // checked again: two downloads mustn't write one file, or over one that was kept.
      String sound(String to) => '$to.sound.${plan.audio?.type}';
      bool taken(String to) =>
          _taken('$to.${plan.video.type}', d) || plan.audio != null && _taken(sound(to), d);
      var to = base;
      for (var n = 2; taken(to); n++) {
        to = '$base ($n)';
      }
      d.file = '$to.${plan.video.type}';
      d.audio = plan.audio == null ? null : sound(to);
      save();
    } else {
      d.audio = plan.audio == null ? null : '$base.sound.${plan.audio!.type}';
    }
    final folder = Directory(d.piecesFolder);
    final tracks = [('v', plan.video), if (plan.audio != null) ('a', plan.audio!)];
    // What the pieces are of, noted beside them. A resumed download whose stream now plans
    // differently (another picture chosen, the host's list changed) starts its pieces again
    // rather than joining pieces of two plans.
    final fingerprint = [
      for (final (tag, track) in tracks)
        '$tag ${Uri.parse(track.pieces.first.url).path} ${track.pieces.length} ${track.start != null}',
    ].join('\n');
    final note = File('${folder.path}/plan');
    if (await folder.exists() &&
        (!await note.exists() || await note.readAsString() != fingerprint)) {
      await folder.delete(recursive: true);
      d.received = 0;
    }
    await folder.create(recursive: true);
    await note.writeAsString(fingerprint, flush: true);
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
        final into = File('${folder.path}/$name.tmp');
        if (piece.key == null) {
          await _pieceToFile(job, piece, into);
        } else {
          await into.writeAsBytes(await _piece(job, piece, keys), flush: true);
        }
        await into.rename('${folder.path}/$name');
        d.piecesDone++;
        d.total = d.piecesDone > 0 ? d.received * d.pieces ~/ d.piecesDone : 0;
      }
    }

    await Future.wait([for (var i = 0; i < max(1, boost); i++) worker()]);
    for (final (tag, track) in tracks) {
      final names = [
        if (track.start != null) '$tag-start',
        for (var i = 0; i < track.pieces.length; i++) '$tag-$i',
      ];
      final target = File(tag == 'v' ? d.file : d.audio!);
      if (names.length == 1) {
        // A track that's one whole file is moved into place, not copied.
        await File('${folder.path}/${names.single}').rename(target.path);
        continue;
      }
      // Read piece by piece as it's written, so nothing large is held in memory.
      final out = target.openWrite();
      try {
        for (final name in names) {
          await out.addStream(File('${folder.path}/$name').openRead());
        }
      } finally {
        await out.close();
      }
    }
    // The film is whole by now: a pieces folder that won't go (a scan holding it) is left
    // behind rather than failing a finished download.
    try {
      await folder.delete(recursive: true);
    } on FileSystemException {
      // Removing the download clears it later.
    }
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
      } on _Refused {
        rethrow;
      } on FileSystemException {
        rethrow;
      } on Object {
        if (job.stopped) throw _Stopped();
        if (attempt >= _tries) rethrow;
        await Future<void>.delayed(Duration(seconds: 2 << attempt));
        d.error = '';
      }
    }
  }

  // A piece with nothing to decrypt goes to its file as it arrives, so a DASH track that is one
  // whole file (gigabytes) is never held in memory. One cut off carries on from what the file
  // already has, when the host sends parts.
  Future<void> _pieceToFile(_Job job, Piece piece, File into) async {
    final d = job.item;
    for (var attempt = 1; ; attempt++) {
      if (job.stopped) throw _Stopped();
      final http = _client(job);
      RandomAccessFile? raf;
      try {
        var have = await into.exists() ? await into.length() : 0;
        final from = (piece.from ?? 0) + have;
        final request = await http.getUrl(Uri.parse(piece.url));
        d.headers.forEach(request.headers.set);
        if (piece.from != null || have > 0) {
          request.headers.set(HttpHeaders.rangeHeader, 'bytes=$from-${piece.to ?? ''}');
        }
        final response = await request.close().timeout(_idle);
        if (const {401, 403, 404, 410}.contains(response.statusCode)) throw _Gone();
        if (response.statusCode >= 400) throw HttpException('${response.statusCode}');
        _refuseWebPage(response);
        final range = response.headers.value(HttpHeaders.contentRangeHeader) ?? '';
        if (response.statusCode == 206) {
          // Only the bytes asked for are written where they belong.
          if (!range.startsWith('bytes $from-')) throw const HttpException('Wrong part');
        } else if (piece.from != null) {
          // A whole file in place of a piece of it.
          throw const HttpException('No parts');
        } else if (have > 0) {
          // No parts from this host: the piece starts again from its beginning.
          d.received -= have;
          have = 0;
        }
        raf = await into.open(mode: have > 0 ? FileMode.append : FileMode.write);
        var got = 0;
        await for (final chunk in response.timeout(_idle)) {
          if (job.stopped) throw _Stopped();
          await _limiter.take(chunk.length);
          await raf.writeFrom(chunk);
          got += chunk.length;
          d.received += chunk.length;
        }
        final expected = piece.to != null ? piece.to! - from + 1 : response.contentLength;
        if (expected > 0 && got < expected) {
          // Cut off: what arrived is kept, and a try that brought something isn't a failed one.
          if (got > 0) attempt = 0;
          throw const HttpException('The piece ended early');
        }
        return;
      } on _Stopped {
        rethrow;
      } on _Gone {
        rethrow;
      } on _Refused {
        rethrow;
      } on FileSystemException {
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

  // A sign-in or error page in place of the film would be saved as video that never plays.
  static void _refuseWebPage(HttpClientResponse response) {
    if (response.headers.contentType?.mimeType == 'text/html') {
      throw const _Refused('The host sent a web page, not the film. Choose another stream.');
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
      _refuseWebPage(response);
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
