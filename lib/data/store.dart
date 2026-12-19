// Watch progress, My list and the chosen country, as src/lib/store.js and region.js. Saved here
// so the app opens at once, with a copy on the account for its other device.
//
// The PC and the phone each send their whole copy, so nothing is ever just deleted: a title
// that's finished or cleared keeps a marker with duration 0, and My list keeps a dated entry
// for each title added or removed (`#list/<slug>`). When the two copies meet, the newer entry
// wins, so a removal on one device isn't undone by the other. The country is dated the same way
// (`#region`), so an older choice can't undo a newer one. Every kind fits the account's
// format, which takes only time, duration and updated for each entry.
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'safe_write.dart';

const _listMark = '#list/';
const _regionMark = '#region';
// Watched, or not: `#seen/<slug>`, time 1 or 0. Its duration is 1, so it's kept for good rather
// than pruned like the list's marks, and it's never a place to resume from.
const _seenMark = '#seen/';
// Not for me: `#rate/<slug>`, time 2 (not for me) or 0 (taken back). Its duration is 1, so it's
// kept for good, as the watched mark is. Time 1 was a thumbs up, which older copies set; it
// counts for nothing now.
const _rateMark = '#rate/';
// The film at the top of Home with One film (Settings): `#home/<slug>`, time 1 for the one
// chosen, kept for good (duration 1); one chosen before is turned off (time 0, duration 0) and
// pruned in time. The newest one on is the film, so the two devices agree on the last chosen.
const _homeMark = '#home/';
// The film there until the person chooses their own: the owner's favourite.
const defaultHomeFilm = 'interstellar-2014';
// From before One film: up to five titles taking turns, `#fav/<slug>`, time 1 (on). Only read, for
// the one chosen last, and turned off once a film is chosen.
const _favMark = '#fav/';
// Markers older than this are dropped: by then both devices have seen them.
const _keepMarks = Duration(days: 120);
// A finished episode or film keeps how far it went (its time, with duration 0), for the episode
// list's ticks, for two years rather than 120 days.
const _keepFinished = Duration(days: 730);

// How long a change waits before it's sent to the account. A change to My list or the country
// goes in a few seconds; watch progress, saved every few seconds while a film plays, goes at most
// once a minute (sooner when the film is paused or closed, which sends at once).
const syncSoon = Duration(seconds: 3);
const syncProgressEvery = Duration(minutes: 1);

Duration syncDelay({required bool onlyProgress, required Duration sinceLastSend}) {
  if (!onlyProgress) return syncSoon;
  final left = syncProgressEvery - sinceLastSend;
  return left > syncSoon ? left : syncSoon;
}

class Store extends ChangeNotifier {
  // [away] writes the file away from the screen's thread; tests of other things write it at
  // once, so their folders can be cleared straight after.
  Store(this.file, {bool? away})
    : away = away ?? !Platform.environment.containsKey('FLUTTER_TEST') {
    final Object? data;
    try {
      // Nothing there at all: a first start.
      if (FileSystemEntity.typeSync(file.path) == FileSystemEntityType.notFound) return;
      data = jsonDecode(file.readAsStringSync());
    } on Object {
      // Held by another program, or damaged: Watcher opens with nothing rather than refuse to, but
      // the file isn't written over until what it holds is safe (_write).
      _unread = true;
      _keptAside = _setAside();
      return;
    }
    if (data is Map) _takeIn(data, mine: false);
  }

  // The saved file couldn't be read at start. Until it's read, or a copy of it is set aside
  // (watcher.json.bad), nothing is written over it: unsent changes, another account's parked
  // ones and the date finished titles kept their time from live only there.
  bool _unread = false;
  bool _keptAside = false;
  File get _aside => File('${file.path}.bad');

  bool _setAside() {
    try {
      file.copySync(_aside.path);
      return true;
    } on Object {
      return false;
    }
  }

