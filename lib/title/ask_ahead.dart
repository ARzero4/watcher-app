// Asking for a title's streams before Play is pressed (streams_ahead.dart), from a title page
// open a moment, from a poster the pointer or the focus rests on, and for the first places in
// Continue watching once Home has drawn (continue_shelf.dart).
import 'dart:async';

import '../app.dart';
import '../data/catalogue.dart' as data;
import '../design/tokens.dart' show handheld;
import '../player/streams_ahead.dart';

// How long a title page is open before its streams are asked for: long enough that passing
// through it on the way elsewhere doesn't ask. A poster on a phone or tablet waits too, as a
// finger scrolling a row focuses posters it only passes; with a pointer or a remote it asks at
// once, and [posterAsks] keeps a fast run along a row to the latest few.
const pageAsksAfter = Duration(milliseconds: 200);
const posterAsksAfter = Duration(milliseconds: 400);

// The longest an ask holds its place in an [AskQueue]: a list that failed says nothing here, so
// its place is let go after this. The service gives up on add-ons after 10 s.
const listWaitsAtMost = Duration(seconds: 12);

// The episode Play starts on, as "season:episode": where a series was left part way, or its
// first numbered episode. Null for a film. [seasons] are the title's, when already read.
String? startEpisode(String slug, {List<data.Season>? seasons}) {
  for (final p in app.store.continueWatching) {
    if (p['slug'] == slug) {
      if (p['ep'] case final String ep) return ep;
      break;
    }
  }
  for (final s in seasons ?? app.catalogue.seasons(slug)) {
    if (s.number == 0) continue;
    for (final e in s.episodes) {
      if (e.number != null) return '${s.number}:${e.number}';
    }
  }
  return null;
}

// Asks for [movie]'s streams in the background, unless Watcher is offline or it's a franchise
// folder, which has none of its own. From a poster ([test] false), the list alone: its copies
// are tested, and the start one got ready, once its page opens.
void askAhead(data.Title movie, {bool test = true}) => unawaited(_askAhead(movie, test: test));

// As [askAhead], done once the list is in (or failed, or [listWaitsAtMost] has passed); at once
// when nothing was asked. [ep]: the episode, where the caller knows it ([knownEp]).
Future<void> _askAhead(data.Title movie, {bool test = true, String? ep, bool knownEp = false}) {
  if (movie.folder) return Future.value();
  final String? episode;
  try {
    if (app.offline.value || dataSaverNow()) return Future.value();
    episode = knownEp ? ep : (movie.series ? startEpisode(movie.slug) : null);
    StreamsAhead.ask(app.api, movie, episode, test: test);
  } on Object {
    // The catalogue couldn't say (a newer one taking over), or there's no app around the page
    // (a test of it alone): Play asks.
    return Future.value();
  }
  return listIn(movie.slug, episode);
}

// The list for Play at [ep] of [movie] asked for ahead, list only, done once it's in (or failed,
// or after [listWaitsAtMost]). For Continue watching, which knows each place's episode.
Future<void> askListAhead(data.Title movie, String? ep) =>
    _askAhead(movie, test: false, ep: ep, knownEp: true);

// Done once StreamsAhead has the copies of [slug] at [ep], or after [within].
Future<void> listIn(String slug, String? ep, {Duration within = listWaitsAtMost}) {
  if (StreamsAhead.found(slug, ep) != null) return Future.value();
  final done = Completer<void>();
  late final Timer timer;
  late final void Function() check;
  void finish() {
    StreamsAhead.changes.removeListener(check);
    timer.cancel();
    if (!done.isCompleted) done.complete();
  }

  check = () {
    if (StreamsAhead.found(slug, ep) != null) finish();
  };
  timer = Timer(within, finish);
  StreamsAhead.changes.addListener(check);
  return done.future;
}

// Asks run a few at a time, each until its list is in. Those not started yet wait, the latest
// [keep] at most: a run along a row of posters asks for the few it ends on, not every one it
// passed. [newestFirst]: the latest waiting goes next (posters); otherwise in the order given.
class AskQueue {
  AskQueue({this.most = 2, this.keep = 2, this.newestFirst = true});

  final int most, keep;
  final bool newestFirst;
  final _running = <String>{};
  final _waiting = <String, Future<void> Function()>{};

  Iterable<String> get running => _running;
  Iterable<String> get waiting => _waiting.keys;
  // The keys asked for so far, oldest first, the last 20 (tests).
  final started = <String>[];

  // [ask] by [key], unless it's running or waiting already.
  void add(String key, Future<void> Function() ask) {
    if (_running.contains(key) || _waiting.containsKey(key)) return;
    _waiting[key] = ask;
    while (_waiting.length > keep) {
      _waiting.remove(_waiting.keys.first);
    }
    _next();
  }

  // No longer wanted, if it hasn't started: the pointer or focus has moved on.
  void drop(String key) => _waiting.remove(key);

  void _next() {
    while (_running.length < most && _waiting.isNotEmpty) {
      final key = newestFirst ? _waiting.keys.last : _waiting.keys.first;
      final ask = _waiting.remove(key)!;
      _running.add(key);
      started.add(key);
      if (started.length > 20) started.removeAt(0);
      Future<void> asked;
      try {
        asked = ask();
      } on Object {
        asked = Future.value();
      }
      unawaited(
        asked.catchError((Object _) {}).whenComplete(() {
          _running.remove(key);
          _next();
        }),
      );
    }
  }
}

// Posters' asks: two lists at a time, and of those waiting, the last two pointed at.
final posterAsks = AskQueue();

// A poster's ask, when it's pointed at or focused, let go when that ends. On a phone or tablet,
// after [posterAsksAfter].
class PosterAsk {
  Timer? _wait;
  String? _key;

  void rest(data.Title movie, bool on) {
    _wait?.cancel();
    _wait = null;
    final key = _key = movie.slug;
    if (!on) return posterAsks.drop(key);
    void ask() => posterAsks.add(key, () => _askAhead(movie, test: false));
    if (handheld) {
      _wait = Timer(posterAsksAfter, ask);
    } else {
      ask();
    }
  }

  void dispose() {
    _wait?.cancel();
    if (_key case final key?) posterAsks.drop(key);
  }
}
