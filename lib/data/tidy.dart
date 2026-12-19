// Clears what Watcher wrote on this device and no longer needs, so it doesn't sit taking room:
// leftovers of catalogue updates, app updates already installed, unfinished parts no download
// owns, temporary files a crash left behind, the fast lane's and the torrent helper's files from
// an earlier run, files of features Watcher no longer has, and per-title settings of titles long
// gone. Run once a minute or so after each
// start (App.tidySoon), away from the screen's thread, and not while a film starts or plays.
// Never touched: the catalogue in use, downloads, My list, history, settings, the picture store
// (it keeps itself under its limit), and anything outside Watcher's own folders. Each rule waits
// long enough (an hour, a day, a week) that nothing still being written is taken.
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../player/prefs.dart';
import '../player/skip_store.dart';
import '../shell/update_check.dart' show isNewer;
import 'catalogue.dart' show hasColumn, unpack;
import 'catalogue_file.dart' show checkCatalogue, sqliteSidecars;

const _hour = Duration(hours: 1);
const _day = Duration(days: 1);
const _week = Duration(days: 7);
// A series' sound prints, as intro_prints.dart keeps them.
const _printsKept = Duration(days: 60);
// Skip times the service sent for a series nobody here has kept or watched.
const _skipsKept = Duration(days: 90);

// Where Watcher keeps things on this device.
class TidyPlaces {
  const TidyPlaces({
    required this.support,
    required this.cache,
    required this.temp,
    required this.version,
    required this.started,
    this.catalogue,
    this.catalogueUpdating = false,
    this.downloads,
    this.downloadsKept = const {},
    this.oldPictures,
  });

  // The app's own folders, and the system's temporary one (where only files named watcher-* are
  // Watcher's).
  final String support, cache, temp;
  // This app's version: update packages up to it are installed.
  final String version;
  // When this run of the app started: fast-lane stores from before are an earlier run's.
  final DateTime started;
  // The catalogue in use (watcher.db).
  final String? catalogue;
  // Whether a newer catalogue is being fetched or patched as tidying starts: its leftovers are
  // then its working files (a patch copies watcher.db.next, which keeps the old file's time on
  // some systems), and stay.
  final bool catalogueUpdating;
  // Watcher's own downloads folder (Downloads/Watcher), and every path a download in the list
  // owns there, as [tidyKey] gives them. Null when the list couldn't be read: nothing is taken.
  final String? downloads;
  final Set<String> downloadsKept;
  // Android's picture store from before it moved to the app's own files.
  final String? oldPictures;
}

// What went, by kind, in bytes.
class Tidied {
  final bytes = <String, int>{};
  int items = 0;

  int get total => bytes.values.fold(0, (a, b) => a + b);

  void add(String what, int size) {
    bytes[what] = (bytes[what] ?? 0) + size;
    items++;
  }

  void addAll(Tidied other) {
    for (final e in other.bytes.entries) {
      bytes[e.key] = (bytes[e.key] ?? 0) + e.value;
    }
    items += other.items;
  }

  // The one line the log gets.
  String get line => items == 0
      ? 'watcher-tidy: nothing to clear'
      : 'watcher-tidy: freed ${_size(total)} in $items '
            '(${bytes.entries.map((e) => '${e.key} ${_size(e.value)}').join(', ')})';
}

String _size(int bytes) => bytes >= 1 << 30
    ? '${(bytes / (1 << 30)).toStringAsFixed(1)} GB'
    : bytes >= 1 << 20
    ? '${(bytes / (1 << 20)).toStringAsFixed(1)} MB'
    : '${(bytes / 1024).ceil()} KB';

// A path as compared with another: Windows writes the same file with \ or / and any case.
String tidyKey(String path) {
  final n = p.normalize(path);
  return Platform.isWindows ? n.toLowerCase() : n;
}

// The files and folders part of tidying, on a thread of its own.
Future<Tidied> tidyFilesAway(TidyPlaces at) => Isolate.run(() => tidyFiles(at));

