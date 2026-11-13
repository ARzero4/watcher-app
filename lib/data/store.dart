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

import 'package:flutter/foundation.dart';

import 'safe_write.dart';

const _listMark = '#list/';
const _regionMark = '#region';
// Watched, or not: `#seen/<slug>`, time 1 or 0. Its duration is 1, so it's kept for good rather
// than pruned like the list's marks, and it's never a place to resume from.
const _seenMark = '#seen/';
// Markers older than this are dropped: by then both devices have seen them.
const _keepMarks = Duration(days: 120);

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
    try {
      final data = jsonDecode(file.readAsStringSync());
      if (data is! Map) return;
      // Taken a piece at a time: anything damaged is skipped, and the rest kept.
      final saved = data['progress'];
      if (saved is Map) {
        progress = {
          for (final e in saved.entries)
            if (e.key is String && e.value is Map)
              e.key as String: (e.value as Map).cast<String, dynamic>(),
        };
      }
      final listed = data['list'];
      if (listed is List) list = listed.whereType<String>().toList();
      if (data['region'] case final String r) region = r;
      if (data['unsent'] case final bool u) unsent = u;
      if (data['owner'] case final String o) owner = o;
      if (data['parked'] case final Map p) {
        parked = {
          for (final e in p.entries)
            if (e.key is String && e.value is Map)
              e.key as String: (e.value as Map).cast<String, dynamic>(),
        };
      }
    } on Object {
      // Nothing saved yet, or a damaged file: start again rather than refuse to open.
    }
  }

  final File file;
  final bool away;
  Map<String, dynamic> progress = {};
  List<String> list = [];
  String region = 'IN';
  // The account this copy belongs to, so another person signing in here starts afresh.
  String? owner;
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
    if (!away) {
      writeSafely(file, _json());
      return;
    }
    _dirty = true;
    _writing ??= _drain();
  }

  String _json() => jsonEncode({
    'progress': progress,
    'list': list,
    'region': region,
    'unsent': unsent,
    'owner': owner,
    if (parked.isNotEmpty) 'parked': parked,
  });

  Future<void> _drain() async {
    try {
      while (_dirty) {
        _dirty = false;
        await writeSafelyAsync(file, _json());
      }
    } finally {
      _writing = null;
    }
  }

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
    progress.removeWhere(
      (k, v) =>
          k != _regionMark &&
          v is Map &&
          ((v['duration'] as num?) ?? 0) == 0 &&
          ((v['updated'] as num?) ?? 0) < oldest,
    );
  }

  void _mark(String key, {double time = 0}) {
    progress = {
      ...progress,
      key: {'time': time, 'duration': 0, 'updated': _now},
    };
  }

  void clearProgress(String key) {
    _mark(key);
    _save();
  }

  // Out of Continue watching: every place to resume the title or its episodes from.
  void forgetResume(String slug) {
    for (final key in progress.keys.toList()) {
      if ((key == slug || key.startsWith('$slug/')) && resumeOf(key) != null) _mark(key);
    }
    _save();
  }

  // Marked as watched, by hand, or a film played to its end.
  bool watched(String slug) {
    final e = progress['$_seenMark$slug'];
    return e is Map && ((e['time'] as num?) ?? 0) > 0;
  }

  // Watched takes it out of Continue watching too; not watched only takes the mark off.
  void setWatched(String slug, bool on) {
    _seen(slug, on);
    if (on) {
      for (final key in progress.keys.toList()) {
        if ((key == slug || key.startsWith('$slug/')) && resumeOf(key) != null) _mark(key);
      }
    }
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

  // `next` is the following episode's key: once this one is finished, the series continues
  // there instead of starting again at its first episode.
  void saveProgress(String key, double time, double duration, {String? next}) {
    if (duration <= 0 || !duration.isFinite) return;
    // Treat the last few minutes (credits) as finished.
    if (duration - time < 180) {
      _mark(key);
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
      progress = {
        ...progress,
        key: {'time': time, 'duration': duration, 'updated': _now},
      };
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
