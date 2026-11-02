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

  // One helper for the whole visit, started the first time a torrent plays. Null if it's missing.
  static Future<Torrents?> get shared => _started ??= _start();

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
    final cache = '${(await getTemporaryDirectory()).path}/watcher-torrents';
    final token = List.generate(
      24,
      (_) => Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final helper = await Process.start(
      program,
      [cache, token, if (sites != null) sites!.join(',')],
      // An Android app has no home folder, and the helper keeps its peer list under one.
      environment: Platform.isAndroid
          ? {'HOME': (await getApplicationSupportDirectory()).path}
          : null,
    );
    try {
      final line = await helper.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .firstWhere((l) => l.startsWith('port '))
          .timeout(const Duration(seconds: 15));
      return Torrents._(helper, int.parse(line.substring(5)), token);
    } on Object {
      helper.kill();
      return null;
    }
  }

  // The local address the player reads the film from, or null if it wouldn't open.
  Future<String?> open(String torrentUrl, {int? file}) async {
    final http = HttpClient();
    try {
      final request = await http.getUrl(
        Uri.http('127.0.0.1:$_port', '/open', {
          'token': _token,
          'src': torrentUrl,
          if (file != null) 'file': '$file',
        }),
      );
      final response = await request.close().timeout(const Duration(seconds: 60));
      final body = await response.transform(utf8.decoder).join();
      return response.statusCode == 200 ? body : null;
    } on Object {
      return null;
    } finally {
      http.close(force: true);
    }
  }

  // Closing its input tells the helper to stop and delete what it downloaded.
  Future<void> close() async {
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
