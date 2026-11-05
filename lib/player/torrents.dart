// Legal torrents, through the small helper that ships beside the app (torrent/). It takes
// .torrent files from approved addresses only and serves the film to the player as it arrives.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path_provider/path_provider.dart';

import '../android/host.dart';

class Torrents {
  Torrents._(this._helper, this._port, this._token);

  final Process _helper;
  final int _port;
  final String _token;
  static Future<Torrents?>? _started;
  // The sites the admin approved for .torrent files, from the service. Until it answers, the
  // helper keeps to the ones Watcher starts with.
  static List<String>? sites;

  // One helper for the whole visit, started the first time a torrent plays. Null if it's missing,
  // or if it wouldn't start (no cache folder, the system refused it, no answer), which is tried
  // again the next time rather than remembered.
  static Future<Torrents?> get shared => _started ??= _start().catchError((Object _) {
    _started = null;
    return null;
  });

  static Future<Torrents?> _start() async {
    final String program;
    if (Platform.isAndroid) {
      // Android only unpacks files named like libraries, so the APK carries it under that name,
      // in the app's own native library folder.
      final folder = await AndroidHost.nativeLibraryDir();
      if (folder == null) return null;
      program = '$folder/libwatcher_torrent.so';
    } else {
      final folder = File(Platform.resolvedExecutable).parent.path;
      program = '$folder/watcher-torrent${Platform.isWindows ? '.exe' : ''}';
    }
    if (!await File(program).exists()) return null;
    // The app's own cache, not the shared temporary folder other accounts can see into; the
    // helper empties it each start and keeps it to this account.
    final cache = '${(await getApplicationCacheDirectory()).path}/watcher-torrents';
    final token = List.generate(
      24,
      (_) => Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final helper = await Process.start(
      program,
      // "-": the token follows on the helper's input, which other programs can't read.
      [cache, '-', if (sites != null) sites!.join(',')],
      // An Android app has no home folder, and the helper keeps its peer list under one.
      environment: Platform.isAndroid
          ? {'HOME': (await getApplicationSupportDirectory()).path}
          : null,
    );
    helper.stdin.writeln(token);
    unawaited(helper.stdin.flush().catchError((_) {}));
    unawaited(helper.stdin.done.catchError((_) {}));
    // Both outputs are read to the end: a full pipe would stall the helper.
    unawaited(helper.stderr.drain<void>().catchError((_) {}));
    final port = Completer<int>();
    helper.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
          (line) {
            if (line.startsWith('port ') && !port.isCompleted) {
              port.complete(int.tryParse(line.substring(5)) ?? 0);
            }
          },
          onError: (_) {},
          cancelOnError: false,
        );
    try {
      final started = Torrents._(
        helper,
        await port.future.timeout(const Duration(seconds: 15)),
        token,
      );
      // A helper that stops (a crash, the system closing it) is forgotten, so the next torrent
      // starts a new one instead of asking one that's gone.
      unawaited(
        helper.exitCode.then((_) async {
          if (identical(await _started, started)) _started = null;
        }),
      );
      return started;
    } on Object {
      helper.kill();
      rethrow;
    }
  }

  // The local address the player reads the film from, or null if it wouldn't open. One film plays
  // at a time, so opening another lets the last one go; `keep` (a download) holds on to it, through
  // whatever plays meanwhile, until [close] is called with the address this gave.
  Future<String?> open(String torrentUrl, {int? file, bool keep = false}) async {
    final response = await _ask('/open', {
      'src': torrentUrl,
      if (file != null) 'file': '$file',
      if (keep) 'keep': '1',
    }, const Duration(seconds: 60));
    return response?.status == 200 ? response!.body : null;
  }

  // A kept film is no longer wanted: the helper deletes it, unless it's also playing.
  Future<void> close(String address) async {
    final at = Uri.tryParse(address)?.pathSegments ?? const [];
    if (at.length != 3 || at[0] != 'film') return;
    await _ask('/close', {'id': at[1], 'file': at[2]}, const Duration(seconds: 15));
  }

  // How the torrent behind a film address from [open] is doing, or null if the helper can't say.
  Future<TorrentHealth?> health(String address) async {
    final at = Uri.tryParse(address)?.pathSegments ?? const [];
    if (at.length != 3 || at[0] != 'film') return null;
    final response = await _ask('/health', {
      'id': at[1],
      'file': at[2],
    }, const Duration(seconds: 5));
    if (response?.status != 200) return null;
    try {
      return TorrentHealth.fromJson(jsonDecode(response!.body) as Map<String, dynamic>);
    } on Object {
      return null;
    }
  }

