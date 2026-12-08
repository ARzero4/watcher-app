// Skip intro, Skip recap and Next episode: where those parts of an episode are, and which button
// shows at a moment. The times come from the film file's own chapters, or else from the
// catalogue, which keeps them for many episodes.
import 'dart:convert';

// From and to, in seconds of the film.
typedef Span = ({double start, double end});

// One button's chance: what it's for and the stretch it shows over. The same part found again
// is the same offer, so one already used stays used.
typedef Offer = ({String kind, double start, double end});

class SkipTimes {
  const SkipTimes({this.intro, this.recap, this.credits});

  final Span? intro, recap, credits;

  static const none = SkipTimes();

  // Each part from here where it's known, from [other] where it isn't: the chapters of the copy
  // playing come before the catalogue's times.
  SkipTimes or(SkipTimes? other) => SkipTimes(
    intro: intro ?? other?.intro,
    recap: recap ?? other?.recap,
    credits: credits ?? other?.credits,
  );
}

final _recap = RegExp(r'\b(recap|previously)\b', caseSensitive: false);
final _intro = RegExp(r'\b(intro|introduction|opening|title sequence)\b', caseSensitive: false);
final _credits = RegExp(r'\b(credits|ending|outro)\b', caseSensitive: false);
// "OP" and "ED" only as a chapter's whole name ("OP", "ED 2"), so a title like "Ed's story"
// isn't taken for the credits.
final _short = RegExp(r'^\s*(op|ed)\s*\d*\s*$', caseSensitive: false);

String? _kindOf(String title) {
  if (_recap.hasMatch(title)) return 'recap';
  // "Opening credits" are the intro.
  if (_intro.hasMatch(title)) return 'intro';
  if (_credits.hasMatch(title)) return 'credits';
  final short = _short.firstMatch(title)?[1]?.toLowerCase();
  return short == 'op'
      ? 'intro'
      : short == 'ed'
      ? 'credits'
      : null;
}

// mpv's `chapter-list`, as the JSON it gives: each chapter's title and start. A part runs to the
// next chapter's start, and the last one to the film's end. The first chapter of each kind counts.
SkipTimes chapterTimes(String json, double duration) {
  final chapters = <(String, double)>[];
  try {
    final list = jsonDecode(json);
    if (list is! List) return SkipTimes.none;
    for (final c in list) {
      if (c case {'time': final num time}) {
        chapters.add((c['title'] is String ? c['title'] as String : '', time.toDouble()));
      }
    }
  } on FormatException {
    return SkipTimes.none;
  }
  chapters.sort((a, b) => a.$2.compareTo(b.$2));
  final found = <String, Span>{};
  for (final (i, (title, start)) in chapters.indexed) {
    final kind = _kindOf(title);
    if (kind == null || found.containsKey(kind)) continue;
    final end = i + 1 < chapters.length ? chapters[i + 1].$2 : duration;
    if (end > start) found[kind] = (start: start, end: end);
  }
  return SkipTimes(intro: found['intro'], recap: found['recap'], credits: found['credits']);
}

// mpv's `chapter-list` as a list of chapters in order, each its title ('' for none) and start, in
// seconds. Nothing for a copy with one chapter or none.
List<({String title, double start})> chaptersOf(String json) {
  final out = <({String title, double start})>[];
  try {
    final list = jsonDecode(json);
    if (list is! List) return const [];
    for (final c in list) {
      if (c case {'time': final num time}) {
        out.add((
          title: c['title'] is String ? (c['title'] as String).trim() : '',
          start: time.toDouble(),
        ));
      }
    }
  } on FormatException {
    return const [];
  }
  out.sort((a, b) => a.start.compareTo(b.start));
  return out.length < 2 ? const [] : out;
}

// The longest an intro or recap is taken to be: anything longer is a wrong time (another cut's,
// or in the wrong units), and skipping it would jump far into the film.
const longestSkip = 300.0;

// The intro or recap playing at [at], while more than a second of it is left. With the copy's
// [duration] known, one that would end within 5 s of the film's end (or past it) isn't offered:
// skipped by itself, it would land on the end, save the episode as finished and start the next.
Offer? skipAt(SkipTimes t, double at, {double duration = 0}) {
  for (final (kind, span) in [('recap', t.recap), ('intro', t.intro)]) {
    if (span == null || span.end - span.start > longestSkip) continue;
    if (duration > 0 && span.end > duration - 5) continue;
    if (at >= span.start && at < span.end - 1) {
      return (kind: kind, start: span.start, end: span.end);
    }
  }
  return null;
}

// Next episode: from the credits' start, or the last 30 seconds when they aren't known.
Offer? nextAt(SkipTimes t, double at, double duration) {
  final credits = t.credits;
  if (credits != null) {
    return at >= credits.start && at < credits.end
        ? (kind: 'credits', start: credits.start, end: credits.end)
        : null;
  }
  if (duration < 60 || at < duration - 30) return null;
  return (kind: 'credits', start: duration - 30, end: duration);
}

// Which buttons show. Each shows for the whole of its part; once it's used, it doesn't come back
// unless the viewer goes back to before that part.
class SkipButtons {
  Offer? skip, next;
  final _spent = <Offer>{};

  // Where the film is now; true when what could show changed.
  bool follow(SkipTimes t, double at, double duration, {required bool hasNext}) {
    final before = (skip, next, _spent.length);
    _spent.removeWhere((o) => at < o.start);
    skip = skipAt(t, at, duration: duration);
    next = hasNext ? nextAt(t, at, duration) : null;
    return before != (skip, next, _spent.length);
  }

  // What shows of [offer]: all of it, until it's used.
  Offer? shown(Offer? offer) => offer == null || _spent.contains(offer) ? null : offer;

  // Tapped, or its key pressed.
  void used(Offer offer) => _spent.add(offer);

  // The setting turned off, or another film.
  bool clear() {
    final had = skip != null || next != null;
    skip = next = null;
    return had;
  }
}
