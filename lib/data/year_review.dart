// A year of watching, worked out from the progress the account keeps (both devices' together):
// hours watched, titles, the most watched, the months, the genres and the longest binge. Each
// place keeps only its latest time, so a film watched twice counts once, and one cleared from
// Continue watching (its time gone) doesn't count. A finished one keeps how far it went. Episodes
// ticked as watched by hand say the series was watched, but not when or for how long: they add no
// time, episodes or binge. Time counts in the month its place was last kept.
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
    this.top = const [],
    this.months = const [],
    this.genreShares = const [],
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
  // The titles watched longest, longest first, with their hours (at most ten).
  final List<({String slug, double hours})> top;
  // Hours watched in each month, January first: twelve of them, or none for an empty year.
  final List<double> months;
  // The genres watched most with their share of the time spent on genres (0 to 1), most first.
  final List<({String genre, double share})> genreShares;

  bool get empty => films == 0 && series == 0;
}

YearReview yearInReview(Store store, int year, Title? Function(String slug) titleOf) {
  final seconds = <String, double>{};
  final months = List<double>.filled(12, 0);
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
    months[updated.month - 1] += time / 3600;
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
  final ranked = byGenre.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
  final genreTime = byGenre.values.fold(0.0, (a, b) => a + b);
  ({String slug, int episodes, DateTime day})? binge;
  for (final MapEntry(key: (slug, day), value: n) in days.entries) {
    final best = binge;
    if (n < 2) continue;
    if (best == null || n > best.episodes || (n == best.episodes && day.isAfter(best.day))) {
      binge = (slug: slug, episodes: n, day: day);
    }
  }
  final longest = seconds.entries.toList()
    ..sort((a, b) => b.value != a.value ? b.value.compareTo(a.value) : a.key.compareTo(b.key));
  final empty = films.isEmpty && series.isEmpty;
  return YearReview(
    year: year,
    hours: seconds.values.fold(0.0, (a, b) => a + b) / 3600,
    films: films.length,
    series: series.length,
    episodes: episodes,
    genres: ranked.map((e) => e.key).take(5).toList(),
    binge: binge,
    top: [for (final e in longest.take(10)) (slug: e.key, hours: e.value / 3600)],
    months: empty ? const [] : months,
    genreShares: [
      for (final e in ranked.take(5))
        (genre: e.key, share: genreTime > 0 ? e.value / genreTime : 0.0),
    ],
  );
}
