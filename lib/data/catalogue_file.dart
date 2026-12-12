// Keeps watcher.db on this device current. The first copy has to arrive before anything can
// show. Later versions download quietly and take over at the next start. A broken download
// resumes where it stopped.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart'
    show InputFileStream, OutputFileStream, ZstdDecoder, zstdCodec;
import 'package:sqlite3/sqlite3.dart';

import '../access/access_client.dart';
import 'catalogue.dart' show hasColumn, unpack;
import 'safe_write.dart';

const _idle = Duration(seconds: 30);

// The shape of catalogue this app reads (tool/build-db.mjs writes it as `format`). A file in a
// newer shape isn't downloaded until the app is updated. 2 packs each title's details and
// episodes and gives the filters' facts columns of their own; 3 keeps each person once
// (people.dart) and comes zstd-compressed. This app reads 1 and 2 as well (without people), and
// asks for 3 by name (?format=3): the service sends older apps format 2 while it builds both.
const catalogueFormat = 3;
const _asking = '?format=$catalogueFormat';

// Said when the catalogue on offer is in a newer shape: the start screen then offers the update.
const newerCatalogueNeedsApp = 'A newer catalogue needs the latest Watcher.';

class CatalogueFile {
  CatalogueFile(this.api, this.path);

  final Api api;
  final String path;
  // The download under way, which a second caller waits for rather than taking as finished.
  Future<String?>? _running;

  // True while a newer catalogue is being fetched, patched or unpacked.
  bool get updating => _running != null;
  void Function(double)? _onProgress;

  File get _db => File(path);
  File get _next => File('$path.next');
  // gzip or zstd, whichever the service sent (unpackCatalogue tells them apart); the names are
  // older than zstd.
  File get _part => File('$path.gz.part');
  // Which version the part is of, so a newer one never carries on from an older one's bytes.
  File get _partVersion => File('$path.gz.part.version');
  File get _version => File('$path.version');
  File get _nextVersion => File('$path.next.version');
  File get _patch => File('$path.patch.gz');
  // Which version the patch (or the part of it here) is for, so a download cut short, or a patch
  // that couldn't go in for want of room, carries on rather than comes again.
  File get _patchVersion => File('$path.patch.gz.version');

  // The room left on the catalogue's drive (null: can't be told), for a test to stand in for.
  static Future<int?> Function(String folder) freeSpace = (_) async => null;

  // Out of room at the last try: the looks Watcher makes by itself wait a while before trying
  // again (App.lookForCatalogue), longer each time, up to [_mostRoomWait].
  DateTime? _noRoomAt;
  var _noRoomWait = const Duration(minutes: 30);
  static const _mostRoomWait = Duration(hours: 12);

  // Whether a look made by itself should wait, after the device was out of room.
  bool waitingForRoom([DateTime? now]) {
    final at = _noRoomAt;
    return at != null && (now ?? DateTime.now()).difference(at) < _noRoomWait;
  }

  void _outOfRoom() {
    final first = _noRoomAt == null;
    _noRoomAt = DateTime.now();
    if (!first) {
      final twice = _noRoomWait * 2;
      _noRoomWait = twice > _mostRoomWait ? _mostRoomWait : twice;
    }
  }

  static const _noRoom = 'This device is out of space. Free up some room and try again.';
  // What SQLite writes beside the waiting copy while a patch goes in. One left by an app closed
  // mid-patch is a hot journal: SQLite would roll it into the next copy (or refuse to open it
  // read-only), so it goes before anything is written there.
  List<File> get _nextJournals => sqliteSidecars(_next.path);

  bool get present => _db.existsSync();

  // A newer catalogue, downloaded and waiting to take over.
  bool get ready => _next.existsSync() && _nextVersion.existsSync();

  // The version in use, or null before the first.
  Future<String?> get version => _local();

  // Puts a finished update in place. Called before the database is opened. A file another
  // program holds (an antivirus scan, a second Watcher) leaves the old copy in use, and the
  // update is tried again at the next start rather than stopping this one.
  Future<void> adoptUpdate() async => adoptUpdateSync();