// Every rule in turn; one that fails is tried again at the next start.
Tidied tidyFiles(TidyPlaces at, {DateTime? now}) {
  final t = Tidied();
  final when = now ?? DateTime.now();
  for (final rule in [
    _catalogueLeftovers,
    _installedUpdates,
    _halfWritten,
    _unfinishedDownloads,
    _temporaryFiles,
    _laneLeftovers,
    _torrentLeftovers,
    _oldPrints,
    _oldPictures,
    _retiredFiles,
  ]) {
    try {
      rule(at, when, t);
    } on Object {
      // Next start.
    }
  }
  return t;
}

// Catalogue updates cut short: a patch file, a waiting copy that never got its version (or is
// the one in use already) and SQLite's journal beside it, a download part of the version in use or a week untouched. Only once
// the catalogue in use opens and reads as it should.
void _catalogueLeftovers(TidyPlaces at, DateTime now, Tidied t) {
  final db = at.catalogue;
  if (db == null || !File(db).existsSync()) return;
  if (at.catalogueUpdating) return;
  checkCatalogue(db, whole: false);
  const what = 'catalogue leftovers';
  final inUse = _read('$db.version');
  // A patch that says which version it's for is kept to carry on from, or to go in once there's
  // room, as a download's part is: until that version is in use, or for a week.
  final patch = File('$db.patch.gz'), patchVersion = File('$db.patch.gz.version');
  final patchOf = _read(patchVersion.path);
  if (patchOf == null
      ? _old(patch, _hour, now)
      : patch.existsSync() && (patchOf == inUse || _old(patch, _week, now))) {
    _remove(patch, what, t);
  }
  if (!patch.existsSync() && _old(patchVersion, _day, now)) _remove(patchVersion, what, t);
  final next = File('$db.next'), nextVersion = File('$db.next.version');
  final waiting = _read(nextVersion.path);
  // Not while a patch an hour new is beside it: that patch is going into it, and a copy keeps
  // the old file's time on macOS for the moment before it's dated now.
  final patchNew = patch.existsSync() && !_old(patch, _hour, now);
  if (_old(next, _hour, now) && !patchNew && (waiting == null || waiting == inUse)) {
    _remove(next, what, t);
    if (nextVersion.existsSync()) _remove(nextVersion, what, t);
  } else if (!next.existsSync() && _old(nextVersion, _hour, now)) {
    _remove(nextVersion, what, t);
  }
  // SQLite's journal from a patch cut short: with no waiting copy left it belongs to nothing.
  if (!next.existsSync()) {
    for (final f in sqliteSidecars(next.path)) {
      if (_old(f, _hour, now)) _remove(f, what, t);
    }
  }
  final part = File('$db.gz.part'), partVersion = File('$db.gz.part.version');
  final of = _read(partVersion.path);
  if (part.existsSync() && ((of != null && of == inUse) || _old(part, _week, now))) {
    _remove(part, what, t);
    if (partVersion.existsSync()) _remove(partVersion, what, t);
  } else if (!part.existsSync() && _old(partVersion, _day, now)) {
    _remove(partVersion, what, t);
  }
}

final _package = RegExp(r'^Watcher-(\d+\.\d+\.\d+)-');

// Update packages (and their parts) of this version or older, and a Windows copy's unpacked
// update once there's no newer package for it.
void _installedUpdates(TidyPlaces at, DateTime now, Tidied t) {
  final folder = Directory(p.join(at.support, 'updates'));
  if (!folder.existsSync()) return;
  final entries = folder.listSync(followLinks: false);
  String? versionOf(FileSystemEntity e) => _package.firstMatch(p.basename(e.path))?[1];
  final newer = entries.any((e) => isNewer(versionOf(e) ?? '0', at.version));
  for (final e in entries) {
    final v = versionOf(e);
    if (v != null ? !isNewer(v, at.version) : p.basename(e.path) == 'unpacked' && !newer) {
      _remove(e, 'installed updates', t);
    }
  }
}

// Settings and list files written beside the old copy and never swapped in (a crash, or the
// app ended mid-write): .new (safe_write.dart), .saving (save_later.dart, which the downloads
// list uses too) and .soon (the downloads list as earlier versions saved it).
const _halfWrittenEnds = ['.new', '.saving', '.soon'];

void _halfWritten(TidyPlaces at, DateTime now, Tidied t) {
  for (final dir in [at.support, p.join(at.cache, 'watcher-lane')]) {
    for (final e in _list(dir)) {
      if (e is File && _halfWrittenEnds.any(e.path.endsWith) && _old(e, _day, now)) {
        _remove(e, 'half-written files', t);
      }
    }
  }
}

