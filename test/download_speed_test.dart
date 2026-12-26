// How fast downloads go against hosts on this device that behave like slow real ones: a new
// connection that costs a handshake, connections capped to a speed, one connection or one stretch
// of a film far slower than the rest. Prints the time and the connections each took. Run with
// BENCH=yes; nothing here reaches the internet. The host runs on a thread of its own, so it doesn't
// share its time with the download it's measuring.
import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/downloads/downloads.dart';
import 'package:watcher/player/streams.dart' as s;

// The byte at [i] of the made-up film, repeating every 251 bytes.
int filmByte(int i) => (i * 31 + 7) % 251;

class HostSetup {
  const HostSetup({
    this.handshake = Duration.zero,
    this.perConnection,
    this.slowSpeed = 1024 * 1024,
    this.slowConnections = const {},
    this.slowFrom = -1,
    this.slowTo = -1,
    this.fileSize = 0,
    this.segments = 0,
    this.segmentSize = 0,
  });

  // What a new connection costs before its first answer (a TLS handshake over a real route).
  final Duration handshake;
  // Bytes a second for every connection, and for the slow ones.
  final int? perConnection;
  final int slowSpeed;
  // Which connections, by the order they came, are slow (0 is the size check's).
  final Set<int> slowConnections;
  // Ranges starting inside this stretch come slowly, on any connection.
  final int slowFrom, slowTo;
  final int fileSize;
  final int segments, segmentSize;
}

class BenchHost {
  BenchHost._(this.port, this._orders);

  static Future<BenchHost> start(HostSetup setup) async {
    final answers = ReceivePort();
    await Isolate.spawn(_serve, (answers.sendPort, setup));
    final replies = StreamIterator(answers);
    await replies.moveNext();
    final (port, orders) = replies.current as (int, SendPort);
    return BenchHost._(port, orders).._replies = replies;
  }

  final int port;
  final SendPort _orders;
  late final StreamIterator<Object?> _replies;

  String get base => 'http://127.0.0.1:$port';

  // Connections, requests, and every Accept-Encoding asked with.
  Future<(int, int, Set<String>)> stats() async {
    _orders.send('stats');
    await _replies.moveNext();
    return _replies.current! as (int, int, Set<String>);
  }

  Future<void> close() async {
    _orders.send('close');
    await _replies.moveNext();
    await _replies.cancel();
  }
}

Future<void> _serve((SendPort, HostSetup) args) async {
  final (out, setup) = args;
  final pattern = Uint8List.fromList([for (var i = 0; i < 251 + 1024 * 1024; i++) filmByte(i)]);
  Uint8List slice(int from, int to) =>
      Uint8List.sublistView(pattern, from % 251, from % 251 + to - from);
  final ports = <int, int>{};
  var requests = 0;
  final encodings = <String>{};
  final server = await HttpServer.bind('127.0.0.1', 0);

  Future<void> send(HttpResponse r, int from, int to, int? speed) async {
    r.headers.contentType = ContentType('video', 'mp4');
    r.contentLength = to - from + 1;
    final clock = Stopwatch()..start();
    var sent = 0;
    for (var at = from; at <= to; at += 64 * 1024) {
      final end = min(at + 64 * 1024, to + 1);
      if (speed != null) {
        final due = Duration(microseconds: sent * 1000000 ~/ speed);
        if (due > clock.elapsed) await Future<void>.delayed(due - clock.elapsed);
      }
      r.add(slice(at, end));
      sent += end - at;
      await r.flush();
    }
    await r.close();
  }

  Future<void> answer(HttpRequest request) async {
    requests++;
    final port = request.connectionInfo!.remotePort;
    final fresh = !ports.containsKey(port);
    final order = ports.putIfAbsent(port, () => ports.length);
    encodings.add(request.headers.value('accept-encoding') ?? '');
    if (fresh && setup.handshake > Duration.zero) await Future<void>.delayed(setup.handshake);
    final r = request.response;
    final path = request.uri.path;
    try {
      if (path == '/list.m3u8') {
        r.write(
          '#EXTM3U\n${[for (var i = 0; i < setup.segments; i++) '#EXTINF:4,\ns$i.ts\n'].join()}'
          '#EXT-X-ENDLIST\n',
        );
        await r.close();
        return;
      }
      if (path.startsWith('/s')) {
        final i = int.parse(path.substring(2, path.length - 3));
        final size = setup.segmentSize;
        await send(r, i * size, (i + 1) * size - 1, setup.perConnection);
        return;
      }
      final total = setup.fileSize;
      var from = 0, to = total - 1;
      final m = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(request.headers.value('range') ?? '');
      if (m != null) {
        from = int.parse(m[1]!);
        if (m[2]!.isNotEmpty) to = min(int.parse(m[2]!), total - 1);
        r
          ..statusCode = 206
          ..headers.set('content-range', 'bytes $from-$to/$total');
      }
      final slow =
          setup.slowConnections.contains(order) || (from >= setup.slowFrom && from < setup.slowTo);
      await send(r, from, to, slow ? setup.slowSpeed : setup.perConnection);
    } on Object {
      // The reader let go.
    }
  }

  server.listen((r) => unawaited(answer(r)));
  final orders = ReceivePort();
  out.send((server.port, orders.sendPort));
  await for (final order in orders) {
    if (order == 'stats') {
      out.send((ports.length, requests, encodings));
    } else {
      await server.close(force: true);
      orders.close();
      out.send('closed');
    }
  }
}

