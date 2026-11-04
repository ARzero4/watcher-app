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
    ..maxConnectionsPerHost = 6;
  static const _wait = Duration(seconds: 30);
  // One download per picture at a time: the same poster at two sizes is two images to Flutter,
  // but one file here.
  static final _fetching = <String, Future<Uint8List>>{};
  static var _parts = 0;
  // Pictures are saved as they're shown and kept under [_cacheLimit], the oldest saved going
  // first: checked once each run and after every [_trimEvery] new ones.
  static Future<void>? _trimmed;
  static const _cacheLimit = 300 * 1024 * 1024;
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
    final Uint8List bytes;
    if (await file.exists()) {
      bytes = await file.readAsBytes();
    } else {
      bytes = await (_fetching[url] ??= _fetch(file).whenComplete(() => _fetching.remove(url)));
    }
    return decode(await ui.ImmutableBuffer.fromUint8List(bytes));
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

// A frame at this shape. `decodeWidth` keeps memory down: images are decoded at about the
// size they're shown, not the size they're stored.
class Picture extends StatefulWidget {
  const Picture({
    super.key,
    required this.url,
    required this.aspect,
    this.decodeWidth,
    this.eager = false,
  });

  final String url;
  final double aspect;
  final int? decodeWidth;
  final bool eager;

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
  Widget build(BuildContext context) => AspectRatio(
    aspectRatio: widget.aspect,
    child: ClipRRect(
      borderRadius: BorderRadius.circular(2),
      child: Stack(
        fit: StackFit.expand,
        children: [
          const ColoredBox(color: Color.fromRGBO(255, 255, 255, 0.04)),
          Image(
            key: ValueKey(attempt),
            image: ResizeImage.resizeIfNeeded(widget.decodeWidth, null, NetPicture(widget.url)),
            fit: BoxFit.cover,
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
          ),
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
