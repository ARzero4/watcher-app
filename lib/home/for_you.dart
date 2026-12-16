// Home's shelves made on this device from what was watched here, nothing sent anywhere:
// "Because you watched X" (titles of the same kind sharing its genres, and its language) and
// "New on Watcher" (the titles that came into the catalogue on its newest day).
import 'dart:math';

import '../data/catalogue.dart';
import '../data/coming.dart' show releaseOf;
import '../data/store.dart';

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
  final need = seed.genres.length >= 2 ? 2 : 1;
  final mine = seed.genres.toSet();
  final rated = store.ratings;
  // The genres of each title marked Not for me, looked up only when there are any.
  final disliked = <Set<String>>[];
  if (rated.isNotEmpty) {
    for (final m in rows) {
      if (rated[m.slug] == null || m.genres.isEmpty) continue;
      disliked.add(m.genres.toSet());
    }
  }
  int near(List<Set<String>> sets, List<String> genres) {
    var n = 0;
    for (final g in sets) {
      if (genres.where(g.contains).length >= min<int>(2, g.length)) n++;
    }
    return n;
  }

  // Anything started or finished, looked up once. Not a title only cleared or taken out of
  // Continue watching (Store.played): that isn't one seen.
  final touched = {
    for (final k in store.progress.keys)
      if (!k.startsWith('#') && store.played(k)) k.split('/').first,
  };
  final listed = store.list.toSet();
  // Only the best [most] * 3 are kept as it goes, in order, rather than every match sorted.
  final keep = most * 3;
  final scored = <(int, Title)>[];
  bool before((int, Title) a, (int, Title) b) => a.$1 != b.$1 ? a.$1 > b.$1 : a.$2.rank < b.$2.rank;
  for (final m in rows) {
    if (m.type != seed.type || m.slug == seed.slug || m.poster == null) continue;
    final shared = m.genres.where(mine.contains).length;
    if (shared < need) continue;
    if (unseenOnly &&
        (touched.contains(m.slug) || listed.contains(m.slug) || store.watched(m.slug))) {
      continue;
    }
    if ((rated[m.slug] ?? 0) < 0) continue;
    final score =
        shared * 2 +
        (seed.language != null && m.language == seed.language ? 3 : 0) +
        (m.countries.any(seed.countries.contains) ? 1 : 0) -
        (disliked.isEmpty ? 0 : 3 * min<int>(2, near(disliked, m.genres)));
    final entry = (score, m);
    if (scored.length == keep && !before(entry, scored.last)) continue;
    var at = scored.length;
    while (at > 0 && before(entry, scored[at - 1])) {
      at--;
    }
    scored.insert(at, entry);
    if (scored.length > keep) scored.removeLast();
  }
  // The best matches, but popular ones among them first, so the shelf opens on known titles.
  final top = scored.map((e) => e.$2).toList()..sort((a, b) => a.rank.compareTo(b.rank));
  return top.take(most).toList();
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
