// Images, saved to disk after their first download, and the site's .media frame: space
// reserved, a faint fill, then a 200ms fade in.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../app.dart';
import 'tokens.dart';

@immutable
class NetPicture extends ImageProvider<NetPicture> {
  const NetPicture(this.url);

  final String url;

  // A picture host that stops answering mustn't leave a frame waiting for ever.
  static final _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 15)
    ..idleTimeout = const Duration(seconds: 15)
    // A screen of posters is a few connections kept open, not a hundred at once.
    ..maxConnectionsPerHost = _atOnce;
  static const _wait = Duration(seconds: 30);
  // One download per picture at a time: the same poster at two sizes is two images to Flutter,
  // but one file here.
  static final _jobs = <String, _Job>{};
  // Downloads wait in one queue, [_atOnce] at a time: those on screen first, the newest asked
  // first among them, so the screen being looked at loads before the backlog a fast scroll
  // leaves. One whose picture has left the screen waits behind them, and moves up again if it
  // comes back.
  static const _atOnce = 8;
  // How pictures have arrived this run (Settings, About: tap the version), to see where the time
  // goes on a real phone.
  static final timings = PictureTimings();
  static final _queued = <_Job>[];
  static var _running = 0;
  static var _stamps = 0;
  static var _parts = 0;
  // Pictures are saved as they're shown and kept under [_cacheLimit], the oldest saved going
  // first: checked once each run and after every [_trimEvery] new ones. Phones and TVs keep half
  // a computer's 300 MB; one that went is fetched again when it's needed.
  static Future<void>? _trimmed;
  static final _cacheLimit = (Platform.isAndroid || Platform.isIOS ? 150 : 300) * 1024 * 1024;
  static const _trimEvery = 200;
  static var _saved = 0;

  @override
  Future<NetPicture> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<NetPicture>(this);

  @override
  ImageStreamCompleter loadImage(NetPicture key, ImageDecoderCallback decode) {
    final watch = _Watch();
    return _Completer(_load(decode, watch), watch);
  }

  Future<ui.Codec> _load(ImageDecoderCallback decode, _Watch watch) async {
    _trimmed ??= Future<void>.delayed(const Duration(seconds: 20), () => _trim(app.imageCache));
    final name = sha1.convert(utf8.encode(url)).toString();
    final file = File('${app.imageCache.path}/$name');
    if (await file.exists()) {
      try {
        final codec = await _decode(decode, await file.readAsBytes());
        timings.saved++;
        return codec;
      } on Object {
        // A saved copy that won't open (damaged on disk) would leave the frame empty for good:
        // it goes, and the picture is fetched again.
        await file.delete().catchError((Object _) => file);
      }
    }
    var job = _jobs[url];
    if (job == null) {
      job = _jobs[url] = _Job();
      job.bytes = _inTurn(job, () => _fetch(file)).whenComplete(() => _jobs.remove(url));
    }
    watch.follow(job);
    try {
      return await _decode(decode, await job.bytes);
    } on Object {
      // Nor is one that came broken kept, so the next try fetches it again.
      await file.delete().catchError((Object _) => file);
      rethrow;
    }
  }

  static Future<ui.Codec> _decode(ImageDecoderCallback decode, Uint8List bytes) async {
    final decoding = DateTime.now();
    final codec = await decode(await ui.ImmutableBuffer.fromUint8List(bytes));
    timings.decoded(DateTime.now().difference(decoding));
    return codec;
  }

  static Future<Uint8List> _inTurn(_Job job, Future<Uint8List> Function() work) async {
    final queued = DateTime.now();
    _queued.add(job);
    _pump();
    await job.go.future;
    final fetching = DateTime.now();
    try {
      final bytes = await work();
      timings.fetched(
        fetching.difference(queued),
        DateTime.now().difference(fetching),
        bytes.length,
      );
      return bytes;
    } on Object {
      timings.failed++;
      rethrow;
    } finally {
      _running--;
      _pump();
    }
  }

  static void _pump() {
    while (_running < _atOnce && _queued.isNotEmpty) {
      final next = _queued.removeAt(
        nextInQueue([for (final j in _queued) (shown: j.wanting > 0, stamp: j.stamp)]),
      );
      _running++;
      next.go.complete();
    }
  }

  // Which waiting download goes next: one on screen before one that isn't, then the one asked
  // for most recently.
  @visibleForTesting
  static int nextInQueue(List<({bool shown, int stamp})> waiting) {
    var best = 0;
    for (var i = 1; i < waiting.length; i++) {
      final a = waiting[i], b = waiting[best];
      if (a.shown != b.shown ? a.shown : a.stamp > b.stamp) best = i;
    }
    return best;
  }

  // Opens a few connections to the service, their TLS done, before the first screen of posters
  // needs them.
  static Future<void> warm() async {
    await Future.wait([
      for (var i = 0; i < 4; i++)
        () async {
          try {
            final request = await _http.getUrl(Uri.parse('${app.api.address}/v1/health'));
            await (await request.close().timeout(_wait)).drain<void>();
          } on Object {
            // The posters open their own.
          }
        }(),
    ]);
  }

  // Pictures come only from Watcher's service, never from TMDB or anywhere else: the service
  // holds the master copy of each (/v1/picture), and this device keeps its own after that. A
  // picture is named by its TMDB address in the catalogue, which is turned into the service's,
  // and the saved copy keeps that name, so pictures saved before stay in use.
  static final _tmdb = RegExp(
    r'^https://image\.tmdb\.org/t/p/(w\d+)/([A-Za-z0-9]{10,40}\.(?:jpg|png))$',
  );

  Future<Uint8List> _fetch(File file) async {
    final tmdb = _tmdb.firstMatch(url);
    final address = tmdb == null ? url : '${app.api.address}/v1/picture/${tmdb[1]}/${tmdb[2]}';
    if (!address.startsWith('${app.api.address}/')) {
      throw StateError('Pictures come only from Watcher: $url');
    }
    final bytes = await _get(address, _wait);
    // Saved whole or not at all: half a picture would be shown broken from then on. Each
    // download writes a part of its own, so none is renamed while another still writes it.
    final part = File('${file.path}.${pid}_${_parts++}.part');
    try {
      await part.writeAsBytes(bytes, flush: true);
      await part.rename(file.path);
      if (++_saved % _trimEvery == 0) unawaited(_trim(app.imageCache));
    } on FileSystemException {
      // Shown anyway, and saved another time.
      await part.delete().catchError((Object _) => part);
    }
    return bytes;
  }

  static Future<Uint8List> _get(String address, Duration wait) async {
    final request = await _http.getUrl(Uri.parse(address)).timeout(wait);
    if (address.startsWith(app.api.address)) {
      request.headers.set('authorization', app.api.authHeader['authorization']!);
    }
    try {
      final response = await request.close().timeout(wait);
      if (response.statusCode != 200) {
        // Read off, so the connection is free for the next picture.
        await response.drain<void>().catchError((_) {});
        throw StateError('$address answered ${response.statusCode}');
      }
      return await consolidateHttpClientResponseBytes(response).timeout(wait);
    } on TimeoutException {
      request.abort();
      rethrow;
    }
  }

  // Keeps the saved pictures under [_cacheLimit], deleting the oldest saved first, and clears
  // parts left by a download that never finished.
  static Future<void> _trim(Directory folder) async {
    try {
      final old = DateTime.now().subtract(const Duration(hours: 1));
      final kept = <(File, FileStat)>[];
      var total = 0;
      await for (final f in folder.list()) {
        if (f is! File) continue;
        final stat = await f.stat();
        if (!f.path.endsWith('.part')) {
          kept.add((f, stat));
          total += stat.size;
        } else if (stat.modified.isBefore(old)) {
          await f.delete().catchError((Object _) => f);
        }
      }
      if (total <= _cacheLimit) return;
      kept.sort((a, b) => a.$2.modified.compareTo(b.$2.modified));
      for (final (f, stat) in kept) {
        if (total <= _cacheLimit * 0.9) break;
        await f.delete().catchError((Object _) => f);
        total -= stat.size;
      }
    } on FileSystemException {
      // Tried again next run.
    }
  }

  @override
  bool operator ==(Object other) => other is NetPicture && other.url == url;

  @override
  int get hashCode => url.hashCode;
}

