// How the fast lane spreads a film's parts over its connections: after a seek the parts nearest
// the player each have a connection of their own, reading on doesn't hold the lane back to one
// part, a connection that goes quiet is cut when its part is taken over or let go, and what was
// learned of a host carries over to the next film from it. Every host is on this device.
import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/fast_lane.dart';

import 'fake_hosts.dart';

const mb = 1024 * 1024;

// A host in memory that answers ranges of a made-up film of [length] bytes (filmByte). The first
// answer to reach byte [stallAt] goes quiet there until its request is cut.
class StallingClient implements LaneClient {
  StallingClient(this.length, {this.stallAt});

  final int length;
  int? stallAt;
  // When the answer went quiet, and when its request was cut.
  DateTime? stalled, cut;
  final ranges = <String>[];

  @override
  Future<LaneRequest> getUrl(Uri uri) async => _Request(this);
}

class _Request implements LaneRequest {
  _Request(this.client);

  final StallingClient client;
  final _headers = <String, String>{};
  final _stop = Completer<void>();
  bool _quiet = false;

  @override
  void set(String name, String value) => _headers[name.toLowerCase()] = value;

  @override
  void abort([Object? error]) {
    if (_stop.isCompleted) return;
    if (_quiet) client.cut ??= DateTime.now();
    _stop.complete();
  }

  @override
  Future<LaneResponse> close() async {
    if (_stop.isCompleted) throw const HttpException('Aborted');
    final range = _headers['range'] ?? '';
    client.ranges.add(range);
    final m = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(range)!;
    final from = int.parse(m[1]!);
    final to = m[2]!.isEmpty ? client.length - 1 : min(int.parse(m[2]!), client.length - 1);
    final body = StreamController<List<int>>();
    body.onListen = () async {
      for (var at = from; at <= to && !_stop.isCompleted; at += 64 * 1024) {
        var end = min(at + 64 * 1024, to + 1);
        final stall = client.stallAt;
        if (stall != null && at <= stall && stall < end) {
          client
            ..stallAt = null
            ..stalled = DateTime.now();
          _quiet = true;
          if (stall > at) body.add(filmBytes(at, stall));
          await _stop.future;
          break;
        }
        body.add(filmBytes(at, end));
        // A little under 64 MB a second on one connection.
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      if (_stop.isCompleted) body.addError(const HttpException('Aborted'));
      await body.close();
    };
    body.onCancel = abort;
    return _Response(body.stream, 'bytes $from-$to/${client.length}', to - from + 1);
  }
}

class _Response extends LaneResponse {
  _Response(super.stream, this.range, this.size);

  final String range;
  final int size;

