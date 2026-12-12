// The series someone follows (in My list, with an episode started or finished, or with Notify)
// and the episodes out since a moment (newEpisodesFor, which Android's notifications use), and
// whether a title is out yet (releaseOf) with the day it comes, as title pages say it.
//
// Episodes carry the day they came out only in catalogues built with it (Episode.aired).
import 'catalogue.dart';
import 'series_alerts.dart';
import 'store.dart';

// An episode of a followed series, out or to come.
class FollowedEpisode {
  const FollowedEpisode({
    required this.slug,
    required this.season,
    required this.number,
    required this.name,
    required this.aired,
  });

  final String slug;
  final int season, number;
  final String? name;
  final DateTime aired;

  // As the player's address names it: "2:5".
  String get ep => '$season:$number';

  // The day it can be watched here, the day after its air date (catalogue.dart's outDayOf).
  DateTime get out => outDayOf(aired);
}

// The titles followed: those in My list (not franchises), those with an episode played in the
// last 60 days, and those followed with the title page's Notify (series_alerts.dart); less those
// whose Notify was turned off or that are marked Not for me. Not every one is a series; a film simply
// has no episodes.
Set<String> followedTitles(Store store, {DateTime? now}) {
  final since = (now ?? DateTime.now()).subtract(const Duration(days: 60)).millisecondsSinceEpoch;
  final alerts = SeriesAlerts.shared;
  return {
    for (final s in store.list)
      if (!s.startsWith(folderPrefix)) s,
    for (final MapEntry(:key, :value) in store.progress.entries)
      // A place with no time saved is from before times were kept, and counts.
      if (!key.startsWith('#') &&
          key.contains('/') &&
          ((value as Map?)?['updated'] as num? ?? since) >= since)
        key.split('/').first,
    ...alerts.followed,
  }..removeWhere((s) => alerts.muted.contains(s) || store.rating(s) < 0);
}

// The day of [when], at its start, so an episode out "today" counts all day.
DateTime _dayOf(DateTime when) => dayOf(when);

// The seasons of every title followed, read once (each is unpacked and decoded). A title whose
// episodes can't be read now has none.
typedef FollowedSeasons = Map<String, List<Season>>;

FollowedSeasons followedSeasons(Store store, Catalogue catalogue) => {
  for (final slug in followedTitles(store))
    slug: () {
      try {
        return catalogue.seasons(slug);
      } on Object {
        return const <Season>[];
      }
    }(),
};

Iterable<FollowedEpisode> _dated(Store store, Catalogue catalogue, FollowedSeasons? read) sync* {
  final all = read ?? followedSeasons(store, catalogue);
  for (final MapEntry(key: slug, value: seasons) in all.entries) {
    for (final s in seasons) {
      if (s.number == 0) continue;
      for (final e in s.episodes) {
        final aired = e.aired, number = e.number;
        if (aired == null || number == null || number == 0) continue;
        yield FollowedEpisode(
          slug: slug,
          season: s.number,
          number: number,
          name: e.name,
          aired: aired,
        );
      }
    }
  }
}

// Episodes of followed series that came out after [since] and by [now] (today, by default), not
// yet played to their end, oldest first. Out means watchable here: from the day after the air
// date (outDayOf). A series with no source (Catalogue.noSource) has none to tell of. Pure apart
// from reading the catalogue: Android's notifications call it with the time they last looked.
// [seasons]: the followed titles' seasons, read already (followedSeasons).
List<FollowedEpisode> newEpisodesFor(
  Store store,
  Catalogue catalogue,
  DateTime since, {
  DateTime? now,
  FollowedSeasons? seasons,
}) {
  final today = _dayOf(now ?? DateTime.now());
  final after = _dayOf(since);
  return [
    for (final e in _dated(store, catalogue, seasons))
      if (e.out.isAfter(after) &&
          !e.out.isAfter(today) &&
          !store.finished('${e.slug}/${e.ep}') &&
          !catalogue.noSource(e.slug))
        e,
  ]..sort((a, b) => a.aired.compareTo(b.aired));
}

// Whether a title is out yet, and the day it comes out (or came out) when the catalogue says.
// A film is out once its release date has passed (the first anywhere: details' `released`), or
// with no date unless its year is still to come. A series is out once any numbered episode is
// (catalogue.dart's episodeOut: from the day after its air date, or with none by its year), and
// with no episodes known as a film is. Only a title plainly still to come counts as not out:
// that's when Play gives way to the day, Notify and My list (title page, poster options, a
// person's Play).
typedef Release = ({bool out, DateTime? day});

Release releaseOf(Title m, List<Season> seasons, {DateTime? now}) {
  final today = _dayOf(now ?? DateTime.now());
  final released = switch (m.record?['released']) {
    final String d when d.length >= 10 => DateTime.tryParse(d.substring(0, 10)),
    _ => null,
  };
  Release asFilm() => released != null
      ? (out: !released.isAfter(today), day: released)
      : (out: m.year == null || m.year! <= today.year, day: null);
  if (!m.series) return asFilm();
  DateTime? soonest;
  var told = false;
  for (final s in seasons) {
    if (s.number == 0) continue;
    for (final e in s.episodes) {
      if (e.number == null) continue;
      final aired = e.aired, year = e.year;
      if (aired != null) {
        told = true;
        final out = outDayOf(aired);
        if (!out.isAfter(today)) return (out: true, day: released ?? aired);
        if (soonest == null || out.isBefore(soonest)) soonest = out;
      } else if (year != null) {
        told = true;
        if (year <= today.year) return (out: true, day: released);
      }
    }
  }
  if (!told) return asFilm();
  return (
    out: false,
    day: soonest ?? (released != null && released.isAfter(today) ? released : null),
  );
}

const _months = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

// "14 Dec", or "14 Dec 2027" in another year.
String dayLabel(DateTime day, {DateTime? now}) {
  final year = (now ?? DateTime.now()).year;
  final short = '${day.day} ${_months[day.month - 1]}';
  return day.year == year ? short : '$short ${day.year}';
}

// What a title not out yet shows where Play would be: "Comes out 14 Dec", or "Coming soon" with
// no day known.
String comesOut(Release r, {DateTime? now}) =>
    r.day == null ? 'Coming soon' : 'Comes out ${dayLabel(r.day!, now: now)}';
