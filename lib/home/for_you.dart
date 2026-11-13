// Home's shelves made on this device from what was watched here, nothing sent anywhere:
// "Because you watched X" (titles of the same kind sharing its genres, and its language) and
// "New on Watcher" (the titles that came into the catalogue on its newest day).
import '../data/catalogue.dart';
import '../data/store.dart';

// The title watched most lately, by the newest place saved for it or one of its episodes.
Title? lastWatched(Store store, Map<String, Title> bySlug) {
  final entries = store.progress.entries.where((e) => !e.key.startsWith('#')).toList()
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
// (its language and countries count too), then the most popular. Nothing already started,
// watched or saved to My list.
List<Title> alike(Title seed, List<Title> rows, Store store, {int most = 7}) {
  final need = seed.genres.length >= 2 ? 2 : 1;
  final mine = seed.genres.toSet();
  // Anything with progress at all (started, finished or cleared), looked up once.
  final touched = {
    for (final k in store.progress.keys)
      if (!k.startsWith('#')) k.split('/').first,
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
    if (touched.contains(m.slug) || listed.contains(m.slug) || store.watched(m.slug)) continue;
    final score =
        shared * 2 +
        (seed.language != null && m.language == seed.language ? 3 : 0) +
        (m.countries.any(seed.countries.contains) ? 1 : 0);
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
// title still carries the day the dates began.
List<Title> newest(List<Title> rows, {int most = 7}) {
  int? first, last;
  for (final m in rows) {
    final d = m.added;
    if (d == null) continue;
    if (first == null || d < first) first = d;
    if (last == null || d > last) last = d;
  }
  if (first == null || last == null || last == first) return const [];
  final fresh = rows.where((m) => m.added == last && m.poster != null && !m.folder).toList()
    ..sort((a, b) => a.rank.compareTo(b.rank));
  return fresh.take(most).toList();
}
