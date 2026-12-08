// The series someone follows (in My list, or with an episode started or finished) and their
// episodes: the ones out since a moment (newEpisodesFor, which Android's notifications use too),
// the ones still to come, and whether any came into the catalogue since Coming soon was last
// looked at (the badge by My list).
//
// Episodes carry the day they came out only in catalogues built with it (Episode.aired). Without
// it, a new episode is still noticed by the series having more episodes than it had before.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'catalogue.dart';
import 'safe_write.dart';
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
}

// The titles followed: those in My list (not franchises), those with an episode played in the
// last 60 days, and those followed with the title page's bell (series_alerts.dart); less those
// whose bell was turned off or that got a thumbs down. Not every one is a series; a film simply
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
DateTime _dayOf(DateTime when) => DateTime(when.year, when.month, when.day);

Iterable<FollowedEpisode> _dated(Store store, Catalogue catalogue) sync* {
  for (final slug in followedTitles(store)) {
    final List<Season> seasons;
    try {
      seasons = catalogue.seasons(slug);
    } on Object {
      continue;
    }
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
// yet played to their end, oldest first. A series with no source (Catalogue.noSource) has none to
// tell of. Pure apart from reading the catalogue: Android's notifications call it with the time
// they last looked.
List<FollowedEpisode> newEpisodesFor(
  Store store,
  Catalogue catalogue,
  DateTime since, {
  DateTime? now,
}) {
  final today = _dayOf(now ?? DateTime.now());
  final after = _dayOf(since);
  return [
    for (final e in _dated(store, catalogue))
      if (e.aired.isAfter(after) &&
          !e.aired.isAfter(today) &&
          !store.finished('${e.slug}/${e.ep}') &&
          !catalogue.noSource(e.slug))
        e,
  ]..sort((a, b) => a.aired.compareTo(b.aired));
}

// Episodes of followed series still to come, within [days] from [now], soonest first.
List<FollowedEpisode> upcomingFor(
  Store store,
  Catalogue catalogue, {
  DateTime? now,
  int days = 120,
}) {
  final today = _dayOf(now ?? DateTime.now());
  final until = today.add(Duration(days: days));
  return [
    for (final e in _dated(store, catalogue))
      if (e.aired.isAfter(today) && !e.aired.isAfter(until)) e,
  ]..sort((a, b) => a.aired.compareTo(b.aired));
}

// Whether a title is out yet, and the day it comes out (or came out) when the catalogue says.
// A film is out once its release date has passed (the first anywhere: details' `released`), or
// with no date unless its year is still to come. A series is out once any numbered episode is (by
// its air date, or with none its year), and with no episodes known as a film is. Only a title
// plainly still to come counts as not out: that's when Play gives way to the day, the bell and
// My list (title page, poster options, Coming soon).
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
        if (!aired.isAfter(today)) return (out: true, day: released ?? aired);
        if (soonest == null || aired.isBefore(soonest)) soonest = aired;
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

// How many numbered episodes each followed series has in the catalogue.
Map<String, int> episodeCounts(Store store, Catalogue catalogue) {
  final counts = <String, int>{};
  for (final slug in followedTitles(store)) {
    try {
      var n = 0;
      for (final s in catalogue.seasons(slug)) {
        if (s.number == 0) continue;
        n += s.episodes.where((e) => e.number != null && e.number != 0).length;
      }
      if (n > 0) counts[slug] = n;
    } on Object {
      // Not readable now: looked at next time.
    }
  }
  return counts;
}

// Whether a followed series has a new episode since Coming soon was last opened: by the day it
// came out, or by the series having more episodes than when it was last looked at. Kept on this
// device only.
class Following extends ChangeNotifier {
  Following(this.file) {
    SeriesAlerts.shared.open(File('${file.parent.path}/series-alerts.json'));
    try {
      final saved = jsonDecode(file.readAsStringSync());
      if (saved is Map) {
        if (saved['seen'] case final num at) seen = DateTime.fromMillisecondsSinceEpoch(at.toInt());
        if (saved['counts'] case final Map c) {
          known = {
            for (final e in c.entries)
              if (e.key is String && e.value is num) e.key as String: (e.value as num).toInt(),
          };
        }
      }
    } on Object {
      // Nothing looked at yet: the first look only notes what's there.
    }
  }

  final File file;
  DateTime? seen;
  Map<String, int>? known;
  // The series with something new, by slug.
  Set<String> fresh = const {};
  Object? _checkedFor;
  Timer? _soon;
  bool _watching = false;

  // Something new to show a dot for, unless new episodes aren't to be told (Settings).
  bool get any => SeriesAlerts.shared.on && fresh.isNotEmpty;

  // Looked at again a moment after the store changes (a series added to My list or started).
  void watch(Store store, Catalogue Function() catalogue) {
    if (_watching) return check(store, catalogue());
    _watching = true;
    // A bell turned on or off, or the switch in Settings.
    SeriesAlerts.shared.addListener(() {
      check(store, catalogue());
      notifyListeners();
    });
    store.addListener(() {
      _soon?.cancel();
      _soon = Timer(const Duration(seconds: 2), () => check(store, catalogue()));
    });
    check(store, catalogue());
  }

  // Worked out again when what's followed, the catalogue or the day changes.
  void check(Store store, Catalogue catalogue) {
    final key = ('${_dayOf(DateTime.now())}|${followedTitles(store).join('|')}', catalogue);
    if (_checkedFor case (final String was, final Object c)
        when was == key.$1 && identical(c, catalogue)) {
      return;
    }
    _checkedFor = key;
    final counts = episodeCounts(store, catalogue);
    final before = known;
    if (before == null) {
      // The first look: what's there now is what's known.
      _keep(counts, DateTime.now());
      return;
    }
    final now = <String>{
      for (final e in counts.entries)
        if (before.containsKey(e.key) && e.value > before[e.key]! && !catalogue.noSource(e.key))
          e.key,
      if (seen != null)
        for (final e in newEpisodesFor(store, catalogue, seen!)) e.slug,
    };
    // A series followed since the last look counts what it has as known.
    final added = {
      for (final e in counts.entries)
        if (!before.containsKey(e.key)) e.key: e.value,
    };
    if (added.isNotEmpty) _keep({...before, ...added}, seen);
    if (!setEquals(now, fresh)) {
      fresh = now;
      notifyListeners();
    }
  }

  // Coming soon was opened: everything there now has been seen.
  void looked(Store store, Catalogue catalogue) {
    _keep(episodeCounts(store, catalogue), DateTime.now());
    if (fresh.isNotEmpty) {
      fresh = const {};
      notifyListeners();
    }
  }

  void _keep(Map<String, int> counts, DateTime? at) {
    known = counts;
    seen = at;
    writeSafely(
      file,
      jsonEncode({'counts': counts, if (at != null) 'seen': at.millisecondsSinceEpoch}),
    );
  }

  @override
  void dispose() {
    _soon?.cancel();
    super.dispose();
  }
}
