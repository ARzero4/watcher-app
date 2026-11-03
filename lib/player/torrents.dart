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

// Internet Archive offers a torrent of every item, named after it.
String? archiveTorrent(String address) {
  final found = RegExp(r'^https://archive\.org/download/([^/]+)/').firstMatch(address);
  if (found == null) return null;
  final item = found[1]!;
  return 'https://archive.org/download/$item/${item}_archive.torrent';
}
