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

  static final _http = HttpClient();

  @override
  Future<NetPicture> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<NetPicture>(this);

  @override
  ImageStreamCompleter loadImage(NetPicture key, ImageDecoderCallback decode) =>
      MultiFrameImageStreamCompleter(codec: _load(decode), scale: 1);

  Future<ui.Codec> _load(ImageDecoderCallback decode) async {
    final name = sha1.convert(utf8.encode(url)).toString();
    final file = File('${app.imageCache.path}/$name');
    Uint8List bytes;
    if (await file.exists()) {
      bytes = await file.readAsBytes();
    } else {
      final request = await _http.getUrl(Uri.parse(url));
      if (url.startsWith(app.api.address)) {
        request.headers.set('authorization', app.api.authHeader['authorization']!);
      }
      final response = await request.close();
      if (response.statusCode != 200) throw StateError('$url answered ${response.statusCode}');
      bytes = await consolidateHttpClientResponseBytes(response);
      await file.writeAsBytes(bytes);
    }
    return decode(await ui.ImmutableBuffer.fromUint8List(bytes));
  }

  @override
  bool operator ==(Object other) => other is NetPicture && other.url == url;

  @override
  int get hashCode => url.hashCode;
}

// A frame at this shape. `decodeWidth` keeps memory down: images are decoded at about the
// size they're shown, not the size they're stored.
class Picture extends StatelessWidget {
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
  Widget build(BuildContext context) => AspectRatio(
    aspectRatio: aspect,
    child: ClipRRect(
      borderRadius: BorderRadius.circular(2),
      child: Stack(
        fit: StackFit.expand,
        children: [
          const ColoredBox(color: Color.fromRGBO(255, 255, 255, 0.04)),
          Image(
            image: ResizeImage.resizeIfNeeded(decodeWidth, null, NetPicture(url)),
            fit: BoxFit.cover,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => const SizedBox.shrink(),
            frameBuilder: (_, child, frame, sync) => sync || eager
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