final _probe = RegExp(r'^\.watcher-\d+$');

// In Watcher's own downloads folder: unfinished parts and pieces folders no download in the
// list owns, and the empty files Downloads.canWrite tries a folder with.
void _unfinishedDownloads(TidyPlaces at, DateTime now, Tidied t) {
  final root = at.downloads;
  if (root == null) return;
  const what = 'unfinished downloads';
  void walk(String dir, int depth) {
    for (final e in _list(dir)) {
      final name = p.basename(e.path);
      final owned = at.downloadsKept.contains(tidyKey(e.path));
      if (e is Directory) {
        if (!name.endsWith('.pieces')) {
          // A series' folder, then its season's.
          if (depth < 3) walk(e.path, depth + 1);
        } else if (!owned && _old(e, _day, now)) {
          _remove(e, what, t);
        }
      } else if (e is File && (name.endsWith('.part') || _probe.hasMatch(name))) {
        if (!owned && _old(e, _day, now)) _remove(e, what, t);
      }
    }
  }

  walk(root, 0);
}

final _scratch = RegExp(r'^watcher-(sub-.+\.(vtt|srt|part)|listen-\d+\.wav|print-\d+\.wav)$');

// The player's subtitles and sound samples in the system's temporary folder, the engine's store
// left by a player that crashed, and the torrent helper's folder where older versions kept it.
void _temporaryFiles(TidyPlaces at, DateTime now, Tidied t) {
  const what = 'temporary files';
  for (final e in _list(at.temp)) {
    if (e is File && _scratch.hasMatch(p.basename(e.path)) && _old(e, _day, now)) {
      _remove(e, what, t);
    }
  }
  for (final e in _list(p.join(at.temp, 'watcher-cache'))) {
    if (_old(e, _day, now)) _remove(e, what, t);
  }
  final legacy = Directory(p.join(at.temp, 'watcher-torrents'));
  // On Android the temporary folder is the cache: that's the helper's folder now.
  if (tidyKey(legacy.path) != tidyKey(p.join(at.cache, 'watcher-torrents')) &&
      _old(legacy, _day, now)) {
    _remove(legacy, 'torrent helper leftovers', t);
  }
}

final _store = RegExp(r'^(\d+)-\d+\.parts$');

// The fast lane's stores from an earlier run that ended without closing its films. A store is
// named for when it was made, so this run's are told apart, and an hour untouched besides.
void _laneLeftovers(TidyPlaces at, DateTime now, Tidied t) {
  final before = at.started.microsecondsSinceEpoch;
  for (final e in _list(p.join(at.cache, 'watcher-lane'))) {
    final made = int.tryParse(_store.firstMatch(p.basename(e.path))?[1] ?? '');
    if (e is File && made != null && made < before && _old(e, _hour, now)) {
      _remove(e, 'fast lane leftovers', t);
    }
  }
}

const _aside = 'watcher-torrents.tidy-';

// The torrent helper's folder as setTorrentFolderAside moved it.
void _torrentLeftovers(TidyPlaces at, DateTime now, Tidied t) {
  for (final e in _list(at.cache)) {
    if (e is Directory && p.basename(e.path).startsWith(_aside)) {
      _remove(e, 'torrent helper leftovers', t);
    }
  }
}

// The torrent helper empties its folder as it starts and as it ends, so with none running what's
// there is a crash's leftovers. Moved aside in one step, right after [resting] says no helper
// runs, so a helper starting later can't lose its new folder; tidyFiles deletes it. [resting] is
// asked only when there's a folder (on Android it loads the helper's library).
bool setTorrentFolderAside(String cache, bool Function() resting) {
  final folder = Directory(p.join(cache, 'watcher-torrents'));
  try {
    if (!folder.existsSync() || !resting()) return false;
    folder.renameSync(p.join(cache, '$_aside${DateTime.now().microsecondsSinceEpoch}'));
    return true;
  } on Object {
    return false;
  }
}

// A series' sound prints not added to in 60 days, as intro_prints.dart lets them go when it
// keeps one; here also at a start, for someone who no longer plays series.
void _oldPrints(TidyPlaces at, DateTime now, Tidied t) {
  for (final e in _list(p.join(at.support, 'intro-prints'))) {
    if (e is Directory && _old(e, _printsKept, now)) _remove(e, 'old intro prints', t);
  }
}

