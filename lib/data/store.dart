// Watch progress, My list and the chosen country, as src/lib/store.js and region.js. Saved here
// so the app opens at once, with a copy on the account for its other device.
//
// The PC and the phone each send their whole copy, so nothing is ever just deleted: a title
// that's finished or cleared keeps a marker with duration 0, and My list keeps a dated entry
// for each title added or removed (`#list/<slug>`). When the two copies meet, the newer entry
// wins, so a removal on one device isn't undone by the other. Both kinds fit the account's
// format, which takes only time, duration and updated for each entry.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

const _listMark = '#list/';
// Markers older than this are dropped: by then both devices have seen them.
const _keepMarks = Duration(days: 120);

class Store extends ChangeNotifier {
  Store(this.file) {
    try {
      final data = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      progress = (data['progress'] as Map<String, dynamic>? ?? {}).cast();
      list = (data['list'] as List? ?? const []).cast<String>();
      region = data['region'] as String? ?? region;
      unsent = data['unsent'] as bool? ?? false;
      owner = data['owner'] as String?;
    } on FileSystemException {
      // Nothing saved yet.
    } on FormatException {
      // A damaged file: start again rather than refuse to open.
    }
  }

  final File file;
  Map<String, dynamic> progress = {};
  List<String> list = [];
  String region = 'IN';
  // The account this copy belongs to, so another person signing in here starts afresh.
  String? owner;
  // Goes up with each change, so anything worked out from these knows to work it out again.
  int version = 0;

  // Changes the account's copy hasn't got yet.
  bool unsent = false;

  static int get _now => DateTime.now().millisecondsSinceEpoch;

  void _write() {
    final json = jsonEncode({
      'progress': progress,
      'list': list,
      'region': region,
      'unsent': unsent,
      'owner': owner,
    });
    // Written beside the old copy and swapped in, so a crash or a full disk can't leave half a file.
    try {
      final next = File('${file.path}.new')..writeAsStringSync(json, flush: true);
      next.renameSync(file.path);
    } on FileSystemException {
      // Kept in memory; the next change tries again.
    }
  }

  void _save({bool sent = false}) {
    unsent = !sent;
    _write();
    version++;
    notifyListeners();
  }

  // Starts again for the account that just signed in, if this copy was someone else's.
  void belongTo(String? username) {
    if (username == null || username == owner) return;
    if (owner != null) {
      progress = {};
      list = [];
      unsent = false;
    }
    owner = username;
    _write();
    version++;
    notifyListeners();
  }

  Map<String, dynamic> toSync() => {'progress': progress, 'list': list, 'region': region};

  void markSent() {
    unsent = false;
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
    for (final e in theirs.entries) {
      if (e.value is! Map) continue;
      final mine = next[e.key] as Map<String, dynamic>?;
      final theirTime = (e.value as Map)['updated'] as num? ?? 0;
      if (mine == null || ((mine['updated'] as num?) ?? 0) < theirTime) {
        next[e.key] = (e.value as Map).cast<String, dynamic>();
      }
    }
    final theirList = (saved['list'] as List? ?? const []).cast<String>();
    final theirRegion = saved['region'] as String? ?? region;
    final fresh = unsent;
    progress = next;
    list = _applyListMarks(fresh ? {...list, ...theirList}.toList() : theirList);
    if (!fresh) region = theirRegion;
    _prune();
    // Anything only this device had still has to reach the account.
    final same =
        _sameProgress(progress, theirs) && listEquals(list, theirList) && region == theirRegion;
    _save(sent: same);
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
      ..sort((a, b) => ((a.value['updated'] as num?) ?? 0).compareTo((b.value['updated'] as num?) ?? 0));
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
          v is Map &&
          ((v['duration'] as num?) ?? 0) == 0 &&
          ((v['updated'] as num?) ?? 0) < oldest,
    );
  }

  void _mark(String key, {double time = 0}) {
    progress = {...progress, key: {'time': time, 'duration': 0, 'updated': _now}};
  }

  void clearProgress(String key) {
    _mark(key);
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
    _save();
  }

  // `next` is the following episode's key: once this one is finished, the series continues
  // there instead of starting again at its first episode.
  void saveProgress(String key, double time, double duration, {String? next}) {
    if (duration <= 0 || !duration.isFinite) return;
    // Treat the last few minutes (credits) as finished.
    if (duration - time < 180) {
      _mark(key);
      if (next != null && resumeOf(next) == null) {
        // A place at the very start of the next episode, a moment newer than the finished one.
        progress = {
          ...progress,
          next: {'time': 0, 'duration': 1, 'updated': _now + 1},
        };
      }
    } else if (time > 10) {
      progress = {
        ...progress,
        key: {'time': time, 'duration': duration, 'updated': _now},
      };
    } else {
      return;
    }
    _save();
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
