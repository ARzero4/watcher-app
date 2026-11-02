// Keeps watcher.db on this device current. The first copy has to arrive before anything can
// show. Later versions download quietly and take over at the next start. A broken download
// resumes where it stopped.
import 'dart:io';

import '../access/access_client.dart';

class CatalogueFile {
  CatalogueFile(this.api, this.path);

  final Api api;
  final String path;
  bool _downloading = false;

  File get _db => File(path);
  File get _next => File('$path.next');
  File get _part => File('$path.gz.part');
  File get _version => File('$path.version');
  File get _nextVersion => File('$path.next.version');

  bool get present => _db.existsSync();

  // Puts a finished update in place. Called before the database is opened.
  Future<void> adoptUpdate() async {
    if (await _next.exists() && await _nextVersion.exists()) {
      await _next.rename(path);
      await _nextVersion.rename(_version.path);
    }
  }

  Future<String?> _local() async => await _version.exists() ? _version.readAsString() : null;

  // Returns null once this device is current, or a message saying what went wrong.
  Future<String?> update({void Function(double)? onProgress}) async {
    if (_downloading) return null;
    final info = await api.send('GET', '/v1/catalogue');
    if (!info.ok) return info.message;
    final version = info.data['version'] as String;
    if (version == await _local()) return null;
    _downloading = true;
    try {
      await _download(info.data['bytes'] as int, onProgress);
      await _unpack(version);
      if (!present) await adoptUpdate();
      return null;
    } on IOException {
      return 'The download stopped. Check your connection and try again.';
    } on FormatException {
      if (await _part.exists()) await _part.delete();
      return 'The download was damaged. Try again.';
    } finally {
      _downloading = false;
    }
  }

  Future<void> _download(int total, void Function(double)? onProgress) async {
    final have = await _part.exists() ? await _part.length() : 0;
    if (have >= total) return;
    final request = await api.http.getUrl(Uri.parse('${api.address}/v1/catalogue/file'));
    request.headers.set('authorization', api.authHeader['authorization']!);
    if (have > 0) request.headers.set(HttpHeaders.rangeHeader, 'bytes=$have-');
    final response = await request.close();
    if (response.statusCode != 200 && response.statusCode != 206) {
      await response.drain<void>();
      throw HttpException('The catalogue answered ${response.statusCode}');
    }
    var done = response.statusCode == 206 ? have : 0;
    final sink = _part.openWrite(mode: done > 0 ? FileMode.append : FileMode.write);
    try {
      await for (final chunk in response) {
        sink.add(chunk);
        done += chunk.length;
        onProgress?.call(done / total);
      }
    } finally {
      await sink.close();
    }
    if (done < total) throw const HttpException('The download ended early');
  }

  Future<void> _unpack(String version) async {
    await _part.openRead().transform(gzip.decoder).pipe(_next.openWrite());
    await _nextVersion.writeAsString(version);
    await _part.delete();
  }
}
