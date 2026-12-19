// Android's daily look for new episodes (EpisodeJob.kt) when Watcher isn't running: the job
// starts an engine of its own with no screen at this entry point, which reads the account's list
// and progress, the series alerts and the catalogue already on this phone, tells the job what to
// notify ("newEpisodes", as host.dart's look does), and says when it's done ("done"). Nothing is
// fetched: a newer catalogue comes the next time Watcher opens, and episodes already in this one
// with an air date that has now passed are told all the same. While Watcher runs, the job asks it
// instead (host.dart's watchNewEpisodes).
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show WidgetsFlutterBinding;

import '../data/catalogue.dart';
import '../data/hidden.dart';
import '../data/series_alerts.dart';
import '../data/store.dart';
import 'new_episodes.dart';

const _job = MethodChannel('watcher/episodes');

// [args]: the folder Watcher keeps its files in (Android's files folder, which path_provider
// calls the support folder), passed by the job so no plugin is needed here.
@pragma('vm:entry-point')
Future<void> episodeCheck(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    final note = await Future(() => args.isEmpty ? null : episodesToTell(args.first))
        .timeout(const Duration(minutes: 2));
    if (note != null) {
      await _job.invokeMethod<void>('newEpisodes', {
        'title': note.title,
        'text': note.text,
        'place': note.place,
      });
    }
  } on Object catch (e) {
    // Looked at again tomorrow, or when Watcher next opens.
    debugPrint('watcher-episodes: $e');
  } finally {
    try {
      await _job.invokeMethod<void>('done');
    } on Object {
      // The job lets go by itself after a few minutes.
    }
  }
}

// The notification for the episodes out since the last look, from the files in [folder] (as
// App.start names them), or null when there are none to tell: no one signed in, no catalogue yet,
// the app looking at this moment (NewEpisodeAlerts.look), or the alerts turned off (what came still counts as told, as host.dart's look does).
@visibleForTesting
EpisodeNote? episodesToTell(String folder) {
  final storeFile = File('$folder/watcher.json');
  final database = File('$folder/watcher.db');
  if (!storeFile.existsSync() || !database.existsSync()) return null;
  final store = Store(storeFile, away: false);
  // No one signed in, or signed out since (the job may run once more before it's let go).
  if (store.owner == null || store.signedOut) return null;
  SeriesAlerts.shared.open(File('$folder/series-alerts.json'));
  HiddenTitles.shared.open(File('$folder/hidden.json'));
  final alerts = NewEpisodeAlerts(File('$folder/episode-alerts.json'));
  // Never looked on this phone: the first look, Watcher's own, notes the time.
  if (alerts.since == null) return null;
  final catalogue = Catalogue(database.path);
  try {
    final note = alerts.look(store, catalogue);
    return SeriesAlerts.shared.on ? note : null;
  } finally {
    catalogue.close();
  }
}
