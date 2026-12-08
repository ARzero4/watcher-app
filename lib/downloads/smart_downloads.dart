// Smart downloads, when turned on in Download settings: for a series being watched that already
// has episodes in Downloads, the one being watched and the two after it come by themselves, in
// the quality of the last one saved; and episodes before the one being watched, finished more
// than a week ago, are let go. Only where downloads may run (on Wi-Fi, by the phone's setting),
// and never while Android's Data Saver is on for Watcher or the downloads are held. On a phone,
// only with Watcher open or downloads already under way: from the background Android won't
// start what keeps them going.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../data/catalogue.dart' as data;
import '../data/store.dart';
import '../player/streams.dart';
import 'downloads.dart';

class SmartDownloads {
  SmartDownloads({
    required this.downloads,
    required this.store,
    required this.titleOf,
    required this.seasonsOf,
    this.saver,
    DateTime Function()? clock,
    bool Function()? inFront,
  }) : now = clock ?? DateTime.now,
       inFront = inFront ?? _inFront;

  final Downloads downloads;
  // True while Android's Data Saver is on for Watcher: nothing starts by itself then. Looked at
  // again when it goes off.
  final ValueListenable<bool>? saver;
  final Store store;
  final data.Title? Function(String slug) titleOf;
  final List<data.Season> Function(String slug) seasonsOf;
  final DateTime Function() now;
  // Whether Watcher is open on screen.
  final bool Function() inFront;

  static bool _inFront() => WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  static const ahead = 2;
  static const keepWatched = Duration(days: 7);
  // An episode that found no copy to save, or a failed one resumed, isn't tried again for this
  // long: Downloads changes every second while anything downloads.
  static const tryAgainAfter = Duration(minutes: 30);

  Timer? _soon;
  AppLifecycleListener? _opened;
  bool _running = false;
  // When each episode ("slug/season:episode") was last looked for, or resumed.
  final _tried = <String, DateTime>{};

  // Looked at a little after the viewing or Downloads change, at most every 20 seconds. Downloads
  // tells of a change every second while anything downloads, so a look waits its turn rather than
  // starting over at each one, which would put it off until nothing downloads.
  void watch() {
    store.addListener(_later);
    downloads.addListener(_later);
    saver?.addListener(_later);
    // What was put off while Watcher was in the background is looked at once it's open again.
    if (Platform.isAndroid) _opened = AppLifecycleListener(onResume: _later);
    _later();
  }

  // On a phone, Android lets the downloads carry on in the background only once they've been
  // started with Watcher open (DownloadJob, DownloadService): one added from the background
  // would start in Dart and then freeze with the app. So nothing is added or resumed from there,
  // unless the queue is already under way, whose job or service keeps it going.
  bool get _mayStart =>
      !Platform.isAndroid ||
      inFront() ||
      downloads.active.isNotEmpty ||
      downloads.waiting.isNotEmpty ||
      downloads.retrying.isNotEmpty;

  // Data Saver is on, or Android ended the downloads' time in the background and everything waits
  // for the viewer to resume it (Downloads.holdFor): resuming or adding one here would undo that.
  bool get _held => (saver?.value ?? false) || downloads.held.isNotEmpty;

  void _later() {
    if (!downloads.smart || (_soon?.isActive ?? false)) return;
    _soon = Timer(const Duration(seconds: 20), () => unawaited(run()));
  }

  // A failed download of [saveAs], if there is one.
  Download? _failed(String saveAs) => downloads.items
      .where((d) => d.saveAs == saveAs && d.state == DownloadState.failed)
      .firstOrNull;

  bool _triedLately(String saveAs) =>
      now().difference(_tried[saveAs] ?? DateTime(0)) < tryAgainAfter;

  // Every numbered episode of a series, in order, as "season:episode".
  static List<String> order(List<data.Season> seasons) => [
    for (final s in seasons)
      if (s.number != 0)
        for (final e in s.episodes)
          if (e.number != null && e.number != 0) '${s.number}:${e.number}',
  ];

