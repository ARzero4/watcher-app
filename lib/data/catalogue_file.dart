// Keeps watcher.db on this device current. The first copy has to arrive before anything can
// show. Later versions download quietly and take over at the next start. A broken download
// resumes where it stopped.
import 'dart:async';
import 'dart:io';

import '../access/access_client.dart';
import 'safe_write.dart';

const _idle = Duration(seconds: 30);

// The shape of catalogue this app reads (tool/build-db.mjs writes it as `format`). A file in a
// newer shape isn't downloaded until the app is updated.
const catalogueFormat = 1;

class CatalogueFile {
  CatalogueFile(this.api, this.path);

  final Api api;
  final String path;
  // The download under way, which a second caller waits for rather than taking as finished.
  Future<String?>? _running;
  void Function(double)? _onProgress;

  File get _db => File(path);
  File get _next => File('$path.next');
  File get _part => File('$path.gz.part');
  // Which version the part is of, so a newer one never carries on from an older one's bytes.
  File get _partVersion => File('$path.gz.part.version');
  File get _version => File('$path.version');
  File get _nextVersion => File('$path.next.version');

  bool get present => _db.existsSync();

  // A newer catalogue, downloaded and waiting to take over.
  bool get ready => _next.existsSync() && _nextVersion.existsSync();

  // The version in use, or null before the first.
  Future<String?> get version => _local();

  // Puts a finished update in place. Called before the database is opened. A file another
  // program holds (an antivirus scan, a second Watcher) leaves the old copy in use, and the
  // update is tried again at the next start rather than stopping this one.
  Future<void> adoptUpdate() async {
    try {
      if (await _next.exists() && await _nextVersion.exists()) {
        await _next.rename(path);
        await _nextVersion.rename(_version.path);
      }
    } on FileSystemException {
      // Next time.
    }
  }

  // The same, in one step with nothing else let in between, for a catalogue taken over while
  // the app is open (see App.useNewCatalogue).
  void adoptUpdateSync() {
    try {
      if (_next.existsSync() && _nextVersion.existsSync()) {
        _next.renameSync(path);
        _nextVersion.renameSync(_version.path);
      }
    } on FileSystemException {
      // Next time.
    }
  }

  Future<String?> _local() async => await _version.exists() ? _version.readAsString() : null;

  // Returns null once this device is current, or a message saying what went wrong.
  Future<String?> update({void Function(double)? onProgress}) {
    if (onProgress != null) _onProgress = onProgress;
    return _running ??= _update().whenComplete(() => _running = null);
  }

  Future<String?> _update() async {
    final info = await api.send('GET', '/v1/catalogue');
    if (!info.ok) return info.message;
    final version = info.data['version'] as String;
    if (version == await _local()) return null;
    // A catalogue in a shape this app can't read yet waits for an app that can; the one in use
    // stays. Files from before the shape was numbered are the first shape.
    final format = info.data['format'];
    if (format is int && format > catalogueFormat) {
      return 'A newer catalogue needs the latest Watcher.';
    }
    try {
      await _download(info.data['bytes'] as int, version);
      await _unpack(version);
      if (!present) await adoptUpdate();
      return null;
    } on FileSystemException catch (e) {
      // Out of space, the download so far is kept (only what was being unpacked goes), so the
      // next try carries on from it once there's room.
      final full = diskFull(e);
      await _discard(keepPart: full);
      return full
          ? 'This device is out of space. Free up some room and try again.'
          : 'Watcher couldn’t save the catalogue on this device. Try again.';
    } on IOException {
      return 'The download stopped. Check your connection and try again.';
    } on TimeoutException {
      return 'The download stopped. Check your connection and try again.';
    } on FormatException {
      await _discard();
      return 'The download was damaged. Try again.';
    }
  }

  // Half-made files take room and would be picked up again; they go.
  Future<void> _discard({bool keepPart = false}) async {
    for (final f in [if (!keepPart) ...[_part, _partVersion], _next, _nextVersion]) {
      try {
        if (await f.exists()) await f.delete();
      } on FileSystemException {
        // Gone or held; the next try writes over it.
      }
    }
  }

  Future<void> _download(int total, String version) async {
    var have = await _part.exists() ? await _part.length() : 0;
    final of = await _partVersion.exists() ? await _partVersion.readAsString() : null;
    // A part of another version, or longer than this one, is no start for it.
    if (have > 0 && (of != version || have > total)) {
      await _part.delete();
      have = 0;
    }
    if (have == total) return;
    if (have == 0) await _partVersion.writeAsString(version);
    final response = await api
        .open('/v1/catalogue/file', headers: {if (have > 0) HttpHeaders.rangeHeader: 'bytes=$have-'})
        .timeout(_idle);
    if (response.statusCode != 200 && response.statusCode != 206) {
      await response.drain<void>();
      throw HttpException('The catalogue answered ${response.statusCode}');
    }
    var done = response.statusCode == 206 ? have : 0;
    final sink = _part.openWrite(mode: done > 0 ? FileMode.append : FileMode.write);
    try {
      // A connection that goes quiet (a phone losing its signal) stops rather than waits forever.
      await for (final chunk in response.timeout(_idle)) {
        sink.add(chunk);
        done += chunk.length;
        _onProgress?.call(done / total);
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
    if (await _partVersion.exists()) await _partVersion.delete();
  }
}
