// Home's shelves made on this device from what was watched here, nothing sent anywhere:
// "Because you watched X" (titles of the same kind sharing its genres, and its language) and
// "New on Watcher" (the titles that came into the catalogue on its newest day).
import 'dart:math';

import '../data/catalogue.dart';
import '../data/coming.dart' show releaseOf;
import '../data/store.dart';
import '../design/tokens.dart' show lowPower;

// The title watched most lately, by the newest place saved for it or one of its episodes. A
// title only cleared or taken out of Continue watching doesn't count (Store.played), unless it's
// marked as watched, so one removed after a few seconds doesn't choose the shelf. A title marked
// Not for me never starts it.
Title? lastWatched(Store store, Map<String, Title> bySlug) {
  bool real(MapEntry<String, dynamic> e) {
    final slug = e.key.split('/').first;
    if (store.rating(slug) < 0) return false;
    return store.played(e.key) || store.watched(slug);
  }

  final entries = store.progress.entries.where((e) => !e.key.startsWith('#') && real(e)).toList()
    ..sort((a, b) {
      num at(Object? v) => v is Map ? (v['updated'] as num?) ?? 0 : 0;
      return at(b.value).compareTo(at(a.value));
    });
  for (final e in entries) {
    final m = bySlug[e.key.split('/').first];
    if (m != null && !m.folder && m.genres.isNotEmpty) return m;
  }
  return null;
}

// Titles like [seed]: the same kind, sharing genres (two, or its only one), more alike first
// (its language and countries count too), then the most popular. With [unseenOnly], nothing
// already started, finished, watched or saved to My list (one only cleared still counts as new).
// Nothing marked Not for me, and titles like one marked so go further back.
List<Title> alike(
  Title seed,
  List<Title> rows,
  Store store, {
  int most = 7,
  bool unseenOnly = true,
}) {
  final scan = _Alike(seed, store, most: most, unseenOnly: unseenOnly);
  if (scan.rated.isNotEmpty) rows.forEach(scan.addDisliked);
  rows.forEach(scan.add);
  return scan.result;
}

// As [alike], the catalogue read a few milliseconds at a time so the screen keeps drawing (a
// whole catalogue held a frame up for 50 ms on a computer, longer on a phone, as Home's shelves
// moved). Null when [still] says it's no longer wanted.
Future<List<Title>?> alikeLater(
  Title seed,
  List<Title> rows,
  Store store, {
  int most = 7,
  bool unseenOnly = true,
  bool Function()? still,
}) async {
  final scan = _Alike(seed, store, most: most, unseenOnly: unseenOnly);
  if (scan.rated.isNotEmpty && !await eachInPieces(rows, scan.addDisliked, still: still)) {
    return null;
  }
  if (!await eachInPieces(rows, scan.add, still: still)) return null;
  return scan.result;
}

// Each title in [rows] in order, handing the screen its turn every millisecond or two. False when
// [still] says it's no longer wanted. A 120 Hz frame is 8 ms, shared with the moving shelves: on a
// phone or a TV a slice is a millisecond, its clock read every 16 titles so a slow title or two
// can't carry it far past that; a computer takes two.
Future<bool> eachInPieces(
  List<Title> rows,
  void Function(Title) each, {
  bool Function()? still,
}) async {
  final slice = lowPower ? 1000 : 2000;
  final clock = Stopwatch()..start();
  for (var i = 0; i < rows.length; i++) {
    each(rows[i]);
    if ((i & 15) == 15 && clock.elapsedMicroseconds > slice) {
      await Future<void>.delayed(Duration.zero);
      if (still != null && !still()) return false;
      clock.reset();
    }
  }
  return still == null || still();
}

class _Alike {
  _Alike(this.seed, this.store, {required this.most, required this.unseenOnly})
    : need = seed.genres.length >= 2 ? 2 : 1,
      mine = seed.genres.toSet(),
      rated = store.ratings,
      listed = store.list.toSet(),
      touched = {
        // Anything started or finished, looked up once. Not a title only cleared or taken out of
        // Continue watching (Store.played): that isn't one seen.
        for (final k in store.progress.keys)
          if (!k.startsWith('#') && store.played(k)) k.split('/').first,
      };