  Future<({int status, String body})?> _ask(
    String path,
    Map<String, String> query,
    Duration wait,
  ) async {
    final http = HttpClient();
    try {
      final request = await http.getUrl(
        Uri.http('127.0.0.1:$_port', path, {'token': _token, ...query}),
      );
      final response = await request.close().timeout(wait);
      final body = await response.transform(utf8.decoder).join().timeout(wait);
      return (status: response.statusCode, body: body);
    } on Object {
      return null;
    } finally {
      http.close(force: true);
    }
  }

  // Closing its input tells the helper to stop and delete what it downloaded.
  Future<void> stop() async {
    await _helper.stdin.close();
  }
}

// A torrent as the helper sees it: peers sending to this device now (and how many of them have
// the whole film), peers still being reached, every peer heard of, the speed in bytes a second,
// and the bytes here of the film's.
class TorrentHealth {
  const TorrentHealth({
    this.peers = 0,
    this.seeders = 0,
    this.connecting = 0,
    this.seen = 0,
    this.speed = 0,
    this.have = 0,
    this.total = 0,
  });

  factory TorrentHealth.fromJson(Map<String, dynamic> j) {
    int n(String key) => (j[key] as num?)?.toInt() ?? 0;
    return TorrentHealth(
      peers: n('peers'),
      seeders: n('seeders'),
      connecting: n('connecting'),
      seen: n('seen'),
      speed: n('speed'),
      have: n('have'),
      total: n('total'),
    );
  }

  final int peers, seeders, connecting, seen, speed, have, total;
}

// Watches a torrent while it starts and plays, so nobody waits on one that won't carry the film.
// [read] is given each reading of the helper (every few seconds); it returns why to move on to
// another copy, or null to keep going.
class TorrentWatch {
  TorrentWatch({required this.opened, this.minutes});

  final DateTime opened;
  // The film's length, to know the speed it needs.
  final int? minutes;
  final _speeds = <(DateTime, int)>[];
  TorrentHealth? last;

  // The speed the film needs to play without pausing: its size over its length.
  double? get need {
    final m = minutes, total = last?.total ?? 0;
    return m == null || m <= 0 || total <= 0 ? null : total / (m * 60);
  }

  // The average speed over the last [over].
  double average(DateTime now, Duration over) {
    final recent = _speeds.where((r) => now.difference(r.$1) <= over).toList();
    if (recent.isEmpty) return 0;
    return recent.fold<int>(0, (a, r) => a + r.$2) / recent.length;
  }

  // [left] is how much of the film is still to play, when the player knows.
  String? read(TorrentHealth h, {required DateTime now, required bool started, Duration? left}) {
    last = h;
    _speeds
      ..add((now, h.speed))
      ..removeWhere((r) => now.difference(r.$1) > const Duration(minutes: 2));
    final since = now.difference(opened);
    final need = this.need;
    if (h.have >= h.total && h.total > 0) return null;
    if (!started) {
      // Nobody sending after 20 seconds, and nobody even heard of: no one is sharing it.
      if (since >= const Duration(seconds: 20) && h.peers == 0 && h.seen == 0) {
        return 'No one is sharing this torrent';
      }
      // Peers known but none sending after 30 seconds.
      if (since >= const Duration(seconds: 30) && h.peers == 0) {
        return 'No one is sending this torrent';
      }
      // Arriving, but at under a third of what the film needs.
      if (since >= const Duration(seconds: 35) &&
          need != null &&
          average(now, const Duration(seconds: 20)) < need / 3) {
        return 'The torrent is too slow for this film';
      }
      return null;
    }
    // Playing: over the last minute, well under what the film needs, so it will keep pausing.
    // Unless enough is already here: what's still to come arrives, at this speed, before the
    // film reaches it.
    final speed = average(now, const Duration(minutes: 1));
    if (since >= const Duration(seconds: 90) && need != null && speed < need * 0.6) {
      final toCome = h.total - h.have;
      if (left != null && speed > 0 && toCome / speed < left.inSeconds) return null;
      return 'The torrent is too slow for this film';
    }
    return null;
  }
}

// Internet Archive offers a torrent of every item, named after it.
String? archiveTorrent(String address) {
  final found = RegExp(r'^https://archive\.org/download/([^/]+)/').firstMatch(address);
  if (found == null) return null;
  final item = found[1]!;
  return 'https://archive.org/download/$item/${item}_archive.torrent';
}