  // What to fetch, what to resume and what to let go, for one series, without doing any of it. A
  // failed episode is resumed rather than fetched again, which would throw away what it has;
  // only one whose link stopped working (or whose host sent a page, not the film) is fetched
  // anew, from another copy.
  ({List<String> fetch, List<Download> resume, List<Download> drop}) planFor(String slug) {
    final left = store.continueWatching.where((e) => e['slug'] == slug).firstOrNull;
    final current = left?['ep'] as String?;
    if (current == null) return (fetch: const [], resume: const [], drop: const []);
    final list = order(seasonsOf(slug));
    final at = list.indexOf(current);
    if (at < 0) return (fetch: const [], resume: const [], drop: const []);
    final window = list.skip(at).take(ahead + 1).toList();
    bool anew(Download d) => d.cause == 'link' || d.cause == 'refused';
    final resume = [
      for (final ep in window)
        if (_failed('$slug/$ep') case final d? when !anew(d)) d,
    ];
    final fetch = [
      for (final ep in window)
        if (downloads.entryFor('$slug/$ep') == null && !resume.any((d) => d.ep == ep)) ep,
    ];
    final weekAgo = now().subtract(keepWatched).millisecondsSinceEpoch;
    final drop = [
      for (final d in downloads.items)
        if (d.slug == slug && d.ep != null && d.state == DownloadState.done)
          if (list.indexOf(d.ep!) case final i when i >= 0 && i < at)
            if (_finishedBefore(store.progress['$slug/${d.ep}'], weekAgo)) d,
    ];
    return (fetch: fetch, resume: resume, drop: drop);
  }

  // Finished (Store.isFinished: played to its end, or marked watched) longer ago than [before].
  // One marked "not watched" keeps no time, isn't finished, and stays.
  static bool _finishedBefore(Object? entry, int before) =>
      Store.isFinished(entry) && (((entry as Map)['updated'] as num?) ?? before) < before;

  // Series with episodes in Downloads, newest saved first, with the latest one as the model for
  // the quality of the next.
  Map<String, Download> get _models {
    final out = <String, Download>{};
    final saved = downloads.items.where((d) => d.ep != null).toList()
      ..sort((a, b) => b.addedAt.compareTo(a.addedAt));
    for (final d in saved) {
      out.putIfAbsent(d.slug, () => d);
    }
    return out;
  }

  Future<void> run() async {
    if (_running || !downloads.smart || !downloads.mayDownload || _held || !_mayStart) return;
    _running = true;
    try {
      for (final MapEntry(key: slug, value: model) in _models.entries) {
        final movie = titleOf(slug);
        if (movie == null) continue;
        final plan = planFor(slug);
        for (final d in plan.drop) {
          await downloads.remove(d);
        }
        for (final d in plan.resume) {
          if (_triedLately(d.saveAs)) continue;
          _tried[d.saveAs] = now();
          downloads.resume(d);
        }
        // In the quality of the latest one saved: the copy it was asked to match, or its own.
        final like = Stream(
          model.like ??
              {'url': model.url, 'kind': model.kind, 'name': model.label, 'title': model.label},
        );
        // Queued at once, as a season is: each one's copy is looked up as it comes to start.
        final fetch = [
          for (final ep in plan.fetch)
            if (!_triedLately('$slug/$ep')) ep,
        ];
        if (fetch.isEmpty) continue;
        if (!downloads.smart || !downloads.mayDownload || _held || !_mayStart) return;
        for (final ep in fetch) {
          _tried['$slug/$ep'] = now();
        }
        await downloads.addEpisodes(
          slug: slug,
          title: movie.title,
          like: like,
          eps: fetch,
          year: movie.year,
          seasons: movie.seasons,
        );
      }
    } on Object {
      // A full disk or no connection: tried again at the next change.
    } finally {
      _running = false;
    }
  }

  void dispose() {
    _soon?.cancel();
    _opened?.dispose();
    store.removeListener(_later);
    downloads.removeListener(_later);
    saver?.removeListener(_later);
  }
}