void main() {
  late Directory folder;
  BenchHost? host;

  setUp(() async {
    folder = await Directory.systemTemp.createTemp('watcher-bench-');
  });

  tearDown(() async {
    await host?.close();
    host = null;
    await folder.delete(recursive: true);
  });

  Future<void> measure(String what, HostSetup setup, String path, String kind, int size, {bool full = true}) async {
    final h = host = await BenchHost.start(setup);
    final d = Downloads(File('${folder.path}/list.json'))
      ..fullSpeed = (() => full)
      ..setSettings(folder: folder.path);
    final clock = Stopwatch()..start();
    await d.add(
      slug: 'film',
      title: 'Film',
      stream: s.Stream({'url': '${h.base}$path', 'kind': kind, 'name': kind, 'addon': 'Bench'}),
    );
    final item = d.items.single;
    while (item.state != DownloadState.done) {
      if (item.state == DownloadState.failed) fail(item.error);
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    clock.stop();
    d.dispose();
    final got = await File(item.file).readAsBytes();
    expect(got.length, size);
    for (var i = 0; i < size; i += 4093) {
      if (got[i] != filmByte(i)) fail('byte $i is wrong');
    }
    final (connections, requests, encodings) = await h.stats();
    final seconds = clock.elapsedMicroseconds / 1e6;
    // ignore: avoid_print
    print(
      '$what: ${seconds.toStringAsFixed(2)} s, '
      '${(size / (1024 * 1024) / seconds).toStringAsFixed(1)} MB/s, '
      '$connections connections, $requests requests, ${item.parts.length} parts saved, '
      'accept-encoding $encodings',
    );
  }

  final skip = Platform.environment['BENCH'] == 'yes' ? false : 'a measurement, run with BENCH=yes';
  test('worker budget follows transfer policy and honors an explicit override', () {
    var full = false;
    final d = Downloads(File('${folder.path}/list.json'))..fullSpeed = (() => full);
    addTearDown(d.dispose);
    expect(d.boost, 4);
    full = true;
    expect(d.boost, 8);
    d.boost = 2;
    expect(d.boost, 2);
  });

  const long = Timeout(Duration(minutes: 3));
  const mb = 1024 * 1024;

  for (final full in [false, true]) {
    test('capped transfers at full speed $full', () async {
      await measure(
        'Capped file, full speed $full',
        const HostSetup(fileSize: 96 * mb, perConnection: 4 * mb),
        '/film.mp4',
        'file',
        96 * mb,
        full: full,
      );
    }, skip: skip, timeout: long);
  }

  test(
    'HLS: 150 segments of 200 KB, 60 ms for each new connection',
    () async {
      await measure(
        'HLS, 60 ms handshakes',
        const HostSetup(
          segments: 150,
          segmentSize: 200 * 1024,
          handshake: Duration(milliseconds: 60),
        ),
        '/list.m3u8',
        'hls',
        150 * 200 * 1024,
      );
    },
    skip: skip,
    timeout: long,
  );

  test(
    'A web file of 48 MB, 6 MB/s a connection, one connection at 1 MB/s',
    () async {
      await measure(
        'Web file, one slow connection',
        const HostSetup(fileSize: 48 * mb, perConnection: 6 * mb, slowConnections: {1}),
        '/film.mp4',
        'file',
        48 * mb,
      );
    },
    skip: skip,
    timeout: long,
  );

  test(
    'A web file of 48 MB, 6 MB/s a connection, its first 12 MB at 1 MB/s',
    () async {
      await measure(
        'Web file, slow first 12 MB',
        const HostSetup(fileSize: 48 * mb, perConnection: 6 * mb, slowFrom: 0, slowTo: 12 * mb),
        '/film.mp4',
        'file',
        48 * mb,
      );
    },
    skip: skip,
    timeout: long,
  );

  test(
    'A web file of 400 MB, no cap, 20 ms for each new connection',
    () async {
      await measure(
        'Web file, as fast as it goes',
        const HostSetup(fileSize: 400 * mb, handshake: Duration(milliseconds: 20)),
        '/film.mp4',
        'file',
        400 * mb,
      );
    },
    skip: skip,
    timeout: long,
  );
}