  // What a saved copy holds, taken a piece at a time: anything damaged is skipped, and the rest
  // kept. [mine]: this run has changes of its own already, which the copy's older entries don't
  // undo (the newer entry wins, as with the account's copy).
  void _takeIn(Map<dynamic, dynamic> data, {required bool mine}) {
    final saved = data['progress'];
    if (saved is Map) {
      final theirs = {
        for (final e in saved.entries)
          if (e.key is String && e.value is Map)
            e.key as String: (e.value as Map).cast<String, dynamic>(),
      };
      if (!mine) {
        progress = theirs;
      } else {
        num at(Object? v) => v is Map ? (v['updated'] as num?) ?? 0 : 0;
        progress = {
          ...theirs,
          for (final e in progress.entries)
            if (at(e.value) >= at(theirs[e.key])) e.key: e.value,
        };
      }
    }
    final listed = data['list'];
    if (listed is List) {
      final kept = listed.whereType<String>().toList();
      list = mine ? _applyListMarks({...list, ...kept}.toList()) : kept;
    }
    if (data['region'] case final String r) {
      region = (mine ? _regionOf(progress[_regionMark]) : null) ?? r;
    }
    if (data['unsent'] case final bool u) unsent = unsent || u;
    if (data['owner'] case final String o) owner ??= o;
    if (!mine && data['out'] == true) signedOut = true;
    if (data['finishedSince'] case final num at) finishedSince = at.toInt();
    if (data['parked'] case final Map p) {
      parked = {
        for (final e in p.entries)
          if (e.key is String && e.value is Map)
            e.key as String: (e.value as Map).cast<String, dynamic>(),
        ...parked,
      };
    }
  }

  // Tried again before each write while the file at start couldn't be read: once it reads, what it
  // holds is taken in with this run's changes; once a copy of it is set aside, it may be written.
  bool _mayWrite() {
    if (!_unread) return true;
    try {
      final data = jsonDecode(file.readAsStringSync());
      if (data is Map) _takeIn(data, mine: true);
      _unread = false;
      return true;
    } on FormatException {
      // Damaged: kept aside, then written over.
    } on Object {
      // Still held: tried again at the next change.
      return false;
    }
    if (!_keptAside) _keptAside = _setAside();
    _unread = !_keptAside;
    return _keptAside;
  }

  final File file;
  final bool away;
  Map<String, dynamic> progress = {};
  List<String> list = [];
  String region = 'IN';
  // The account this copy belongs to, so another person signing in here starts afresh.
  String? owner;
  // The owner signed out here (or the service refused this device), and no one has signed in
  // since: Android's daily look for new episodes, run with no screen (episode_check.dart), tells
  // nothing for an account no longer here.
  bool signedOut = false;
  // When this device first kept the time a finished title reached. A marker with no time from
  // before then may be a finished title or a cleared one: they can't be told apart, so it still
  // counts as watched. One from after is only cleared. Set at the first start that keeps times,
  // and kept on this device.
  int finishedSince = _now;
  // Changes another account made here that never reached it (the device switched accounts
  // first), by username, kept until that account signs in here again and sends them.
  Map<String, Map<String, dynamic>> parked = {};
  static const _mostParked = 4;
  // Goes up with each change, so the account's copy knows what it was sent.
  int version = 0;
  // Goes up with each change that can alter what a page lists, filters or shelves: My list, the
  // country, a title started, finished or marked, or a different title watched last. Pages work
  // things out again by this, not `version`.
  int shape = 0;
  // A playing film saving its place again, every few seconds, changes no page's lists: it's told
  // here rather than to the store's listeners, so open pages aren't redrawn for it.
  final progressTicks = ValueNotifier<int>(0);
  // The place saved last, so saving it again can tell it's the same film still playing.
  String? _lastSaved;

  // Changes the account's copy hasn't got yet.
  bool unsent = false;
  // Whether any of them is more than watch progress, which a playing film saves every few
  // seconds and so can wait a while to be sent. Not kept on disk: the first merge after a start
  // works it out again.
  bool _urgent = false;
  bool get onlyProgress => unsent && !_urgent;

