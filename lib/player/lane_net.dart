// What carries the fast lane's requests to hosts: dart:io's connections, several to a host, kept
// open between films, on every device. Tests put their own client behind the same seam.
part of 'fast_lane.dart';

// One request to a host, as dart:io's HttpClientRequest: headers set, then sent by [close],
// which gives the answer once its headers are in. [abort] stops it at any point.
abstract class LaneRequest {
  void set(String name, String value);
  Future<LaneResponse> close();
  void abort([Object? error]);
}

// A host's answer: its status and headers, and the body as it streams in. Cancelling the body
// stops the request.
abstract class LaneResponse extends StreamView<List<int>> {
  LaneResponse(super.stream);

  int get statusCode;
  // -1 when the host didn't say.
  int get contentLength;
  String? header(String name);
  ContentType? get contentType;
  List<Cookie> get cookies;
  // Where the request ended up after redirects; null when it wasn't redirected.
  Uri? get movedTo;
  // The body is still compressed as the host sent it (dart:io leaves it so).
  bool get packed;
}

// Requests to one host.
abstract class LaneClient {
  Future<LaneRequest> getUrl(Uri uri);
}

// A request to [uri], waiting at most [limit] for a connection to the host (all of them busy, or
// the host not answering). One that comes after that is stopped at once, rather than holding a
// connection nobody will use.
Future<LaneRequest> _laneGet(
  LaneClient client,
  Uri uri, {
  Duration limit = const Duration(seconds: 15),
}) {
  final asked = client.getUrl(uri);
  return asked.timeout(
    limit,
    onTimeout: () {
      unawaited(asked.then<void>((r) => r.abort(), onError: (Object _) {}));
      throw TimeoutException('No connection to ${uri.host}', limit);
    },
  );
}

// The host's answer to [request], waiting at most [limit] for it. Past that the request is
// stopped, so it doesn't go on holding its connection.
Future<LaneResponse> _laneAnswer(LaneRequest request, Duration limit) => request.close().timeout(
  limit,
  onTimeout: () {
    request.abort(const HttpException('No answer'));
    throw TimeoutException('No answer', limit);
  },
);

class LaneNet {
  // Tests: every host's requests through this instead.
  static LaneClient Function(Uri host)? test;
}

// One host's requests, over dart:io.
class _HostNet implements LaneClient {
  _HostNet(this.io);

  final HttpClient io;

  @override
  Future<LaneRequest> getUrl(Uri uri) async => _IoRequest(await io.getUrl(uri));
}

class _IoRequest implements LaneRequest {
  _IoRequest(this._r);

  final HttpClientRequest _r;

  @override
  void set(String name, String value) => _r.headers.set(name, value);

  @override
  Future<LaneResponse> close() async => _IoResponse(await _r.close(), _r.uri);

  @override
  void abort([Object? error]) => _r.abort(error);
}

class _IoResponse extends LaneResponse {
  _IoResponse(this._r, this._asked) : super(_r);

  final HttpClientResponse _r;
  final Uri _asked;

  @override
  int get statusCode => _r.statusCode;
  @override
  int get contentLength => _r.contentLength;
  @override
  String? header(String name) => _r.headers.value(name);
  @override
  ContentType? get contentType => _r.headers.contentType;
  @override
  List<Cookie> get cookies => _r.cookies;
  @override
  bool get packed =>
      (_r.headers.value(HttpHeaders.contentEncodingHeader) ?? '').toLowerCase().contains('gzip');

  @override
  Uri? get movedTo {
    if (_r.redirects.isEmpty) return null;
    var to = _asked;
    for (final hop in _r.redirects) {
      to = to.resolveUri(hop.location);
    }
    return to;
  }
}
