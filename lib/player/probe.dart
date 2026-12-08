// One way to ask a host about a copy, for the player's checks, the fast lane and downloads: the
// first byte of it, which says whether the host answers, how long it took, how big the file is
// and whether it sends parts. Each caller decides what an answer means for it; the request, and
// how its answer is read, is the same for all. The fast lane's own first request gives the same
// answer for a copy it opens (FastLane.open), so a copy played through it needn't be asked twice.
import 'dart:async';
import 'dart:io';

class HostAnswer {
  const HostAnswer({
    this.status,
    this.total,
    this.fromStart = false,
    this.type,
    this.waited,
    this.unreachable = false,
    this.timedOut = false,
  });

  // Null when no answer came.
  final int? status;
  // The whole file's size, when the answer says.
  final int? total;
  // A part was sent, starting at the first byte, as asked: the host gives parts.
  final bool fromStart;
  final String? type;
  // How long until the answer came: what starting a film from this host feels like.
  final Duration? waited;
  // No connection could be made (no such host, refused, cut off).
  final bool unreachable;
  final bool timedOut;

  bool get answered => status != null;
  bool get parts => status == 206 && fromStart;
  bool get html => type == 'text/html';
  // The file isn't there, or the host is broken: nothing it sends will play. Not a host busy
  // for a moment (see [busy]).
  bool get gone =>
      unreachable || status == 404 || status == 410 || (status != null && status! >= 500 && !busy);
  // Busy or in trouble for a moment (a debrid account at its limit, a proxy whose host didn't
  // answer in time): it says nothing of whether the file is there, so it's asked again later
  // rather than taken as dead.
  bool get busy => status == 429 || status == 502 || status == 503 || status == 504;
  // The host wants something this request didn't bring (a fresh link, a sign-in), or is busy.
  bool get refused => status == 401 || status == 403 || busy;
  // An answer the host was slow or troubled to give, which counts against it.
  bool get trouble => gone || timedOut;
}

// Connections kept open between checks, so checking several copies on one host (or the same
// copy again a little later) needs no new handshake. Answers come as they are: a host asked for
// compressed answers may compress a film, so none is asked for.
final _shared = HttpClient()
  ..idleTimeout = const Duration(seconds: 30)
  ..autoUncompress = false
  ..userAgent = 'libmpv';

// Asks for the first byte of [uri]. Never throws: what went wrong is in the answer. A [client]
// of the caller's own is used when given (downloads stop theirs to cancel); otherwise one shared
// by every check, whose connections stay open for the next.
Future<HostAnswer> askHost(
  Uri uri,
  Map<String, String> headers, {
  Duration limit = const Duration(seconds: 6),
  HttpClient? client,
}) async {
  final http = client ?? (_shared..connectionTimeout = limit);
  final clock = Stopwatch()..start();
  HttpClientRequest? request;
  try {
    Future<HostAnswer> ask() async {
      request = await http.getUrl(uri);
      final r = request!;
      headers.forEach(r.headers.set);
      r.headers
        ..set(HttpHeaders.rangeHeader, 'bytes=0-0')
        ..set(HttpHeaders.acceptEncodingHeader, 'identity');
      final response = await r.close();
      final waited = clock.elapsed;
      // Only the headers are wanted. A short answer is read through, so its connection stays
      // open; a host that ignores the range would send the whole film, so that one is cut.
      final n = response.contentLength;
      if (n >= 0 && n <= 64 * 1024) {
        unawaited(response.drain<void>().catchError((Object _) {}));
      } else {
        unawaited(response.listen(null).cancel().catchError((Object _) {}));
      }
      final status = response.statusCode;
      final range = response.headers.value(HttpHeaders.contentRangeHeader) ?? '';
      final total = status == 206
          ? int.tryParse(range.split('/').last)
          : status == 200 && response.contentLength >= 0
          ? response.contentLength
          : null;
      return HostAnswer(
        status: status,
        total: total != null && total > 0 ? total : null,
        fromStart: status == 206 && range.startsWith('bytes 0-'),
        type: response.headers.contentType?.mimeType,
        waited: waited,
      );
    }

    return await ask().timeout(limit);
  } on TimeoutException {
    request?.abort();
    return const HostAnswer(timedOut: true);
  } on IOException {
    return HostAnswer(unreachable: true, waited: clock.elapsed);
  } on Object {
    // A header the request refused, an address with no host: nothing to say about the host.
    request?.abort();
    return const HostAnswer();
  }
}