  // The same, in one step with nothing else let in between, for a catalogue taken over while
  // the app is open (see App.useNewCatalogue). False when the file couldn't be put in place.
  // Once the database is renamed it has taken over, whatever happens to the version file: that
  // is written again from the database's own version, so the two can't disagree.
  bool adoptUpdateSync() {
    try {
      if (!_next.existsSync() || !_nextVersion.existsSync()) return false;
      _next.renameSync(path);
    } on FileSystemException {
      // Next time.
      return false;
    }
    try {
      final named = versionIn(path) ?? _nextVersion.readAsStringSync();
      writeSafely(_version, named);
    } on Object {
      // The database says which it is (_local), so a version file not written is no matter.
    }
    try {
      _nextVersion.deleteSync();
    } on FileSystemException {
      // Left for tidying (tidy.dart).
    }
    return true;
  }

  // The version in use: the database's own (its meta), or with none readable the file beside it.
  Future<String?> _local() async {
    if (present) {
      if (versionIn(path) case final named?) return named;
    }
    return await _version.exists() ? _version.readAsString() : null;
  }

  Future<String?> _waiting() async {
    try {
      return await _nextVersion.readAsString();
    } on FileSystemException {
      return null;
    }
  }

  // Before anything is written to the waiting file it stops counting as ready, so it can't be
  // taken over half written.
  Future<void> _unready() async {
    if (await _nextVersion.exists()) await _nextVersion.delete();
  }

  // Called at start, after adoptUpdate and before the catalogue is opened: one in use that won't
  // open, or lacks what every page reads, would leave every page broken with no way back, so
  // it goes, and the start screen fetches a whole new one. A file another program holds is left
  // alone; it's only damage that drops it.
  Future<bool> dropIfBroken() async {
    if (!present) return false;
    try {
      // A few small reads, before anything is on screen.
      checkCatalogue(path, whole: false);
      return false;
    } on FormatException {
      for (final f in [_db, _version]) {
        try {
          if (await f.exists()) await f.delete();
        } on FileSystemException {
          // Held: tried again at the next start.
        }
      }
      return true;
    } on Object {
      // Busy or held, not damaged: kept.
      return false;
    }
  }

  // Returns null once this device is current, or a message saying what went wrong. Progress is
  // told to [onProgress] for this download only, not to later ones.
  Future<String?> update({void Function(double)? onProgress}) {
    if (onProgress != null) _onProgress = onProgress;
    return _running ??= _update()
        // Anything unforeseen (an answer not shaped as expected, a file held by another
        // program) still ends with a message, so the start screen offers Try again.
        .catchError((Object _) => 'Watcher couldn’t get the catalogue ready. Try again.')
        .whenComplete(() {
          _running = null;
          _onProgress = null;
        });
  }

  // The note says one version and the file another for a few seconds while a catalogue is
  // published. Each download names the version it's for (?v=), and a service that's serving
  // another answers 409: the note is read again and the download starts over for that one, a
  // few times at most, rather than join two versions or throw a finished one away.
  Future<String?> _update() async {
    for (var tries = 1; ; tries++) {
      try {
        return await _updateOnce();
      } on _Moved {
        if (tries >= 3) return 'The catalogue is being updated. Try again in a minute.';
      }
    }
  }

