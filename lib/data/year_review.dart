// A year of watching, worked out from the progress the account keeps (both devices' together):
// hours watched, titles, top genres and the longest binge. Each place keeps only its latest
// time, so a film watched twice counts once, and one cleared from Continue watching (its time
// gone) doesn't count. A finished one keeps how far it went. Episodes ticked as watched by hand
// say the series was watched, but not when or for how long: they add no time, episodes or binge.
import 'catalogue.dart';
import 'store.dart';

class YearReview {
  const YearReview({
    required this.year,
    required this.hours,
    required this.films,
    required this.series,
    required this.episodes,
    required this.genres,
    required this.binge,
  });

  final int year;
  final double hours;
  // Titles watched: films, and series with an episode watched.
  final int films, series;
  final int episodes;
  // The genres watched most, by time, most first.
  final List<String> genres;
  // The most episodes of one series watched on one day.
  final ({String slug, int episodes, DateTime day})? binge;

  bool get empty => films == 0 && series == 0;
}

YearReview yearInReview(Store store, int year, Title? Function(String slug) titleOf) {
  final seconds = <String, double>{};
  var episodes = 0;
  final films = <String>{}, series = <String>{};
  // Episodes watched by series and day, for the longest binge.
  final days = <(String, DateTime), int>{};
  for (final MapEntry(:key, :value) in store.progress.entries) {
    if (key.startsWith('#') || value is! Map) continue;
    final updated = DateTime.fromMillisecondsSinceEpoch(((value['updated'] as num?) ?? 0).toInt());
    if (updated.year != year) continue;
    final time = ((value['time'] as num?) ?? 0).toDouble();
    final duration = ((value['duration'] as num?) ?? 0).toDouble();
    // Started or finished. Not cleared (time 0) or the next episode waiting at its start.
    if (time <= 0 || (duration > 0 && duration <= 1)) continue;
    final slug = key.split('/').first;
    if (Store.markedByHand(value)) {
      if (key.contains('/')) series.add(slug);
      continue;
    }
    seconds[slug] = (seconds[slug] ?? 0) + time;
    if (key.contains('/')) {
      series.add(slug);
      episodes++;
      final day = (slug, DateTime(updated.year, updated.month, updated.day));
      days[day] = (days[day] ?? 0) + 1;
    } else {
      films.add(slug);
    }
  }
  final byGenre = <String, double>{};
  for (final MapEntry(key: slug, value: s) in seconds.entries) {
    for (final g in titleOf(slug)?.genres ?? const <String>[]) {
      byGenre[g] = (byGenre[g] ?? 0) + s;
    }
  }
  final genres = (byGenre.entries.toList()..sort((a, b) => b.value.compareTo(a.value)))
      .map((e) => e.key)
      .take(5)
      .toList();
  ({String slug, int episodes, DateTime day})? binge;
  for (final MapEntry(key: (slug, day), value: n) in days.entries) {
    final best = binge;
    if (n < 2) continue;
    if (best == null || n > best.episodes || (n == best.episodes && day.isAfter(best.day))) {
      binge = (slug: slug, episodes: n, day: day);
    }
  }
  return YearReview(
    year: year,
    hours: seconds.values.fold(0.0, (a, b) => a + b) / 3600,
    films: films.length,
    series: series.length,
    episodes: episodes,
    genres: genres,
    binge: binge,
  );
}
