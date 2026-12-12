// Images, saved to disk after their first download, and the site's .media frame: space
// reserved, a faint fill, then a 200ms fade in.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart' show SliverMultiBoxAdaptorParentData;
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
  // Downloads wait in one queue, [_atOnce] at a time: a page's main pictures first (its hero,
  // [Picture.eager]), then those actually on screen, then the rest built but out of sight (a
  // shelf's cards past the window's edge, a page's lower part), the one asked first going first
  // among equals. Where each stands is looked at as a download finishes, so one scrolled into
  // view moves up and one scrolled away waits.
  static const _atOnce = 8;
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
  ImageStreamCompleter loadImage(NetPicture key, ImageDecoderCallback decode) =>
      MultiFrameImageStreamCompleter(codec: _load(decode), scale: 1);

  Future<ui.Codec> _load(ImageDecoderCallback decode) async {
    _trimmed ??= Future<void>.delayed(const Duration(seconds: 20), () => _trim(app.imageCache));
    final name = sha1.convert(utf8.encode(url)).toString();
    final file = File('${app.imageCache.path}/$name');
    if (await file.exists()) {
      try {
        return await _decode(decode, await file.readAsBytes());
      } on Object {
        // A saved copy that won't open (damaged on disk) would leave the frame empty for good:
        // it goes, and the picture is fetched again.
        await file.delete().catchError((Object _) => file);
      }
    }
    var job = _jobs[url];
    if (job == null) {
      job = _jobs[url] = _Job(url);
      job.bytes = _inTurn(job, () => _fetch(file)).whenComplete(() => _jobs.remove(url));
    }
    try {
      return await _decode(decode, await job.bytes);
    } on Object {
      // Nor is one that came broken kept, so the next try fetches it again.
      await file.delete().catchError((Object _) => file);
      rethrow;
    }
  }

  static Future<ui.Codec> _decode(ImageDecoderCallback decode, Uint8List bytes) async =>
      decode(await ui.ImmutableBuffer.fromUint8List(bytes));

  static Future<Uint8List> _inTurn(_Job job, Future<Uint8List> Function() work) async {
    _queued.add(job);
    _pump();
    await job.go.future;
    try {
      return await work();
    } finally {
      _running--;
      _pump();
    }
  }

  static void _pump() {
    while (_running < _atOnce && _queued.isNotEmpty) {
      final next = _queued.removeAt(
        nextInQueue([for (final j in _queued) (rank: j.rank, stamp: j.stamp)]),
      );
      _running++;
      next.go.complete();
    }
  }

  // Which waiting download goes next: the lowest [_Job.rank] (eager, on screen, built, not
  // shown), and of those the one asked for first.
  @visibleForTesting
  static int nextInQueue(List<({int rank, int stamp})> waiting) {
    var best = 0;
    for (var i = 1; i < waiting.length; i++) {
      final a = waiting[i], b = waiting[best];
      if (a.rank != b.rank ? a.rank < b.rank : a.stamp < b.stamp) best = i;
    }
    return best;
  }

  // The frames showing each picture now (Picture), asked at each turn whether they're on screen.
  static final _frames = <String, Set<_PictureState>>{};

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

  // Whether [address] is on Watcher's service at [service]: its scheme, host and port, with no
  // name or password before the host.
  @visibleForTesting
  static bool fromService(String address, String service) {
    final a = Uri.tryParse(address), s = Uri.tryParse(service);
    if (a == null || s == null || a.userInfo.isNotEmpty || a.host.isEmpty) return false;
    return a.scheme == s.scheme && a.host == s.host && a.port == s.port;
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
    if (!fromService(address, app.api.address)) {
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
    // The session goes only to Watcher's own service: the same scheme, host and port exactly,
    // not any address that merely starts the same ("https://api.abhiman.dev.example").
    if (fromService(address, app.api.address)) {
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

// One picture being downloaded, shared by every frame showing it: when it was first asked for,
// which with where its frames are decides its place in the queue.
class _Job {
  _Job(this.url) : stamp = ++NetPicture._stamps;

  final String url;
  final int stamp;
  final go = Completer<void>();
  late final Future<Uint8List> bytes;

  // 0 for a page's main picture, 1 on screen, 2 built but out of sight, 3 in no frame now (its
  // page gone while it waited).
  int get rank {
    final frames = NetPicture._frames[url];
    if (frames == null || frames.isEmpty) return 3;
    var best = 2;
    for (final f in frames) {
      if (f.widget.eager) return 0;
      if (best > 1 && f.onScreen) best = 1;
    }
    return best;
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
  void initState() {
    super.initState();
    (NetPicture._frames[widget.url] ??= {}).add(this);
  }

  @override
  void didUpdateWidget(Picture old) {
    super.didUpdateWidget(old);
    if (old.url != widget.url) {
      again?.cancel();
      attempt = 0;
      _leave(old.url);
      (NetPicture._frames[widget.url] ??= {}).add(this);
    }
  }

  void _leave(String url) {
    final frames = NetPicture._frames[url];
    if (frames == null) return;
    frames.remove(this);
    if (frames.isEmpty) NetPicture._frames.remove(url);
  }

  @override
  void dispose() {
    again?.cancel();
    _leave(widget.url);
    super.dispose();
  }

  // Whether any of its frame is inside the window now (laid out, and not scrolled or slid away).
  bool get onScreen {
    if (!mounted) return false;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return false;
    for (RenderObject? o = box; o != null; o = o.parent) {
      if (o is RenderBox && !o.hasSize) return false;
      // In a list, not placed yet.
      if (o.parentData case SliverMultiBoxAdaptorParentData(layoutOffset: null)) return false;
    }
    // Measured in the app's own space, the Overlay's, which a smaller or larger display size
    // scales on screen, against the Overlay's own size there.
    final root = Overlay.maybeOf(context)?.context.findRenderObject();
    if (root is! RenderBox || !root.hasSize) return false;
    final at = MatrixUtils.transformRect(box.getTransformTo(root), Offset.zero & box.size);
    return at.overlaps(Offset.zero & root.size);
  }

  ImageProvider get _image =>
      ResizeImage.resizeIfNeeded(widget.decodeWidth, null, NetPicture(widget.url));

  void failed() {
    if (attempt >= 3 || again?.isActive == true) return;
    again = Timer(Duration(seconds: 10 * (attempt + 1)), () {
      if (!mounted) return;
      // The image cache keeps a picture that failed as it was: it goes, so this try loads it
      // afresh rather than being handed the failure again.
      unawaited(_image.evict());
      setState(() => attempt++);
    });
  }

  @override
  Widget build(BuildContext context) {
    final image = Image(
      key: ValueKey(attempt),
      image: _image,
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