  static int get _now => DateTime.now().millisecondsSinceEpoch;

  // Written away from the screen's thread, one write at a time; changes made while one is under
  // way go in the next, so a burst of them is one or two writes.
  bool _dirty = false;
  Future<void>? _writing;

  void _write() {
    if (!_mayWrite()) return;
    if (!away) {
      writeSafely(file, _json());
      return;
    }
    _dirty = true;
    _writing ??= _drain();
  }

  Map<String, Object?> get _saved => {
    'progress': progress,
    'list': list,
    'region': region,
    'unsent': unsent,
    'owner': owner,
    if (signedOut) 'out': true,
    'finishedSince': finishedSince,
    if (parked.isNotEmpty) 'parked': parked,
  };

  String _json() => jsonEncode(_saved);

  // From how many entries the text is made in a thread of its own: a long history, encoded on
  // the drawing thread every few seconds while a film plays, would cost a phone or TV frames.
  @visibleForTesting
  static int large = 1000;

  int get _entries =>
      progress.length +
      list.length +
      parked.values.fold(0, (n, p) => n + ((p['progress'] as Map?)?.length ?? 0));

  // The text to write. Sent to the other thread as a copy, taken now, so changes made while it's
  // encoded go in the next write.
  Future<String> _text() async {
    if (_entries < large) return _json();
    final data = _saved;
    return Isolate.run(() => jsonEncode(data));
  }

  // A write that fails (a full disk, a file another program holds) is tried again by itself,
  // a little later each time up to [retryMost], so a change isn't left only in memory until the
  // next one comes.
  Future<void> _drain() async {
    var wait = retryFirst;
    try {
      while (_dirty) {
        _dirty = false;
        if (await writeSafelyAsync(file, await _text())) {
          wait = retryFirst;
          continue;
        }
        _dirty = true;
        await Future<void>.delayed(wait);
        wait = wait * 2 > retryMost ? retryMost : wait * 2;
      }
    } finally {
      _writing = null;
    }
  }

  @visibleForTesting
  static Duration retryFirst = const Duration(seconds: 2);
  static const retryMost = Duration(minutes: 1);

  // Done once everything changed so far is on disk; the app waits for it as it closes.
  Future<void> flush() => _writing ?? Future.value();

  void _save({bool sent = false, bool urgent = true, bool quiet = false}) {
    unsent = !sent;
    _urgent = !sent && (_urgent || urgent);
    _write();
    version++;
    if (quiet) {
      progressTicks.value++;
      return;
    }
    shape++;
    notifyListeners();
  }

  // Starts again for the account that just signed in, if this copy was someone else's. What
  // that one changed here and never sent is put aside for it, and what this one left here
  // unsent before comes back, to be sent now.
  void belongTo(String? username) {
    if (username != null && signedOut) {
      signedOut = false;
      if (username == owner) return _write();
    }
    if (username == null || username == owner) return;
    if (owner != null) {
      if (unsent) {
        parked.remove(owner);
        parked[owner!] = {'progress': progress, 'list': list, 'region': region};
        while (parked.length > _mostParked) {
          parked.remove(parked.keys.first);
        }
      }
      final back = parked.remove(username);
      progress = {};
      list = [];
      unsent = back != null;
      _urgent = unsent;
      if (back != null) {
        if (back['progress'] case final Map p) progress = p.cast<String, dynamic>();
        if (back['list'] case final List l) list = l.whereType<String>().toList();
        if (back['region'] case final String r) region = r;
      }
      _lastSaved = null;
    }
    owner = username;
    _write();
    version++;
    shape++;
    notifyListeners();
  }

  // Signed out here, or refused: kept on disk for the look with no screen (signedOut).
  void leave() {
    if (signedOut) return;
    signedOut = true;
    _write();
  }

  Map<String, dynamic> toSync() => {'progress': progress, 'list': list, 'region': region};

  void markSent() {
    unsent = false;
    _urgent = false;
    _write();
  }