// Counts and average times of pictures this run: from this device, fetched (time waiting in the
// queue, time on the wire, size), failed, and decoding.
class PictureTimings {
  int saved = 0, failed = 0, _fetched = 0, _decoded = 0, _bytes = 0;
  int _waitMs = 0, _wireMs = 0, _decodeMs = 0, _slowest = 0;

  void fetched(Duration wait, Duration wire, int bytes) {
    _fetched++;
    _waitMs += wait.inMilliseconds;
    _wireMs += wire.inMilliseconds;
    _bytes += bytes;
    if (wire.inMilliseconds > _slowest) _slowest = wire.inMilliseconds;
  }

  void decoded(Duration took) {
    _decoded++;
    _decodeMs += took.inMilliseconds;
  }

  String get summary {
    if (saved == 0 && _fetched == 0) return 'No pictures loaded yet';
    String avg(int ms, int n) => n == 0 ? '-' : '${(ms / n).round()} ms';
    final kb = _fetched == 0 ? 0 : (_bytes / _fetched / 1024).round();
    return '$saved from this device, $_fetched fetched ($kb KB each), $failed failed. '
        'Fetched: waiting ${avg(_waitMs, _fetched)}, on the wire ${avg(_wireMs, _fetched)}, '
        'slowest $_slowest ms. Decoding ${avg(_decodeMs, _decoded)}.';
  }
}

