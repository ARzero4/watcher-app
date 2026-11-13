// The lane's requests go through one seam (lane_net.dart): dart:io in the app, a host in memory
// here. These check the lane works the same through any client behind it.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/fast_lane.dart';

// A host in memory: answers ranges of [file], a chunk at a time, after a redirect on the first
// address when [redirect] is set.
class FakeClient implements LaneClient {
  FakeClient(this.file, {this.redirect});

  final Uint8List file;
  final Uri? redirect;
  final asked = <Uri>[];
  final ranges = <String?>[];
  final aborted = <Uri>[];
  final headers = <Map<String, String>>[];
  // Holds every answer's body at this byte until released, to see cancelling.
  Completer<void>? hold;

  @override
  Future<LaneRequest> getUrl(Uri uri) async => FakeRequest(this, uri);
}

class FakeRequest implements LaneRequest {
  FakeRequest(this.client, this.uri);

  final FakeClient client;
  final Uri uri;
  final _headers = <String, String>{};
  bool _aborted = false;
  StreamController<List<int>>? _body;

  @override
  void set(String name, String value) => _headers[name.toLowerCase()] = value;

  @override
  void abort([Object? error]) {
    if (_aborted) return;
    _aborted = true;
    client.aborted.add(uri);
    final body = _body;
    if (body != null && !body.isClosed) {
      body.addError(error ?? const HttpException('Aborted'));
      unawaited(body.close());
    }
  }

  @override
  Future<LaneResponse> close() async {
    if (_aborted) throw const HttpException('Aborted');
    client.asked.add(uri);
    client.headers.add(Map.of(_headers));
    final range = _headers['range'];
    client.ranges.add(range);
    final file = client.file;
    var from = 0, to = file.length - 1;
    final m = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(range ?? '');
    if (m != null) {
      from = int.parse(m[1]!);
      if (m[2]!.isNotEmpty) to = int.parse(m[2]!).clamp(0, file.length - 1);
    }
    final body = _body = StreamController<List<int>>();
    var stopped = false;
    body.onCancel = () {
      stopped = true;
      abort();
    };
    body.onListen = () async {
      for (var at = from; at <= to && !stopped && !_aborted; at += 64 * 1024) {
        final hold = client.hold;
        if (hold != null) await hold.future;
        if (stopped || _aborted) return;
        body.add(Uint8List.sublistView(file, at, (at + 64 * 1024).clamp(0, to + 1)));
        await Future<void>.delayed(Duration.zero);
      }
      if (!body.isClosed) await body.close();
    };
    return FakeResponse(
      body.stream,
      status: m != null ? 206 : 200,
      size: to - from + 1,
      range: m != null ? 'bytes $from-$to/${file.length}' : null,
      movedTo: client.redirect != null && uri != client.redirect ? client.redirect : null,
    );
  }
}

class FakeResponse extends LaneResponse {
  FakeResponse(super.stream, {required this.status, required this.size, this.range, this.movedTo});

  final int status, size;
  final String? range;
  @override
  final Uri? movedTo;

  @override
  int get statusCode => status;
  @override
  int get contentLength => size;
  @override
  String? header(String name) => name.toLowerCase() == 'content-range' ? range : null;
  @override
  ContentType? get contentType => ContentType('video', 'mp4');
  @override
  List<Cookie> get cookies => const [];
  @override
  bool get packed => false;
}

Future<Uint8List> fetch(String url, [String? range]) async {
  final http = HttpClient();
  try {
    final request = await http.getUrl(Uri.parse(url));
    if (range != null) request.headers.set('range', range);
    final response = await request.close();
    final bytes = BytesBuilder();
    await response.forEach(bytes.add);
    return bytes.takeBytes();
  } finally {
    http.close(force: true);
  }
}

void main() {
  final file = Uint8List.fromList(List.generate(9 * 1024 * 1024 + 777, (i) => (i * 13 + 5) % 251));
  final kept = FastLane.keptOnDisk;

  setUp(() {
    FastLane.keptOnDisk = 0;
  });

  tearDown(() {
    FastLane.shared.release();
    // The films here share one made-up host: each test's starts as new.
    FastLane.forgetHosts();
    FastLane.keptOnDisk = kept;
    LaneNet.test = null;
  });

  test('a film comes through the lane whole from any client, asked without compression', () async {
    final fake = FakeClient(file);
    LaneNet.test = (_) => fake;
    const direct = 'https://films.example/a/film.mp4';
    final opened = await FastLane.shared.open(direct, const {'Referer': 'https://example/'});
    expect(opened.address, startsWith('http://127.0.0.1:'));
    expect(opened.heard?.total, file.length);
    expect(opened.heard?.parts, isTrue);
    expect(await fetch(opened.address), file);
    final middle = await fetch(opened.address, 'bytes=5000000-5000099');
    expect(middle, Uint8List.sublistView(file, 5000000, 5000100));
    expect(fake.headers, isNotEmpty);
    for (final h in fake.headers) {
      expect(h['accept-encoding'], 'identity');
      expect(h['referer'], 'https://example/');
      expect(h['range'], startsWith('bytes='));
    }
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('after a redirect the next parts are asked of where it ended', () async {
    final to = Uri.parse('https://cdn.example/signed/film.mp4');
    final fake = FakeClient(file, redirect: to);
    LaneNet.test = (_) => fake;
    const direct = 'https://debrid.example/d/film.mp4';
    final opened = await FastLane.shared.open(direct, const {});
    expect(await fetch(opened.address), file);
    expect(fake.asked.first, Uri.parse(direct));
    expect(fake.asked.skip(1), isNotEmpty);
    expect(fake.asked.skip(1).every((u) => u == to), isTrue);
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('letting a film go stops the requests under way', () async {
    final fake = FakeClient(file)..hold = Completer<void>();
    LaneNet.test = (_) => fake;
    const direct = 'https://films.example/b/film.mp4';
    // Its size is known, so nothing waits on the first answer.
    final opened = await FastLane.shared.open(
      direct,
      const {},
      known: (total: file.length, type: 'video/mp4'),
    );
    expect(opened.address, startsWith('http://127.0.0.1:'));
    // Let the parts start, then stall.
    for (var i = 0; i < 50 && fake.asked.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(fake.asked, isNotEmpty);
    FastLane.shared.release();
    fake.hold!.complete();
    expect(fake.aborted, isNotEmpty);
  }, timeout: const Timeout(Duration(seconds: 30)));
}