  // A place to resume from, or null when there's none (never started, finished or cleared).
  Map<String, dynamic>? resumeOf(String key) {
    final entry = progress[key];
    if (key.startsWith('#') || entry is! Map<String, dynamic>) return null;
    return ((entry['duration'] as num?) ?? 0) > 0 ? entry : null;
  }

  // Whether a film, or any episode of a series, has a place to resume from.
  bool started(String slug) =>
      progress.keys.any((k) => (k == slug || k.startsWith('$slug/')) && resumeOf(k) != null);

  // Takes in the account's copy: for every entry, the newer one wins. My list is then rebuilt
  // from both lists and the dated adds and removals.
  void merge(Map<String, dynamic> saved) {
    final theirs = (saved['progress'] as Map? ?? const {}).cast<String, dynamic>();
    final next = {...progress};
    var taken = false;
    for (final e in theirs.entries) {
      if (e.value is! Map) continue;
      final mine = next[e.key] as Map<String, dynamic>?;
      final theirTime = (e.value as Map)['updated'] as num? ?? 0;
      if (mine == null || ((mine['updated'] as num?) ?? 0) < theirTime) {
        next[e.key] = (e.value as Map).cast<String, dynamic>();
        taken = true;
      }
    }
    // Another title may now be the one watched last.
    if (taken) _lastSaved = null;
    final theirList = (saved['list'] as List? ?? const []).whereType<String>().toList();
    final theirRegion = saved['region'] as String? ?? region;
    final fresh = unsent;
    final before = (list: list, region: region, count: next.length);
    progress = next;
    list = _applyListMarks(fresh ? {...list, ...theirList}.toList() : theirList);
    // The country: the newer dated choice wins, so one kept here while other changes waited to
    // be sent can't undo a newer choice on the other device.
    final chosen = _regionOf(progress[_regionMark]);
    if (fresh) {
      if (chosen != null) region = chosen;
    } else {
      region = theirRegion;
      // An app from before dated choices changed it: dated now, so it isn't undone later.
      if (chosen != null && chosen != theirRegion) _markRegion();
    }
    _prune();
    // Anything only this device had still has to reach the account.
    final sameList = listEquals(list, theirList) && region == theirRegion;
    // Nothing new from the other device (the usual case while a film plays here, sent each
    // minute) leaves the pages as they are.
    final quiet =
        !taken &&
        progress.length == before.count &&
        listEquals(list, before.list) &&
        region == before.region;
    _save(sent: sameList && _sameProgress(progress, theirs), urgent: !sameList, quiet: quiet);
  }

  static bool _sameProgress(Map<String, dynamic> a, Map<String, dynamic> b) {
    if (a.length != b.length) return false;
    for (final e in a.entries) {
      final other = b[e.key];
      if (e.value is! Map || other is! Map) return false;
      for (final field in const ['time', 'duration', 'updated']) {
        if ((e.value as Map)[field] != other[field]) return false;
      }
    }
    return true;
  }

  List<String> _applyListMarks(List<String> base) {
    final result = [...base];
    final marks = progress.entries.where((e) => e.key.startsWith(_listMark)).toList()
      ..sort(
        (a, b) => ((a.value['updated'] as num?) ?? 0).compareTo((b.value['updated'] as num?) ?? 0),
      );
    for (final e in marks) {
      final slug = e.key.substring(_listMark.length);
      final on = ((e.value['time'] as num?) ?? 0) > 0;
      if (on && !result.contains(slug)) result.insert(0, slug);
      if (!on) result.remove(slug);
    }
    return result;
  }

  void _prune() {
    final oldest = _now - _keepMarks.inMilliseconds;
    final oldestFinished = _now - _keepFinished.inMilliseconds;
    progress.removeWhere((k, v) {
      if (k == _regionMark || v is! Map || ((v['duration'] as num?) ?? 0) != 0) return false;
      final updated = (v['updated'] as num?) ?? 0;
      final finished = !k.startsWith('#') && ((v['time'] as num?) ?? 0) > 0;
      return updated < (finished ? oldestFinished : oldest);
    });
  }

