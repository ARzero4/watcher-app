// Asking for a title's streams before Play is pressed (streams_ahead.dart), from a title page
// open a moment and from a poster the pointer or the focus rests on.
import 'dart:async';

import '../app.dart';
import '../data/catalogue.dart' as data;
import '../player/streams_ahead.dart';

// How long a title page is open, and a poster pointed at or focused, before its streams are
// asked for: long enough that passing over it on the way elsewhere doesn't ask.
const pageAsksAfter = Duration(milliseconds: 200);
const posterAsksAfter = Duration(milliseconds: 400);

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
void askAhead(data.Title movie, {bool test = true}) {
  if (movie.folder) return;
  try {
    if (app.offline.value) return;
    StreamsAhead.ask(app.api, movie, movie.series ? startEpisode(movie.slug) : null, test: test);
  } on Object {
    // The catalogue couldn't say (a newer one taking over), or there's no app around the page
    // (a test of it alone): Play asks.
  }
}

// A wait before asking for a poster's streams, started when it's pointed at or focused and let
// go when that ends.
class PosterAsk {
  Timer? _wait;

  void rest(data.Title movie, bool on) {
    _wait?.cancel();
    _wait = on ? Timer(posterAsksAfter, () => askAhead(movie, test: false)) : null;
  }

  void dispose() => _wait?.cancel();
}
