// New episodes of the series someone follows, told in a notification on an Android phone or
// tablet (coming.dart's newEpisodesFor finds them). Looked at only while Watcher is away from the
// screen: when a newer catalogue takes over, and when Android's daily job (EpisodeJob.kt) wakes
// Watcher still running in the background. Each episode is told once; what was told, and since
// when, is kept on this device.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../data/catalogue.dart';
import '../data/coming.dart';
import '../data/safe_write.dart';
import '../data/store.dart';
import '../player/streams.dart' show watchHref;

// What a notification says, and the place a tap opens ('' for Watcher as it was).
typedef EpisodeNote = ({String title, String text, String place});

class NewEpisodeAlerts {
  NewEpisodeAlerts(this.file, {DateTime Function()? clock}) : now = clock ?? DateTime.now {
    _read();
  }

  // The file again, after another account's was put aside (account_files.dart), so this one's
  // episodes aren't counted as told, nor from when the last one began. [empty]: the file
  // couldn't be put aside and is still theirs, so nothing is read from it.
  void reload({bool empty = false}) {
    since = null;
    told = {};
    if (!empty) _read();
  }

  void _read() {
    try {
      final saved = jsonDecode(file.readAsStringSync());
      if (saved is Map) {
        if (saved['since'] case final num at) {
          since = DateTime.fromMillisecondsSinceEpoch(at.toInt());
        }
        if (saved['told'] case final Map t) {
          told = {
            for (final e in t.entries)
              if (e.key is String && e.value is num) e.key as String: (e.value as num).toInt(),
          };
        }
      }
    } on Object {
      // Never looked: the first look only notes the time.
    }
  }

  final File file;
  final DateTime Function() now;
  // From when episodes count: the first look, or a month back at most.
  DateTime? since;
  // The episodes told ("slug/2:5"), with when, kept for two months.
  Map<String, int> told = {};

  static const _back = Duration(days: 30);
  static const _keep = Duration(days: 60);

  // The notification for the episodes out since the last look that haven't been told, or null
  // when there are none. What's returned counts as told.
  EpisodeNote? look(Store store, Catalogue catalogue) {
    final at = now();
    final first = since;
    if (first == null) {
      since = at;
      _save();
      return null;
    }
    final from = first.isBefore(at.subtract(_back)) ? at.subtract(_back) : first;
    final fresh = [
      for (final e in newEpisodesFor(store, catalogue, from, now: at))
        if (!told.containsKey('${e.slug}/${e.ep}')) e,
    ];
    told.removeWhere((_, when) => at.millisecondsSinceEpoch - when > _keep.inMilliseconds);
    if (fresh.isEmpty) {
      _save();
      return null;
    }
    for (final e in fresh) {
      told['${e.slug}/${e.ep}'] = at.millisecondsSinceEpoch;
    }
    _save();
    return noteFor(fresh, (slug) => _name(catalogue, slug));
  }

  static String _name(Catalogue catalogue, String slug) {
    try {
      return catalogue.title(slug)?.title ?? slug;
    } on Object {
      return slug;
    }
  }

  @visibleForTesting
  static EpisodeNote noteFor(List<FollowedEpisode> fresh, String Function(String slug) name) {
    final series = {for (final e in fresh) e.slug};
    // One series opens its oldest new episode in the player (fresh is oldest first); several
    // open My list.
    final place = series.length == 1 ? watchHref(fresh.first.slug, fresh.first.ep) : '/list';
    if (fresh.length == 1) {
      final e = fresh.single;
      final named = e.name == null || e.name!.isEmpty ? '' : ': ${e.name}';
      return (title: 'New episode of ${name(e.slug)}', text: '${_short(e)}$named', place: place);
    }
    if (series.length == 1) {
      return (
        title: '${fresh.length} new episodes of ${name(series.single)}',
        text: fresh.map(_short).join(', '),
        place: place,
      );
    }
    return (title: '${fresh.length} new episodes', text: series.map(name).join(', '), place: place);
  }

  static String _short(FollowedEpisode e) => 'S${e.season} E${e.number}';

  void _save() => writeSafely(
    file,
    jsonEncode({if (since != null) 'since': since!.millisecondsSinceEpoch, 'told': told}),
  );
}