  @override
  int get statusCode => 206;
  @override
  int get contentLength => size;
  @override
  String? header(String name) => name.toLowerCase() == 'content-range' ? range : null;
  @override
  ContentType? get contentType => ContentType('video', 'mp4');
  @override
  List<Cookie> get cookies => const [];
  @override
  Uri? get movedTo => null;
  @override
  bool get packed => false;
}

void main() {
  // How the lane fetches once a film plays: every film here opens with its parts all at once, as
  // on a host known to add up (opening in order is fast_lane_test's and lane_faults_test's).
  setUpAll(() => FastLane.openInOrder = false);
  tearDownAll(() => FastLane.openInOrder = true);
  final kept = FastLane.keptOnDisk;
  setUp(FastLane.forgetHosts);
  tearDown(() {
    FastLane.shared.release();
    FastLane.forgetHosts();
    FastLane.keptOnDisk = kept;
    FastLane.full = true;
    FastLane.loadAhead = true;
    LaneNet.test = null;
  });

  test('after a seek, the parts nearest the player each come on their own connection', () async {
    final host = await FakeHost.start(length: 400 * mb, perConnection: 4 * mb);
    addTearDown(host.close);
    final lane = await FastLane.shared.wrap(host.url(), const {});
    // The host shows it's fast (two parts a request from then on), and connections are added.
    await readSome(lane, 0, 4 * mb);
    await Future<void>.delayed(const Duration(seconds: 3));
    final asked = host.starts.length;
    const seek = 250 * mb + 100000;
    final (_, got) = await readSome(lane, seek, 16 * mb);
    expect(got.sublist(0, 64), filmBytes(seek, seek + 64));
    final part = FastLane.part;
    final k = seek ~/ part;
    final starts = host.starts.skip(asked).toSet();
    // Each of the next parts was asked for on its own, not after another in the same request.
    for (var i = 1; i <= 4; i++) {
      expect(starts, contains((k + i) * part), reason: 'part ${k + i} asked for on its own');
    }
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('a fast host still gets two parts a request further ahead', () async {
    final host = await FakeHost.start(length: 160 * mb);
    addTearDown(host.close);
    final got = await readAll(await FastLane.shared.wrap(host.url(), const {}));
    expect(got.length, 160 * mb);
    // 40 parts; the nearest of each round come one a request, the rest two.
    expect(host.requests - 1, lessThan(36), reason: '${host.requests} requests');
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('reading on into a part still arriving does not hold the lane to that part', () async {
    // Fast enough to get two parts a request, so the reader keeps reaching parts whose bytes
    // have only just started coming.
    final host = await FakeHost.start(length: 128 * mb, perConnection: 3 * mb);
    addTearDown(host.close);
    final lane = await FastLane.shared.wrap(host.url(), const {});
    final got = await readAll(lane);
    expect(got.length, 128 * mb);
    // Only as the film opened: not again at each part the reader reached.
    expect(FastLane.shared.narrowed, lessThanOrEqualTo(1));
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('a connection gone quiet is cut when its part is taken over', () async {
    FastLane.keptOnDisk = 0;
    final client = StallingClient(48 * mb, stallAt: 21 * mb + 12345);
    LaneNet.test = (_) => client;
    final clock = Stopwatch()..start();
    final got = await readAll(await FastLane.shared.wrap('https://films.test/a.mp4', const {}));
    expect(got.length, 48 * mb);
    expect(got.sublist(21 * mb, 21 * mb + 64 * 1024), filmBytes(21 * mb, 21 * mb + 64 * 1024));
    expect(client.stalled, isNotNull);
    // Taken over after about 3 seconds of nothing, and the quiet request cut then, not left
    // holding its connection until its own wait runs out.
    expect(client.cut, isNotNull, reason: 'the quiet request was cut');
    expect(client.cut!.difference(client.stalled!), lessThan(const Duration(seconds: 6)));
    expect(clock.elapsed, lessThan(const Duration(seconds: 12)));
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('a connection gone quiet is cut at once when a seek lets its part go', () async {
    FastLane.keptOnDisk = 0;
    final part = FastLane.part;
    final client = StallingClient(400 * mb, stallAt: 3 * part + 12345);
    LaneNet.test = (_) => client;
    final lane = await FastLane.shared.wrap('https://films.test/b.mp4', const {});
    await readSome(lane, 0, 2 * mb);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(client.stalled, isNotNull);
    expect(client.cut, isNull);
    const seek = 300 * mb;
    final (_, got) = await readSome(lane, seek, 2 * mb);
    expect(got.sublist(0, 64), filmBytes(seek, seek + 64));
    expect(client.cut, isNotNull, reason: 'the quiet request was cut at the seek');
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('a second film from the same host starts with the connections the first found', () async {
    final host = await FakeHost.start(length: 96 * mb, perConnection: 4 * mb);
    addTearDown(host.close);
    final one = await FastLane.shared.wrap(host.url('one.mkv'), const {});
    FastLane.shared.keepOnly(one);
    expect(await readAll(one), hasLength(96 * mb));
    final found = FastLane.shared.playing!.connections;
    expect(found, greaterThan(FastLane.atOnce));
    FastLane.shared.release();
    final two = await FastLane.shared.wrap(host.url('two.mkv'), const {});
    FastLane.shared.keepOnly(two);
    expect(FastLane.shared.playing!.connections, found);
    // Another network (here, Wi-Fi to mobile data and back): learned again from the start.
    FastLane.shared
      ..release()
      ..setRules(full: false, ahead: true)
      ..setRules(full: true, ahead: true);
    final three = await FastLane.shared.wrap(host.url('three.mkv'), const {});
    FastLane.shared.keepOnly(three);
    expect(FastLane.shared.playing!.connections, FastLane.atOnce);
  }, timeout: const Timeout(Duration(seconds: 60)));
}