  // Played to its end (the last few minutes count): a film, or an episode under
  // `slug/season:episode`. Cleared or taken out of Continue watching isn't finished.
  // Whether this place says the title was watched: started (the next episode waiting counts),
  // finished, or a marker with no time from before finished titles kept theirs (finishedSince).
  // Not one only cleared, or taken out of Continue watching, since then.
  bool played(String key) {
    final e = progress[key];
    if (key.startsWith('#') || e is! Map) return false;
    if (((e['duration'] as num?) ?? 0) > 0 || ((e['time'] as num?) ?? 0) > 0) return true;
    final updated = (e['updated'] as num?) ?? 0;
    // Said to be cleared ([_clear]), on whichever device it was.
    if (updated % 1 != 0) return false;
    return updated < finishedSince;
  }

  bool finished(String key) => !key.startsWith('#') && isFinished(progress[key]);

  // Whether a saved entry is a place played to its end (or marked watched by hand): no length
  // left, and how far it went kept. One cleared, or marked not watched, has no time either, and
  // isn't.
  static bool isFinished(Object? entry) =>
      entry is Map && ((entry['duration'] as num?) ?? 0) == 0 && ((entry['time'] as num?) ?? 0) > 0;

  // An episode marked watched by hand (setEpisodesWatched) rather than played: its time is 1.
  static const _handMark = 1;

  // -1 for Not for me, 0 otherwise.
  int rating(String slug) => (progress['$_rateMark$slug'] as Map?)?['time'] == 2 ? -1 : 0;

  // Every title marked Not for me (-1).
  Map<String, int> get ratings => {
    for (final k in progress.keys)
      if (k.startsWith(_rateMark) && rating(k.substring(_rateMark.length)) != 0)
        k.substring(_rateMark.length): rating(k.substring(_rateMark.length)),
  };

  // Not for me (a value below 0), or taken back (0).
  void setRating(String slug, int value) {
    progress = {
      ...progress,
      '$_rateMark$slug': {'time': value < 0 ? 2 : 0, 'duration': 1, 'updated': _now},
    };
    _save();
  }

  void _mark(String key, {double time = 0}) {
    progress = {
      ...progress,
      key: {'time': time, 'duration': 0, 'updated': _now},
    };
  }

  // A place cleared: taken out of Continue watching, or an episode marked not watched. It's
  // dated half a millisecond on, which says it was cleared on every device. Finished titles from
  // before they kept their time look the same otherwise, and only their date (finishedSince)
  // tells them apart, which on a device signed in later would take every place cleared before
  // then for a title seen. The account keeps only numbers, so the half is the mark; older
  // versions of the app read it as before.
  void _clear(String key) {
    progress = {
      ...progress,
      key: {'time': 0, 'duration': 0, 'updated': _now + 0.5},
    };
  }

  // Out of Continue watching: every place to resume the title or its episodes from.
  void forgetResume(String slug) {
    for (final key in progress.keys.toList()) {
      if ((key == slug || key.startsWith('$slug/')) && resumeOf(key) != null) _clear(key);
    }
    _save();
  }

  // Marked as watched, by hand, or a film played to its end.
  bool watched(String slug) {
    final e = progress['$_seenMark$slug'];
    return e is Map && ((e['time'] as num?) ?? 0) > 0;
  }

  // Watched takes it out of Continue watching too; not watched only takes the mark off.
  // Marking as watched takes the places to resume from away; taking the mark off again (while
  // Watcher runs) brings them back.
  void setWatched(String slug, bool on) {
    _seen(slug, on);
    if (on) {
      final places = placesOf(slug);
      if (places.isNotEmpty) _unwatched[slug] = places;
      for (final key in places.keys) {
        _clear(key);
      }
    } else if (_unwatched.remove(slug) case final places?) {
      final now = _now;
      progress = {
        ...progress,
        for (final MapEntry(:key, :value) in places.entries)
          // Only where nothing newer was saved since.
          if (resumeOf(key) == null) key: {...value, 'updated': now},
        // The mark a moment newer than the places, so the title still counts as not seen
        // ("Not seen yet") while it can be resumed again.
        '$_seenMark$slug': {'time': 0, 'duration': 1, 'updated': now + 1},
      };
      _lastSaved = null;
    }
    _save();
  }