  final Title seed;
  final Store store;
  final int most;
  final bool unseenOnly;
  final int need;
  final Set<String> mine;
  final Map<String, num> rated;
  final Set<String> listed;
  final Set<String> touched;
  final disliked = <Set<String>>[];
  // Only the best [most] * 3 are kept as it goes, in order, rather than every match sorted.
  final scored = <(int, Title)>[];

  // The genres of each title marked Not for me, gathered first (only when there are any).
  void addDisliked(Title m) {
    if (rated[m.slug] == null || m.genres.isEmpty) return;
    disliked.add(m.genres.toSet());
  }

  int _near(List<String> genres) {
    var n = 0;
    for (final g in disliked) {
      if (genres.where(g.contains).length >= min<int>(2, g.length)) n++;
    }
    return n;
  }

  bool _before((int, Title) a, (int, Title) b) =>
      a.$1 != b.$1 ? a.$1 > b.$1 : a.$2.rank < b.$2.rank;

  void add(Title m) {
    if (m.type != seed.type || m.slug == seed.slug || m.poster == null) return;
    final shared = m.genres.where(mine.contains).length;
    if (shared < need) return;
    if (unseenOnly &&
        (touched.contains(m.slug) || listed.contains(m.slug) || store.watched(m.slug))) {
      return;
    }
    if ((rated[m.slug] ?? 0) < 0) return;
    final score =
        shared * 2 +
        (seed.language != null && m.language == seed.language ? 3 : 0) +
        (m.countries.any(seed.countries.contains) ? 1 : 0) -
        (disliked.isEmpty ? 0 : 3 * min<int>(2, _near(m.genres)));
    final entry = (score, m);
    final keep = most * 3;
    if (scored.length == keep && !_before(entry, scored.last)) return;
    var at = scored.length;
    while (at > 0 && _before(entry, scored[at - 1])) {
      at--;
    }
    scored.insert(at, entry);
    if (scored.length > keep) scored.removeLast();
  }

  // The best matches, but popular ones among them first, so the shelf opens on known titles.
  List<Title> get result {
    final top = scored.map((e) => e.$2).toList()..sort((a, b) => a.rank.compareTo(b.rank));
    return top.take(most).toList();
  }
}

// As [newest], read a few milliseconds at a time (eachInPieces). Null when [still] says it's no
// longer wanted.
Future<List<Title>?> newestLater(
  List<Title> rows, {
  int most = 7,
  DateTime? now,
  bool Function()? still,
}) async {
  int? first, last;
  final dated = await eachInPieces(rows, (m) {
    final d = m.added;
    if (d == null) return;
    if (first == null || d < first!) first = d;
    if (last == null || d > last!) last = d;
  }, still: still);
  if (!dated) return null;
  if (first == null || last == null || last == first) return const [];
  final fresh = <Title>[];
  final read = await eachInPieces(rows, (m) {
    if (m.added == last &&
        m.poster != null &&
        !m.folder &&
        !m.noSource &&
        releaseOf(m, const [], now: now).out) {
      fresh.add(m);
    }
  }, still: still);
  if (!read) return null;
  fresh.sort((a, b) => a.rank.compareTo(b.rank));
  return fresh.take(most).toList();
}

// The titles that came on the newest day the catalogue has, most popular first; none while every
// title still carries the day the dates began. Only titles out already, with something to play: a
// film announced but not released yet came into the catalogue too, and isn't new to watch.
List<Title> newest(List<Title> rows, {int most = 7, DateTime? now}) {
  int? first, last;
  for (final m in rows) {
    final d = m.added;
    if (d == null) continue;
    if (first == null || d < first) first = d;
    if (last == null || d > last) last = d;
  }
  if (first == null || last == null || last == first) return const [];
  final fresh =
      rows
          .where(
            (m) =>
                m.added == last &&
                m.poster != null &&
                !m.folder &&
                !m.noSource &&
                releaseOf(m, const [], now: now).out,
          )
          .toList()
        ..sort((a, b) => a.rank.compareTo(b.rank));
  return fresh.take(most).toList();
}