// Android's pictures from the cache folder, once the store in the app's own files is there.
void _oldPictures(TidyPlaces at, DateTime now, Tidied t) {
  final old = at.oldPictures;
  if (old == null || !Directory(p.join(at.support, 'images')).existsSync()) return;
  if (tidyKey(old) == tidyKey(p.join(at.support, 'images'))) return;
  if (Directory(old).existsSync()) _remove(Directory(old), 'old picture folder', t);
}

// Files kept by features cut on 11 Dec 2026, beside the store's file: the people followed
// (people-followed.json), Coming soon's marks of what was seen (coming.json) and the filters
// remembered for Movies, Series and Anime (filters.json). Nothing reads them now.
const retiredFiles = ['people-followed.json', 'coming.json', 'filters.json'];

void _retiredFiles(TidyPlaces at, DateTime now, Tidied t) {
  for (final name in retiredFiles) {
    final f = File(p.join(at.support, name));
    if (f.existsSync()) _remove(f, 'files no longer used', t);
  }
}

List<FileSystemEntity> _list(String dir) {
  try {
    return Directory(dir).listSync(followLinks: false);
  } on FileSystemException {
    return const [];
  }
}

String? _read(String path) {
  try {
    return File(path).readAsStringSync().trim();
  } on FileSystemException {
    return null;
  }
}

// Whether [e] is there and nothing in it was written for [age]. A folder counts as new as the
// newest file in it (its own time only when empty); one that can't be read counts as new.
bool _old(FileSystemEntity e, Duration age, DateTime now) {
  try {
    if (e is Link || !e.existsSync()) return false;
    var newest = e.statSync().modified;
    if (e is Directory) {
      final inside = [
        for (final f in e.listSync(recursive: true, followLinks: false))
          if (f is File) f.statSync().modified,
      ];
      if (inside.isNotEmpty) newest = inside.reduce((a, b) => a.isAfter(b) ? a : b);
    }
    return now.difference(newest) >= age;
  } on FileSystemException {
    return false;
  }
}

int _sizeOf(FileSystemEntity e) {
  try {
    if (e is File) return e.lengthSync();
    if (e is! Directory) return 0;
    var total = 0;
    for (final f in e.listSync(recursive: true, followLinks: false)) {
      if (f is File) total += f.lengthSync();
    }
    return total;
  } on FileSystemException {
    return 0;
  }
}

void _remove(FileSystemEntity e, String what, Tidied t) {
  if (e is Link) return;
  final size = _sizeOf(e);
  try {
    e.deleteSync(recursive: e is Directory);
    t.add(what, size);
  } on FileSystemException {
    // Held (a scan, a player): next start.
  }
}

// --- Per-title settings ---

// The settings player.json keeps per title: subtitle timing ("slug", "slug/1:2", either with
// "|subtitle"), subtitles shown, the sound track, and a series' languages.
const perTitlePrefs = ['delays', 'subtitlesFor', 'soundsFor', 'seriesLangs'];

// The title a per-title key is kept by; null for an opened file's ("file:…").
String? titleOfKey(String key) {
  if (key.startsWith('file:')) return null;
  final slug = key.split('|').first.split('/').first;
  return slug.isEmpty ? null : slug;
}

// Every title the person has anything of here: My list, history, marks and ratings, what
// another account left waiting on this device, and the titles of [downloaded] films.
Set<String> titlesKept(
  List<String> list,
  Map<String, dynamic> progress,
  Map<String, Map<String, dynamic>> parked, {
  Iterable<String> downloaded = const [],
}) {
  final kept = <String>{};
  void from(Iterable<Object?> keys) {
    for (final k in keys) {
      if (k is! String) continue;
      var key = k;
      // Marks: "#list/slug", "#seen/slug", "#rate/slug"; "#region" names no title.
      if (key.startsWith('#')) {
        final at = key.indexOf('/');
        if (at < 0) continue;
        key = key.substring(at + 1);
      }
      final slug = titleOfKey(key);
      if (slug != null) kept.add(slug);
    }
  }

  from(list);
  from(progress.keys);
  kept.addAll(downloaded);
  for (final away in parked.values) {
    if (away['list'] case final List l) from(l);
    if (away['progress'] case final Map m) from(m.keys);
  }
  return kept;
}

