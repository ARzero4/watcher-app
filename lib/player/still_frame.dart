// The still held over a switch between copies (watch_page.dart's holdStill): the picture playing
// then, read raw from mpv (blue, green, red and an unused byte for each pixel, row by row) rather
// than as a JPEG encoded in Dart, which took seconds on a TV for a 4K picture and held up the
// next copy's open. Here it's made the screen's size, opaque, on another thread, and handed to
// the screen's own decoder.
import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;

// The picture's width, height and bytes a row, for [length] bytes of it, from the sizes it may
// be ([sizes]: what mpv says of the picture, with and without its shape corrected): the one
// whose rows take [length] whole, each row at least its pixels' 4 bytes and less than 256 more
// (mpv's rows are padded to a multiple). Null when none fits.
({int width, int height, int stride})? frameSize(int length, List<(int, int)> sizes) {
  for (final (w, h) in sizes) {
    if (w <= 0 || h <= 0 || length % h != 0) continue;
    final stride = length ~/ h;
    if (stride >= w * 4 && stride - w * 4 < 256) return (width: w, height: h, stride: stride);
  }
  return null;
}

// [raw] (BGR0 rows of [stride] bytes, [width] by [height]) made no wider or taller than [most],
// keeping its shape, as RGBA with every pixel opaque. Nearest pixel: a still shown for a moment
// under the next copy needs no finer scaling.
({Uint8List rgba, int width, int height}) shrinkFrame(
  Uint8List raw, {
  required int width,
  required int height,
  required int stride,
  required int most,
}) {
  final scale = width > most || height > most
      ? (width >= height ? most / width : most / height)
      : 1.0;
  final w = (width * scale).round().clamp(1, width);
  final h = (height * scale).round().clamp(1, height);
  final out = Uint8List(w * h * 4);
  var o = 0;
  for (var y = 0; y < h; y++) {
    final row = (y * height ~/ h) * stride;
    for (var x = 0; x < w; x++) {
      final i = row + (x * width ~/ w) * 4;
      out[o] = raw[i + 2];
      out[o + 1] = raw[i + 1];
      out[o + 2] = raw[i];
      out[o + 3] = 255;
      o += 4;
    }
  }
  return (rgba: out, width: w, height: h);
}

// The still as an image the screen can draw, or null when its size can't be told.
Future<ui.Image?> stillImage(Uint8List raw, List<(int, int)> sizes, {required int most}) async {
  final size = frameSize(raw.length, sizes);
  if (size == null) return null;
  final sent = TransferableTypedData.fromList([raw]);
  final small = await Isolate.run(
    () => shrinkFrame(
      sent.materialize().asUint8List(),
      width: size.width,
      height: size.height,
      stride: size.stride,
      most: most,
    ),
  );
  final done = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    small.rgba,
    small.width,
    small.height,
    ui.PixelFormat.rgba8888,
    done.complete,
  );
  return done.future;
}
