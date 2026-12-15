// One way to ask a host about a copy, for the player's checks, the fast lane and downloads: the
// first byte of it, which says whether the host answers, how long it took, how big the file is
// and whether it sends parts. Each caller decides what an answer means for it; the request, and
// how its answer is read, is the same for all. The fast lane's own first request gives the same
// answer for a copy it opens (FastLane.open), so a copy played through it needn't be asked twice.
import 'dart:async';
import 'dart:convert';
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
    this.refusal,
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
  // What a refusal (403) said of itself in its body (see [Refusal]); null when it said neither.
  final Refusal? refusal;

  bool get answered => status != null;
  bool get parts => status == 206 && fromStart;
  bool get html => type == 'text/html';
  // The file isn't there, or the host is broken, or it won't give this copy for now (a captcha,
  // a limit reached: [usedUp]): nothing it sends will play. Not a host busy for a moment (see
  // [busy]).
  bool get gone =>
      unreachable ||
      status == 404 ||
      status == 410 ||
      usedUp ||
      (status != null && status! >= 500 && !busy);
  // Busy or in trouble for a moment (a debrid account at its limit, a proxy whose host didn't
  // answer in time, pixeldrain with too many connections open from this address): it says
  // nothing of whether the file is there, so it's asked again later rather than taken as dead.
  bool get busy =>
      status == 429 ||
      status == 502 ||
      status == 503 ||
      status == 504 ||
      (status == 403 && refusal == Refusal.tooMany);
  // The host won't give this copy for now, and a fresh link from the add-on wouldn't change that:
  // the player goes on to the next copy rather than asking the add-ons again.
  bool get usedUp => refusal == Refusal.usedUp;
  // The host wants something this request didn't bring (a fresh link, a sign-in), or is busy.
  bool get refused => status == 401 || status == 403 || busy;
  // An answer the host was slow or troubled to give, which counts against it.
  bool get trouble => gone || timedOut;
}

// An add-on's way of saying a link won't play: a short clip in the film's place ("link expired",
// "not cached yet", "wrong IP", "too many requests", as ElfHosted documents its own), with a
// normal answer. A copy the add-on listed as a film ([listed] bytes, over 200 MB) whose host sends
// a file under a tenth of that ([total]) is one of those, not the film.
bool placeholder(int? total, int? listed) =>
    total != null && listed != null && listed > 200 * 1000 * 1000 && total < listed / 10;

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
      if (response.redirects.isNotEmpty) {
        var to = uri;
        for (final hop in response.redirects) {
          to = to.resolveUri(hop.location);
        }
        noteLinkLanding(uri.toString(), to);
      }
      // A refusal says why in its body (pixeldrain's JSON, Drive's quota): its start is read.
      Refusal? refusal;
      if (response.statusCode == 403) {
        refusal = await refusalOf(response);
      } else if (response.contentLength case final n when n >= 0 && n <= 64 * 1024) {
        // Only the headers are wanted. A short answer is read through, so its connection stays
        // open; a host that ignores the range would send the whole film, so that one is cut.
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
        refusal: refusal,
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

// What a host's refusal (403) says of itself, read from its body.
enum Refusal {
  // Too many connections from this address at once (pixeldrain's max_concurrent_downloads): a
  // host busy for a moment, as a 429. Fewer connections, and the copy is still good.
  tooMany,
  // Not for now, whatever link is asked: a captcha to solve, a download or transfer limit
  // reached, hotlinking refused (pixeldrain), Google Drive's download quota. Final for this copy.
  usedUp,
}

// Which [Refusal] a refusal's body says, if either. pixeldrain answers JSON whose "value" names
// it; any other host is read for the same words.
Refusal? refusalIn(String body) {
  var said = body;
  try {
    final json = jsonDecode(body);
    if (json is Map && json['value'] is String) said = json['value'] as String;
  } on Object {
    // Not JSON: the words themselves.
  }
  final text = said.toLowerCase();
  if (_usedUp.hasMatch(text)) return Refusal.usedUp;
  if (_tooMany.hasMatch(text)) return Refusal.tooMany;
  return null;
}

final _usedUp = RegExp(
  r'captcha|limit_exceeded|limit exceeded|hotlink|quotaexceeded|quota exceeded|'
  r'too many users have viewed or downloaded',
);
final _tooMany = RegExp(
  r'max_concurrent|concurrent (downloads|connections)|too many (open |simultaneous )?'
  r'(connections|downloads)',
);

// The first [most] bytes of a refusal's [body], waiting at most [limit] for them, and what they
// say ([refusalIn]). A short body is read through, so its connection stays open; anything past
// [most] is cut.
Future<Refusal?> refusalOf(
  Stream<List<int>> body, {
  int most = 2048,
  Duration limit = const Duration(milliseconds: 1500),
}) async {
  final got = <int>[];
  final done = Completer<void>();
  void end([Object? _]) {
    if (!done.isCompleted) done.complete();
  }

  final StreamSubscription<List<int>> reading;
  try {
    reading = body.listen(
      (chunk) {
        if (got.length < most) got.addAll(chunk.take(most - got.length));
        if (got.length >= most) end();
      },
      onDone: end,
      onError: end,
      cancelOnError: true,
    );
  } on Object {
    // Read already: nothing more to say.
    return null;
  }
  await done.future.timeout(limit, onTimeout: () {});
  unawaited(reading.cancel().catchError((Object _) {}));
  return refusalIn(utf8.decode(got, allowMalformed: true));
}

// Where each link was last seen to land after its redirects: an add-on's address (hubcloud) sends
// some links on to pixeldrain and others to R2, which are nothing alike, so what's learned of a
// host is kept by where its links land (hosts.dart, the fast lane's own). Noted by every request
// that follows a link (the checks, the lane's), on each thread; the most recent [_mostLinks].
final _linkLandings = <String, Uri>{};
const _mostLinks = 500;

void noteLinkLanding(String link, Uri to) {
  _linkLandings.remove(link);
  while (_linkLandings.length >= _mostLinks) {
    _linkLandings.remove(_linkLandings.keys.first);
  }
  _linkLandings[link] = to;
}

// Where [link] was last seen to land; null when it wasn't sent on, or hasn't been asked yet.
Uri? linkLanding(String link) => _linkLandings[link];