  final _unwatched = <String, Map<String, Map<String, dynamic>>>{};

  // Every place to resume the title or its episodes from, for Undo.
  Map<String, Map<String, dynamic>> placesOf(String slug) => {
    for (final key in progress.keys)
      if ((key == slug || key.startsWith('$slug/')) && resumeOf(key) != null) key: resumeOf(key)!,
  };

  // Episodes marked by hand, as `slug/season:episode`: watched (as if played to the end) or not
  // (cleared), in one change.
  void setEpisodesWatched(Iterable<String> keys, bool on) {
    for (final key in keys) {
      if (on) {
        if (!finished(key)) _mark(key, time: _handMark.toDouble());
      } else if (finished(key) || resumeOf(key) != null) {
        _clear(key);
      }
    }
    _lastSaved = null;
    _save();
  }

  // The film chosen for the top of Home, or null for none chosen (Interstellar shows). One
  // chosen before One film (the last of the old favourites) counts until another is chosen.
  String? get homeFilm {
    String? film;
    num newest = -1;
    for (final MapEntry(:key, :value) in progress.entries) {
      if (!key.startsWith(_homeMark) && !key.startsWith(_favMark)) continue;
      if (value is! Map || ((value['time'] as num?) ?? 0) <= 0) continue;
      final at = (value['updated'] as num?) ?? 0;
      // A new choice beats an old favourite made in the same moment.
      if (at > newest || (at == newest && key.startsWith(_homeMark))) {
        newest = at;
        film = key.substring(key.indexOf('/') + 1);
      }
    }
    return film;
  }

  // [slug] is the film at the top of Home now; null goes back to none chosen. Every other one, the
  // old favourites too, is turned off. My list isn't touched.
  void setHomeFilm(String? slug) {
    final now = _now;
    progress = {
      ...progress,
      for (final MapEntry(:key, :value) in progress.entries)
        if ((key.startsWith(_homeMark) || key.startsWith(_favMark)) &&
            value is Map &&
            ((value['time'] as num?) ?? 0) > 0)
          key: {'time': 0, 'duration': 0, 'updated': now},
      if (slug != null) '$_homeMark$slug': {'time': 1, 'duration': 1, 'updated': now},
    };
    _save();
  }

  // What marking these as watched would change, kept for Undo: each one's mark, and every place
  // to resume it or its episodes from.
  Map<String, Map<String, dynamic>?> watchedBefore(Iterable<String> slugs) => {
    for (final slug in slugs) ...{
      '$_seenMark$slug': (progress['$_seenMark$slug'] as Map?)?.cast<String, dynamic>(),
      for (final key in progress.keys)
        if ((key == slug || key.startsWith('$slug/')) && resumeOf(key) != null) key: resumeOf(key),
    },
  };

  // Undo: those entries as they were, dated now so the account's copy takes them back too. A
  // title that had no mark yet is marked not watched.
  void putBack(Map<String, Map<String, dynamic>?> before) {
    final now = _now;
    progress = {
      ...progress,
      for (final MapEntry(:key, :value) in before.entries)
        key: value == null
            ? {'time': 0, 'duration': 1, 'updated': now}
            : {...value, 'updated': now},
    };
    _lastSaved = null;
    _save();
  }

  void _seen(String slug, bool on) {
    progress = {
      ...progress,
      '$_seenMark$slug': {'time': on ? 1 : 0, 'duration': 1, 'updated': _now},
    };
  }

  // These to the top of My list, in the order given, the rest kept as they were. Their list marks
  // are dated now, so the account puts them first too.
  void moveToTop(List<String> slugs) {
    final moving = slugs.where(list.contains).toList();
    if (moving.isEmpty) return;
    list = [...moving, ...list.where((s) => !moving.contains(s))];
    for (final slug in moving.reversed) {
      _mark('$_listMark$slug', time: 1);
    }
    _save();
  }