// [values]' per-title settings without those of [gone]: only the settings that change.
Map<String, Object?> prefsWithout(Map<String, Object?> values, Set<String> gone) => {
  for (final name in perTitlePrefs)
    if (values[name] case final Map all
        when all.keys.any((k) => k is String && gone.contains(titleOfKey(k))))
      name: {
        for (final e in all.entries)
          if (!(e.key is String && gone.contains(titleOfKey(e.key as String)))) e.key: e.value,
      },
};

// Per-title settings of titles that left the catalogue and aren't in [kept] (the list, history),
// and skip times the service sent over 90 days ago for series not in [kept]. The catalogue is
// read on a thread of its own, and only when there's something to ask it.
Future<Tidied> tidyTitles({
  required String catalogue,
  required Set<String> kept,
  required PlayerPrefs prefs,
  required SkipStore skips,
  DateTime? now,
}) async {
  final t = Tidied();
  final asked = {
    for (final name in perTitlePrefs)
      if (prefs.values[name] case final Map all)
        for (final k in all.keys)
          if (k is String) ?titleOfKey(k),
  }.difference(kept);
  final stale = skips.stale(age: _skipsKept, now: now);
  if (asked.isEmpty && stale.isEmpty) return t;
  final keptOnly = stale.isEmpty ? <String>{} : kept;
  final found = await _lookUpAway(catalogue, asked, keptOnly);
  // Worked out again from what's here now: a film may have played meanwhile.
  final gone = asked.difference(found.present);
  if (gone.isNotEmpty) {
    final before = _sizeOf(prefs.file);
    final patch = prefsWithout(prefs.values, gone);
    if (patch.isNotEmpty) {
      prefs.set(patch);
      t.add('settings of titles gone', (before - _sizeOf(prefs.file)).clamp(0, before));
    }
  }
  final drop = skips.stale(age: _skipsKept, now: now).toSet().difference(found.imdbs);
  if (drop.isNotEmpty) {
    final before = _sizeOf(skips.file);
    if (skips.forget(drop) > 0) {
      t.add('old skip times', (before - _sizeOf(skips.file)).clamp(0, before));
    }
  }
  return t;
}

// Only what it's handed goes to the other thread.
Future<({Set<String> present, Set<String> imdbs})> _lookUpAway(
  String path,
  Set<String> slugs,
  Set<String> titles,
) => Isolate.run(() => lookUpTitles(path, slugs, titles));

// Which of [slugs] the catalogue at [path] has, and the IMDb ids of [titles] (from their
// records). Throws when the catalogue doesn't read as it should, so nothing is let go by it.
({Set<String> present, Set<String> imdbs}) lookUpTitles(
  String path,
  Set<String> slugs,
  Set<String> titles,
) {
  checkCatalogue(path, whole: false);
  final db = sqlite3.open(path, mode: OpenMode.readOnly);
  try {
    final present = <String>{};
    if (slugs.isNotEmpty) {
      final has = db.prepare('SELECT 1 FROM details WHERE slug = ?');
      try {
        for (final s in slugs) {
          if (has.select([s]).isNotEmpty) present.add(s);
        }
      } finally {
        has.close();
      }
    }
    final imdbs = <String>{};
    if (titles.isNotEmpty) {
      final packed = hasColumn(db, 'details', 'packed');
      final words = packed
          ? utf8.encode(
              db.select("SELECT value FROM meta WHERE key = 'words'").firstOrNull?['value']
                      as String? ??
                  '',
            )
          : null;
      final read = db.prepare(
        'SELECT ${packed ? 'packed' : 'record'} AS r FROM details WHERE slug = ?',
      );
      try {
        for (final s in titles) {
          final value = read.select([s]).firstOrNull?['r'];
          try {
            final text = value is Uint8List ? unpack(value, words) : value as String?;
            final record = text == null ? null : jsonDecode(text);
            if (record is Map && record['tconst'] is String) imdbs.add(record['tconst'] as String);
          } on Object {
            // A record that won't read keeps nothing.
          }
        }
      } finally {
        read.close();
      }
    }
    return (present: present, imdbs: imdbs);
  } finally {
    db.close();
  }
}