// One picture being downloaded, shared by every frame showing it: how many are on screen, and
// when it was last asked for, which decide its place in the queue.
class _Job {
  int wanting = 0;
  int stamp = 0;
  final go = Completer<void>();
  late final Future<Uint8List> bytes;
}

// Whether one frame's picture is on screen, told to the download it waits on.
class _Watch {
  _Job? _job;
  bool _shown = true;

  void follow(_Job job) {
    _job = job;
    if (_shown) _count(job, 1);
  }

  void shown(bool on) {
    if (_shown == on) return;
    _shown = on;
    final job = _job;
    if (job != null) _count(job, on ? 1 : -1);
  }

  static void _count(_Job job, int by) {
    job.wanting += by;
    if (by > 0) job.stamp = ++NetPicture._stamps;
  }
}

// The picture's stream, which says when no frame shows it any more, and when one does again.
class _Completer extends MultiFrameImageStreamCompleter {
  _Completer(Future<ui.Codec> codec, this.watch) : super(codec: codec, scale: 1) {
    addOnLastListenerRemovedCallback(() => watch.shown(false));
  }

  final _Watch watch;

  @override
  void addListener(ImageStreamListener listener) {
    watch.shown(true);
    super.addListener(listener);
  }
}

// A frame at this shape. `decodeWidth` keeps memory down: images are decoded at about the
// size they're shown, not the size they're stored.
class Picture extends StatefulWidget {
  const Picture({
    super.key,
    required this.url,
    required this.aspect,
    this.decodeWidth,
    this.eager = false,
    this.fill = false,
    this.alignment = Alignment.center,
  });

  final String url;
  final double aspect;
  final int? decodeWidth;
  final bool eager;
  // Covers whatever box it's given, edge to edge, with no frame (Home's hero across a window).
  final bool fill;
  // Which part of it stays in view when [fill] crops it.
  final Alignment alignment;

  @override
  State<Picture> createState() => _PictureState();
}

class _PictureState extends State<Picture> {
  // A picture that didn't arrive is asked for again a few times, a little later each time,
  // rather than leaving an empty frame for good.
  int attempt = 0;
  Timer? again;

  @override
  void didUpdateWidget(Picture old) {
    super.didUpdateWidget(old);
    if (old.url != widget.url) {
      again?.cancel();
      attempt = 0;
    }
  }

  @override
  void dispose() {
    again?.cancel();
    super.dispose();
  }

  void failed() {
    if (attempt >= 3 || again?.isActive == true) return;
    again = Timer(Duration(seconds: 10 * (attempt + 1)), () {
      if (mounted) setState(() => attempt++);
    });
  }

  @override
  Widget build(BuildContext context) {
    final image = Image(
      key: ValueKey(attempt),
      image: ResizeImage.resizeIfNeeded(widget.decodeWidth, null, NetPicture(widget.url)),
      fit: BoxFit.cover,
      alignment: widget.alignment,
      gaplessPlayback: true,
      errorBuilder: (_, _, _) {
        failed();
        return const SizedBox.shrink();
      },
      frameBuilder: (_, child, frame, sync) => sync || widget.eager
          ? child
          : AnimatedOpacity(
              opacity: frame == null ? 0 : 1,
              duration: const Duration(milliseconds: 200),
              curve: ease,
              child: child,
            ),
    );
    if (widget.fill) return SizedBox.expand(child: image);
    return AspectRatio(
      aspectRatio: widget.aspect,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(2),
        child: Stack(
          fit: StackFit.expand,
          children: [
            const ColoredBox(color: Color.fromRGBO(255, 255, 255, 0.04)),
            image,
            // A hairline edge so dark frames don't dissolve into the black page.
            DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(2),
                border: Border.all(color: const Color.fromRGBO(255, 255, 255, 0.08)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// CSS saturate().
ColorFilter saturate(double s) {
  final r = 0.213 - 0.213 * s, g = 0.715 - 0.715 * s, b = 0.072 - 0.072 * s;
  return ColorFilter.matrix([
    r + s,
    g,
    b,
    0,
    0,
    r,
    g + s,
    b,
    0,
    0,
    r,
    g,
    b + s,
    0,
    0,
    0,
    0,
    0,
    1,
    0,
  ]);
}

// Toned down: CSS saturate() at [saturation], then every colour scaled by [brightness], so the
// brightest it can be is white times [brightness] (a poster's glow behind text).
ColorFilter dimmed(double saturation, double brightness) {
  final s = saturation, k = brightness;
  final r = 0.213 - 0.213 * s, g = 0.715 - 0.715 * s, b = 0.072 - 0.072 * s;
  return ColorFilter.matrix([
    (r + s) * k,
    g * k,
    b * k,
    0,
    0,
    r * k,
    (g + s) * k,
    b * k,
    0,
    0,
    r * k,
    g * k,
    (b + s) * k,
    0,
    0,
    0,
    0,
    0,
    1,
    0,
  ]);
}