  // Back in My list where it was (Undo), rather than at the top.
  void putInList(String slug, int at) {
    if (list.contains(slug)) return;
    list = [...list]..insert(at.clamp(0, list.length), slug);
    _mark('$_listMark$slug', time: 1);
    _save();
  }

  void toggleList(String slug) {
    final on = !list.contains(slug);
    list = on ? [slug, ...list] : list.where((s) => s != slug).toList();
    _mark('$_listMark$slug', time: on ? 1 : 0);
    _save();
  }

  void setRegion(String code) {
    if (code == region) return;
    region = code;
    _markRegion();
    _save();
  }

  // The country is dated like My list: an entry `#region` whose time holds the code's two
  // letters as one number ("IN" is 73 × 256 + 78), as the account takes only numbers.
  void _markRegion() {
    if (!RegExp(r'^[A-Z]{2}$').hasMatch(region)) return;
    _mark(_regionMark, time: (region.codeUnitAt(0) * 256 + region.codeUnitAt(1)).toDouble());
  }

  static String? _regionOf(Object? entry) {
    final time = entry is Map ? entry['time'] : null;
    if (time is! num) return null;
    final n = time.toInt();
    final code = String.fromCharCodes([n ~/ 256, n % 256]);
    return RegExp(r'^[A-Z]{2}$').hasMatch(code) ? code : null;
  }

  // Whether a place [time] seconds into [duration] counts as played to the end: from where the
  // credits start ([credits], when the player knows it), and otherwise the last 3 minutes, or for
  // a film (a key with no episode) the last 5% when that's longer, as a film's credits are.
  static bool finishedAt(String key, double time, double duration, {double? credits}) {
    if (credits != null && credits > duration / 2 && credits < duration) return time >= credits;
    final tail = key.contains('/') ? 180.0 : max(180.0, duration * 0.05);
    return duration - time < tail;
  }

  // `next` is the following episode's key: once this one is finished, the series continues
  // there instead of starting again at its first episode. [credits]: where its credits start,
  // when known (finishedAt).
  void saveProgress(String key, double time, double duration, {String? next, double? credits}) {
    if (duration <= 0 || !duration.isFinite) return;
    // The end (the credits) counts as finished: how far it went is kept.
    if (finishedAt(key, time, duration, credits: credits)) {
      _mark(key, time: max(1, time));
      // A film played to the end is watched; a series is marked by hand.
      if (!key.contains('/') && !watched(key)) _seen(key, true);
      if (next != null && resumeOf(next) == null) {
        // A place at the very start of the next episode, a moment newer than the finished one.
        progress = {
          ...progress,
          next: {'time': 0, 'duration': 1, 'updated': _now + 1},
        };
      }
    } else if (time > 10) {
      // The film saved last, still part way: only its place moves, and no list changes.
      final again = key == _lastSaved && resumeOf(key) != null;
      // In place: copying the whole history every few seconds would cost the drawing thread.
      progress[key] = {'time': time, 'duration': duration, 'updated': _now};
      _lastSaved = key;
      return _save(urgent: false, quiet: again);
    } else {
      return;
    }
    _lastSaved = null;
    _save(urgent: false);
  }

  // An episode is saved as `slug/season:episode`; a series shows once, at the latest.
  List<Map<String, dynamic>> get continueWatching {
    final seen = <String>{};
    final sorted = progress.entries.where((e) => resumeOf(e.key) != null).toList()
      ..sort((a, b) => (b.value['updated'] as num).compareTo(a.value['updated'] as num));
    return [
      for (final e in sorted)
        if (seen.add(e.key.split('/').first))
          {
            'slug': e.key.split('/').first,
            'ep': e.key.contains('/') ? e.key.split('/').last : null,
            ...(e.value as Map<String, dynamic>),
          },
    ];
  }
}
