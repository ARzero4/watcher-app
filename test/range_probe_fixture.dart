import 'dart:io';
import 'dart:math';

/// A synthetic range-capable origin, with a fixed length and optional per-chunk delay.
Future<void> sendProbeRange(HttpRequest request, List<int> piece, {int delay = 0}) async {
  const size = 64 * 1024 * 1024;
  final match = RegExp(r'^bytes=(\d+)-(\d+)$').firstMatch(
    request.headers.value(HttpHeaders.rangeHeader) ?? '',
  )!;
  final start = int.parse(match[1]!);
  final end = min(size - 1, int.parse(match[2]!));
  final response = request.response
    ..statusCode = 206
    ..headers.set(HttpHeaders.contentRangeHeader, 'bytes $start-$end/$size')
    ..contentLength = end - start + 1;
  for (var at = start; at <= end; at += piece.length) {
    response.add(piece.take(min(piece.length, end - at + 1)).toList());
    await response.flush();
    if (delay > 0) await Future<void>.delayed(Duration(milliseconds: delay));
  }
  await response.close();
}