  Future<String?> _updateOnce() async {
    final info = await api.send('GET', '/v1/catalogue$_asking');
    if (!info.ok) return info.message;
    final version = info.data['version'] as String;
    if (version == await _local()) return null;
    // One downloaded and waiting to take over is this version: nothing to fetch. Fetching it
    // again would write over the waiting file while it could be taken over half written.
    if (ready && await _waiting() == version) return null;
    // A catalogue in a shape this app can't read yet waits for an app that can; the one in use
    // stays. Files from before the shape was numbered are the first shape.
    final format = info.data['format'];
    if (format is int && format > catalogueFormat) {
      return newerCatalogueNeedsApp;
    }
    // A device on the catalogue just before downloads only what changed (tool/build-patch.mjs),
    // about a fifth of the whole. A patch that's damaged, refused or won't apply brings the whole
    // file instead; a connection that drops or stalls only stops it, to be tried again later
    // (the whole file would cost about five times the data on the same poor connection).
    final patch = info.data['patch'];
    if (present &&
        patch is Map &&
        patch['bytes'] is int &&
        patch['from'] is String &&
        patch['from'] == await _local()) {
      // [keepPatch]: the patch (or the part of it here) stays, to carry on from or go in once
      // there's room; the half-made copy always goes.
      Future<void> clear({bool keepPatch = false}) async {
        for (final f in [
          if (!keepPatch) ...[_patch, _patchVersion],
          _next,
          _nextVersion,
          ..._nextJournals,
        ]) {
          try {
            if (await f.exists()) await f.delete();
          } on FileSystemException {
            // Overwritten by the whole file.
          }
        }
      }

      try {
        await _patched(patch['bytes'] as int, patch['from'] as String, version);
        _noRoomAt = null;
        _noRoomWait = const Duration(minutes: 30);
        return null;
      } on _Moved {
        await clear();
        rethrow;
      } on _NoRoom {
        // Not even started: the whole file, five times the size, would fit no better.
        _outOfRoom();
        return _noRoom;
      } on FileSystemException catch (e) {
        final full = diskFull(e);
        await clear(keepPatch: full);
        if (full) _outOfRoom();
        return full ? _noRoom : 'Watcher couldn’t save the catalogue on this device. Try again.';
      } on SqliteException catch (e) {
        // SQLite ran out of room putting the patch in: the patch stays for when there's room,
        // and the whole file isn't fetched instead. Any other error brings the whole file.
        final full = e.resultCode & 0xff == _sqliteFull;
        await clear(keepPatch: full);
        if (full) {
          _outOfRoom();
          return _noRoom;
        }
      } on IOException {
        // Carried on from where it stopped, next time.
        await clear(keepPatch: true);
        return 'The download stopped. Check your connection and try again.';
      } on TimeoutException {
        await clear(keepPatch: true);
        return 'The download stopped. Check your connection and try again.';
      } on Object {
        await clear();
      }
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
    for (final f in [
      if (!keepPart) ...[_part, _partVersion],
      _next,
      _nextVersion,
      ..._nextJournals,
    ]) {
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
        .open(
          '/v1/catalogue/file$_asking&v=${Uri.encodeQueryComponent(version)}',
          headers: {if (have > 0) HttpHeaders.rangeHeader: 'bytes=$have-'},
        )
        .timeout(_idle);
    if (response.statusCode == 409) {
      // Another version is served now: what's here of this one is no start for it.
      await response.drain<void>();
      for (final f in [_part, _partVersion]) {
        if (await f.exists()) await f.delete();
      }
      throw const _Moved();
    }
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

  // The patch, applied to a copy of the catalogue in use, away from the screen's thread. The
  // copy waits to take over like a whole download.
  Future<void> _patched(int total, String from, String version) async {
    // A patch of another version, or longer than this one, is no start for it.
    var have = await _patch.exists() ? await _patch.length() : 0;
    final of = await _patchVersion.exists() ? await _patchVersion.readAsString() : null;
    if (have > 0 && (of != version || have > total)) {
      await _patch.delete();
      have = 0;
    }
    // Room for the patch, the copy it goes into and SQLite's journal beside that copy, which
    // can come to the copy's size again: checked before anything is fetched, so a full device
    // doesn't download the patch only to throw it away, every half hour.
    final free = await freeSpace(_db.parent.path).catchError((Object _) => null);
    if (free != null && free < await _db.length() * 2 + (total - have)) throw const _NoRoom();
    if (have < total) await _fetchPatch(total, have, version);
    await _unready();
    await _dropJournals();
    await _db.copy(_next.path);
    // A copy keeps the old file's time on Windows and macOS: made new, so tidying (tidy.dart)
    // never takes it for an hours-old leftover while the patch goes in.
    await _next.setLastModified(DateTime.now());
    final db = _next.path, patchPath = _patch.path;
    await Isolate.run(() => applyPatch(db, patchPath, from: from, to: version));
    await Isolate.run(() => checkCatalogue(db, version: version));
    await _nextVersion.writeAsString(version);
    await _patch.delete();
    if (await _patchVersion.exists()) await _patchVersion.delete();
  }

  // The patch, from [have] bytes on when part of it is here already (as the whole file's
  // download carries on).
  Future<void> _fetchPatch(int total, int have, String version) async {
    if (have == 0) await _patchVersion.writeAsString(version);
    final response = await api
        .open(
          '/v1/catalogue/patch$_asking&v=${Uri.encodeQueryComponent(version)}',
          headers: {if (have > 0) HttpHeaders.rangeHeader: 'bytes=$have-'},
        )
        .timeout(_idle);
    if (response.statusCode == 409) {
      await response.drain<void>();
      throw const _Moved();
    }
    if (response.statusCode != 200 && response.statusCode != 206) {
      await response.drain<void>();
      // Not there (or refused): the whole file comes instead.
      throw FormatException('The catalogue patch answered ${response.statusCode}');
    }
    var done = response.statusCode == 206 ? have : 0;
    final sink = _patch.openWrite(mode: done > 0 ? FileMode.append : FileMode.write);
    try {
      await for (final chunk in response.timeout(_idle)) {
        sink.add(chunk);
        done += chunk.length;
        _onProgress?.call(done / total);
      }
    } finally {
      await sink.close();
    }
    if (done != total) throw const HttpException('The patch download ended early');
  }

  // Throws when one is held, so nothing is written where SQLite could roll it back in.
  Future<void> _dropJournals() async {
    for (final f in _nextJournals) {
      if (await f.exists()) await f.delete();
    }
  }

  // Unpacked away from the screen's thread, then checked before it's let take over: one that
  // doesn't pass goes, with the download, and the next try fetches it afresh.
  Future<void> _unpack(String version) async {
    await _unready();
    await _dropJournals();
    final part = _part.path, db = _next.path;
    await Isolate.run(() => unpackCatalogue(part, db));
    await Isolate.run(() => checkCatalogue(db, version: version));
    await _nextVersion.writeAsString(version);
    await _part.delete();
    if (await _partVersion.exists()) await _partVersion.delete();
  }
}

// The service serves another version than the note said (409, while one is published).
class _Moved implements Exception {
  const _Moved();
}

// Too little room on the device for the patch to go in.
class _NoRoom implements Exception {
  const _NoRoom();
}

// SQLite's "database or disk is full".
const _sqliteFull = 13;

// What a download is, by its first bytes: gzip (format 1 and 2, and what an older service
// sends) or zstd (format 3).
enum _Packing { gzip, zstd }

Future<_Packing> _packingOf(String path) async {
  final file = await File(path).open();
  try {
    final head = await file.read(4);
    if (head.length >= 2 && head[0] == 0x1f && head[1] == 0x8b) return _Packing.gzip;
    if (head.length == 4 &&
        head[0] == 0x28 &&
        head[1] == 0xb5 &&
        head[2] == 0x2f &&
        head[3] == 0xfd) {
      return _Packing.zstd;
    }
    throw const FormatException('The download is neither gzip nor zstd');
  } finally {
    await file.close();
  }
}

// The files SQLite may keep beside the database at [path]: its rollback journal, and a WAL's.
List<File> sqliteSidecars(String path) => [
  for (final end in const ['-journal', '-wal', '-shm']) File('$path$end'),
];

// The downloaded catalogue at [from], unpacked to [to]. zstd is read by archive's decoder, in
// Dart: about 0.8 s for 190 MB on a desktop, a few seconds on a phone, with its checksum checked.
// Damage throws a FormatException.
Future<void> unpackCatalogue(String from, String to) async {
  if (await _packingOf(from) == _Packing.gzip) {
    await File(from).openRead().transform(gzip.decoder).pipe(File(to).openWrite());
    return;
  }
  final input = InputFileStream(from);
  final output = OutputFileStream(to);
  try {
    ZstdDecoder().decodeStream(input, output, verify: true);
  } finally {
    await input.close();
    await output.close();
  }
}

// Whether the catalogue at [path] opens and holds what every page reads: the genres, at least
// one title, and the [version] it should be. [whole] also has SQLite read the whole file for
// damage, which takes a moment, so it's done for a new file, not at every start. Throws a
// FormatException when it doesn't pass.
void checkCatalogue(String path, {String? version, bool whole = true}) {
  // For the file in use, only one SQLite finds damaged (CORRUPT) or not a database at all
  // (NOTADB) is damage. Any other error (busy or locked by another program, can't open, a passing
  // read error, out of memory, no permission) is passed on as it is, and the file is kept. A new
  // file ([version] given) is only Watcher's own, just written: any error at all (a table it
  // lacks, a journal it can't roll back) means it isn't the catalogue, and it's fetched afresh
  // rather than unpacked and refused again at every try.
  bool held(SqliteException e) => version == null && !const {11, 26}.contains(e.resultCode & 0xff);
  final Database db;
  try {
    db = sqlite3.open(path, mode: OpenMode.readOnly);
  } on SqliteException catch (e) {
    if (held(e)) rethrow;
    throw const FormatException('The catalogue won’t open');
  }
  try {
    if (whole) {
      final said = db.select('PRAGMA quick_check');
      if (said.isEmpty || said.first.values.first != 'ok') {
        throw const FormatException('The catalogue is damaged');
      }
    }
    final genres = db.select("SELECT page FROM pages WHERE key = 'genres'");
    final page = genres.isEmpty ? null : genres.first['page'];
    if (page is! String || jsonDecode(page) is! List) {
      throw const FormatException('The catalogue has no genres');
    }
    if (db.select('SELECT 1 FROM titles LIMIT 1').isEmpty) {
      throw const FormatException('The catalogue has no titles');
    }
    // A packed catalogue's details must unpack with the dictionary it carries.
    if (hasColumn(db, 'details', 'packed')) {
      final words = db.select("SELECT value FROM meta WHERE key = 'words'");
      final first = db.select('SELECT packed FROM details LIMIT 1');
      final dictionary = words.isEmpty ? null : words.first['value'];
      final packed = first.isEmpty ? null : first.first['packed'];
      try {
        if (dictionary is! String || packed is! Uint8List) throw const FormatException();
        jsonDecode(unpack(packed, utf8.encode(dictionary)));
      } on Object {
        throw const FormatException('The catalogue’s details can’t be read');
      }
    }
    if (version != null) {
      final named = db.select("SELECT value FROM meta WHERE key = 'version'");
      if (named.isEmpty || named.first['value'] != version) {
        throw const FormatException('The catalogue isn’t the version it should be');
      }
    }
  } on SqliteException catch (e) {
    if (held(e)) rethrow;
    throw const FormatException('The catalogue can’t be read');
  } finally {
    db.close();
  }
}

// The version a catalogue file names in its meta, or null when it can't be read.
String? versionIn(String path) {
  try {
    final db = sqlite3.open(path, mode: OpenMode.readOnly);
    try {
      final named = db.select("SELECT value FROM meta WHERE key = 'version'");
      final v = named.isEmpty ? null : named.first['value'];
      return v is String && v.isNotEmpty ? v : null;
    } finally {
      db.close();
    }
  } on Object {
    return null;
  }
}

// A value as a patch line carries it: packed bytes (format 2's details and episodes) come as
// {"b": base64}, everything else as itself.
Object? _cell(Object? v) {
  if (v is! Map) return v;
  final b = v['b'];
  if (v.length != 1 || b is! String) throw const FormatException('A patch value isn’t one');
  return base64Decode(b);
}

// The tables a patch may touch, and the shape of a column name; anything else is refused.
const _patchTables = {
  'meta',
  'titles',
  'details',
  'episodes',
  'ranks',
  'pages',
  'segments',
  'people',
  'persons',
  'credits',
};
final _columnName = RegExp(r'^[a-z_]+$');

// Applies a patch (see tool/build-patch.mjs) to the catalogue at [dbPath], all of it or none:
// it must be from [from], to [to], whole to its last line, and leave the catalogue naming [to].
Future<void> applyPatch(
  String dbPath,
  String patchPath, {
  required String from,
  required String to,
}) async {
  final db = sqlite3.open(dbPath);
  try {
    // The copy it's applied to must be the catalogue it was made from: one taken over in
    // between (App.useNewCatalogue) would come out mixed, and still name the new version.
    final base = db.select("SELECT value FROM meta WHERE key = 'version'");
    if (base.isEmpty || base.first['value'] != from) {
      throw const FormatException('The patch is for another catalogue');
    }
    db.execute('BEGIN');
    var lines = 0;
    var ended = false;
    // gzip for format 2, zstd for 3.
    final packing = await _packingOf(patchPath);
    final lineStream = File(patchPath)
        .openRead()
        .transform(packing == _Packing.gzip ? gzip.decoder : zstdCodec.decoder)
        .transform(utf8.decoder)
        .transform(const LineSplitter());
    await for (final text in lineStream) {
      if (text.isEmpty) continue;
      if (ended) throw const FormatException('The patch goes on past its end');
      lines++;
      final line = jsonDecode(text);
      if (line is! Map<String, dynamic>) {
        throw const FormatException('A patch line isn’t an object');
      }
      if (lines == 1) {
        if (line['from'] != from || line['to'] != to) {
          throw const FormatException('The patch is for another catalogue');
        }
        continue;
      }
      if (line['end'] == true) {
        if (line['lines'] != lines) throw const FormatException('The patch is missing lines');
        ended = true;
        continue;
      }
      final table = line['t'];
      if (table is! String || !_patchTables.contains(table)) {
        throw const FormatException('The patch names a table it shouldn’t');
      }
      List<String> names(Object? list) {
        if (list is! List ||
            list.isEmpty ||
            list.any((c) => c is! String || !_columnName.hasMatch(c))) {
          throw const FormatException('The patch names a column it shouldn’t');
        }
        return list.cast<String>();
      }

      if (line['clear'] == true) {
        db.execute('DELETE FROM $table');
      } else if (line['delete'] is List) {
        final key = names(line['key']);
        final gone = db.prepare(
          'DELETE FROM $table WHERE ${key.map((k) => '$k = ?').join(' AND ')}',
        );
        try {
          for (final values in line['delete'] as List) {
            gone.execute((values as List).cast<Object?>());
          }
        } finally {
          gone.close();
        }
      } else if (line['rows'] is List) {
        final columns = names(line['columns']);
        final put = db.prepare(
          'INSERT OR REPLACE INTO $table (${columns.join(', ')}) '
          'VALUES (${List.filled(columns.length, '?').join(', ')})',
        );
        try {
          for (final row in line['rows'] as List) {
            put.execute([for (final v in row as List) _cell(v)]);
          }
        } finally {
          put.close();
        }
      } else {
        throw const FormatException('A patch line says nothing to do');
      }
    }
    if (!ended) throw const FormatException('The patch was cut off');
    final named = db.select("SELECT value FROM meta WHERE key = 'version'");
    if (named.isEmpty || named.first['value'] != to) {
      throw const FormatException('The patched catalogue doesn’t name the new version');
    }
    db.execute('COMMIT');
  } on Object {
    try {
      db.execute('ROLLBACK');
    } on Object {
      // Nothing begun.
    }
    rethrow;
  } finally {
    db.close();
  }
}
