// Results as rows or as posters, switched with one List | Posters pill and remembered on this
// device (data/view_choice.dart). A poster's caption reads as a shelf's does: the title, then
// "Nolan, 2014", then its length and rating (or where a series was left, or why a search found
// it), each cut after a whole word, never in the middle of one; focus or the pointer on one shows
// the start of its story. Search's rows of posters have a still colour trail behind them.
import 'dart:async';
import 'dart:isolate';
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../data/catalogue.dart' as data;
import '../data/source_checks.dart';
import '../data/view_choice.dart';
import '../design/picture.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import '../home/conveyor.dart' show StillTrail, Trail, TrailView, trailAbove, trailTall;
import '../home/poster_options.dart';
import '../home/widgets.dart'
    show Intertitle, PosterLift, noteCardOpened, posterPixels, takesFocusBack;
import '../shell/router.dart';

// List | Posters: one pill wherever a list can be seen either way (search, the full lists, My
// list, folders), on the line with the count. [compact] draws only the icons, for a phone's line
// or a full toolbar; each side still says its name to a screen reader.
class ViewSwitch extends StatelessWidget {
  const ViewSwitch({super.key, this.choice, this.compact = false});

  // The device's remembered choices; the app's unless given (a test's).
  final ViewChoice? choice;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final views = choice ?? app.views;
    return ListenableBuilder(
      listenable: views,
      builder: (context, _) {
        final now = views.of();
        Widget side(ResultsView v, String label, IconData icon) {
          final on = now == v;
          return Tap(
            onTap: () => views.choose(null, v),
            label: '$label${on ? ', chosen' : ''}',
            // Inside the switch's edge and its 2 of padding, so the whole is controlHeight.
            builder: (_, hover) => Container(
              height: controlHeight - 6,
              constraints: BoxConstraints(minWidth: compact ? controlHeight + 4 : 0),
              alignment: Alignment.center,
              padding: EdgeInsets.symmetric(horizontal: compact ? Space.s2 : Space.s3),
              decoration: BoxDecoration(
                color: on ? Tone.print : (hover ? Tone.controlHover : null),
                borderRadius: BorderRadius.circular((controlHeight - 6) / 2),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 18, color: on ? Tone.screen : Tone.print),
                  if (!compact) ...[
                    const SizedBox(width: Space.s2),
                    Text(
                      label,
                      style: textStyle(
                        size: TypeSize.fs15,
                        weight: 600,
                        color: on ? Tone.screen : Tone.print,
                        height: 1.2,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          );
        }

        return Container(
          padding: const EdgeInsets.all(2),
          decoration: BoxDecoration(
            border: Border.all(color: Tone.controlEdge),
            borderRadius: BorderRadius.circular(controlHeight / 2),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              side(ResultsView.list, 'List', Icons.view_list),
              side(ResultsView.posters, 'Posters', Icons.grid_view),
            ],
          ),
        );
      },
    );
  }
}

// The choice as one square button, for a row with little room in it (a phone's toolbar): it
// shows the other way, posters while the list shows and a list while posters do, and a tap
// switches to it; it says so to a screen reader.
class ViewToggle extends StatelessWidget {
  const ViewToggle({super.key, this.choice});

  final ViewChoice? choice;

  @override
  Widget build(BuildContext context) {
    final views = choice ?? app.views;
    return ListenableBuilder(
      listenable: views,
      builder: (context, _) {
        final posters = views.of() == ResultsView.posters;
        return Tap(
          onTap: () => views.choose(null, posters ? ResultsView.list : ResultsView.posters),
          label: posters ? 'Show as a list' : 'Show as posters',
          builder: (_, hover) => Container(
            width: controlHeight,
            height: controlHeight,
            decoration: BoxDecoration(
              color: hover ? Tone.controlHover : Tone.control,
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: hover ? Tone.print : Tone.controlEdge),
            ),
            child: Icon(posters ? Icons.view_list : Icons.grid_view, size: 20, color: Tone.print),
          ),
        );
      },
    );
  }
}

// How many posters across: two or three on a phone, four on a tablet, five to seven on a
// computer, five on a TV, so each is big enough to read from the sofa.
int posterColumns(double width) {
  if (onTv) return 5;
  if (width <= 480) return 2;
  if (width <= phoneWidth) return 3;
  if (width <= 1024) return 4;
  return (width / 210).floor().clamp(5, 7);
}

// How tall a grid's poster and caption stand, for a poster [tile] wide: the poster, then up to
// two lines of title and two of facts.
double posterTileHeight(double tile, double textScale) => tile * 1.5 + 104 * max(1.0, textScale);

// How wide each of a grid's [cols] posters is in [room] across, inside margins of [g] and with
// [gap] between them.
double gridTile(double room, double g, int cols, double gap) =>
    max(0.0, (room - 2 * g - (cols - 1) * gap) / cols);

class PosterGrid extends StatelessWidget {
  const PosterGrid({
    super.key,
    required this.movies,
    required this.kind,
    required this.router,
    this.why = const {},
    this.trails = false,
    this.chosen,
    this.onChoose,
    this.progress,
    this.tileBuilder,
  });

  final List<data.Title> movies;
  final String kind;
  final AppRouter router;
  // What each poster is, [width] across: a PosterTile unless given (a test's).
  final Widget Function(data.Title m, double width)? tileBuilder;
  // How far each was watched, for a bar always along its poster (My list's); IndexSliver's.
  final double? Function(data.Title m)? progress;
  // Why a search found each one through someone (Browsed.why).
  final Map<String, String> why;
  // A colour trail behind each row of posters, as Home's still row has (search's results).
  final bool trails;
  // Select mode (My list): the ones ticked, and what a tap on a poster does instead of opening it.
  final Set<String>? chosen;
  final ValueChanged<data.Title>? onChoose;

  // Laid out in the room the page has, which on a TV is less than the screen by the edges it
  // keeps clear of (main.dart's tvOverscan): a row of posters as wide as the screen would run off
  // its right edge.
  @override
  Widget build(BuildContext context) =>
      SliverLayoutBuilder(builder: (context, box) => grid(context, box.crossAxisExtent));

  Widget grid(BuildContext context, double room) {
    final width = MediaQuery.sizeOf(context).width;
    final g = gutter(width);
    final cols = posterColumns(width);
    const gap = Space.s5;
    final tile = gridTile(room, g, cols, gap);
    final height = posterTileHeight(tile, MediaQuery.textScalerOf(context).scale(1));
    Widget tileOf(data.Title m) =>
        tileBuilder?.call(m, tile) ??
        PosterTile(
          key: ValueKey(m.slug),
          movie: m,
          kind: kind,
          width: tile,
          why: why[m.slug],
          chosen: chosen?.contains(m.slug),
          part: progress?.call(m),
          always: progress != null,
          onTap: onChoose != null ? () => onChoose!(m) : () => router.go(data.hrefOf(m)),
        );
    if (trails && !phoneLayout(MediaQuery.sizeOf(context))) {
      final rows = (movies.length / cols).ceil();
      return SliverPadding(
        padding: const EdgeInsets.only(top: Space.s4),
        sliver: SliverList.builder(
          itemCount: rows,
          itemBuilder: (_, r) {
            final row = movies.skip(r * cols).take(cols).toList();
            return TrailedRow(
              key: ValueKey(row.first.slug),
              movies: row,
              tile: tile,
              height: height,
              gap: gap,
              below: r + 1 < rows ? Space.s8 : 0,
              builder: tileOf,
            );
          },
        ),
      );
    }
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(g, Space.s4, g, 0),
      sliver: SliverGrid.builder(
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: cols,
          crossAxisSpacing: gap,
          mainAxisSpacing: Space.s8,
          mainAxisExtent: height,
        ),
        itemCount: movies.length,
        itemBuilder: (_, i) => tileOf(movies[i]),
      ),
    );
  }
}

// One row of a grid's posters with a still colour trail behind it, as Home's Continue watching
// has (StillTrail): the posters smeared and blurred, drawn once. Rows are built as they scroll
// into view, so each keeps its trail inside its own box, faded at its top and bottom, rather than
// one row's trail lying over the posters of the row above.
class TrailedRow extends StatefulWidget {
  const TrailedRow({
    super.key,
    required this.movies,
    required this.tile,
    required this.height,
    required this.gap,
    required this.builder,
    this.below = 0,
  });

  final List<data.Title> movies;
  // Each poster's width and height with its caption, and the gap between them.
  final double tile, height, gap;
  // The space under the row, before the next.
  final double below;
  final Widget Function(data.Title m) builder;

  @override
  State<TrailedRow> createState() => _TrailedRowState();
}

class _TrailedRowState extends State<TrailedRow> {
  final trail = Trail();

  @override
  void dispose() {
    trail.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final g = gutter(MediaQuery.sizeOf(context).width);
    return Stack(
      children: [
        Positioned.fill(
          child: IgnorePointer(
            // Faded out at the row's top and foot into the page's black: the black painted over
            // it there, rather than the trail masked out of a layer of its own at every frame.
            child: ClipRect(
              child: LayoutBuilder(
                // Where StillTrail draws it (trailAbove, trailTall).
                builder: (_, box) => Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Positioned(
                      left: 0,
                      right: 0,
                      top: -box.maxHeight * trailAbove,
                      height: box.maxHeight * trailTall,
                      child: RepaintBoundary(child: TrailView(trail: trail)),
                    ),
                    const Positioned.fill(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [
                              Tone.screen,
                              Color(0x00000000),
                              Color(0x00000000),
                              Tone.screen,
                            ],
                            stops: [0, 0.2, 0.75, 1],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        StillTrail(
          trail: trail,
          movies: widget.movies,
          // As the posters themselves are decoded (PosterOrCard), so each is decoded once.
          pixels: posterPixels(widget.tile, MediaQuery.devicePixelRatioOf(context)),
          builder: (context, keyOf) => Padding(
            padding: EdgeInsets.fromLTRB(g, 0, g, widget.below),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final (i, m) in widget.movies.indexed) ...[
                  if (i > 0) SizedBox(width: widget.gap),
                  SizedBox(
                    key: keyOf(i),
                    width: widget.tile,
                    height: widget.height,
                    child: widget.builder(m),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

// Where a series in progress was left, as its season and episode, or null.
({String season, String episode})? placeParts(data.Title m) {
  if (!m.series) return null;
  final ep = _placesNow()[m.slug];
  if (ep == null || !ep.contains(':')) return null;
  final [season, episode, ...] = ep.split(':');
  return (season: season, episode: episode);
}

// Where a series in progress was left ("Season 2, episode 4"), or null.
String? placeOf(data.Title m) => switch (placeParts(m)) {
  (:final season, :final episode) => 'Season $season, episode $episode',
  null => null,
};

// A series in progress says where it was left ("Season 2, episode 4"); anything else, its
// director or first stars. A search's own rows say instead why it was found, when it was through
// someone (Browsed.why).
String creditOrPlace(data.Title m, {int stars = 99}) =>
    placeOf(m) ?? (m.director.isNotEmpty ? m.director : m.cast).take(stars).join(', ');

// A poster's caption in a grid, in the shelves' order and words: the title, then its credit
// ("Nolan, 2014"; a series "Series, 2017"), then what more there is to say, as parts dropped
// whole from the end when there's no room: why a search found it, where a series was left, or
// its length and rating.
List<String> gridMore(data.Title m, {String? why, String? place}) {
  if (why != null && why.isNotEmpty) return [why];
  if (place != null) return [place];
  return [if (m.extent.isNotEmpty) m.extent, if (m.scoreLabel.isNotEmpty) 'rated ${m.scoreLabel}'];
}

// The longest start of [text], cut after a whole word, that fits in [lines] lines [width] wide,
// with "…" when it's cut. A first word too long by itself is left for the text's own ellipsis.
// The text is laid out once to find where its last line ends, then cut back a word at a time
// from there until it fits with its "…" (once or twice); each answer is kept, as the same
// captions are fitted again at every rebuild.
String fitWords(
  String text,
  TextStyle style,
  double width, {
  int lines = 1,
  TextScaler scaler = TextScaler.noScaling,
}) {
  if (width <= 0 || !width.isFinite) return text;
  final key = (text, width, style, scaler, lines);
  final kept = _fitted[key];
  if (kept != null) return kept;
  if (_fitted.length > 4000) _fitted.clear();
  return _fitted[key] = _fit(text, style, width, lines, scaler);
}

final _fitted = <(String, double, TextStyle, TextScaler, int), String>{};

String _fit(String text, TextStyle style, double width, int lines, TextScaler scaler) {
  TextPainter laid(String t) => TextPainter(
    text: TextSpan(text: t, style: style),
    maxLines: lines,
    textDirection: TextDirection.ltr,
    textScaler: scaler,
  )..layout(maxWidth: width);
  final whole = laid(text);
  if (!whole.didExceedMaxLines) {
    whole.dispose();
    return text;
  }
  // Where the last line shown ends: no more than the words before it can stay.
  final rows = whole.computeLineMetrics();
  final bottom = rows.fold(0.0, (h, r) => h + r.height);
  final end = whole.getPositionForOffset(Offset(width, bottom - rows.last.height / 2)).offset;
  whole.dispose();
  final words = text.split(' ');
  var n = 0;
  for (var at = 0; n < words.length; n++) {
    at += words[n].length;
    if (at > end) break;
    at++;
  }
  String cut(int n) => '${words.take(n).join(' ').replaceFirst(RegExp(r'[\s,;:·–—-]+$'), '')}…';
  for (n = n.clamp(0, words.length - 1); n > 0; n--) {
    final t = cut(n);
    final p = laid(t);
    final over = p.didExceedMaxLines;
    p.dispose();
    if (!over) return t;
  }
  return text;
}

// As many of [parts] as fit on one line [width] wide, whole, joined with [between]; the first
// cut after a whole word if even it doesn't.
String fitParts(
  List<String> parts,
  TextStyle style,
  double width, {
  String between = ', ',
  TextScaler scaler = TextScaler.noScaling,
}) {
  for (var n = parts.length; n > 1; n--) {
    final t = parts.take(n).join(between);
    if (fitWords(t, style, width, scaler: scaler) == t) return t;
  }
  return parts.isEmpty ? '' : fitWords(parts.first, style, width, scaler: scaler);
}

// Text that, when there's no room, ends after a whole word (or whole parts) rather than in the
// middle of one.
class WordFit extends StatelessWidget {
  const WordFit(this.text, {super.key, required this.style, this.lines = 1, this.parts});

  final String text;
  final TextStyle style;
  final int lines;
  // Parts to drop whole from the end instead (one line), joined with ", ".
  final List<String>? parts;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final scaler = MediaQuery.textScalerOf(context);
      final shown = parts != null
          ? fitParts(parts!, style, box.maxWidth, scaler: scaler)
          : fitWords(text, style, box.maxWidth, lines: lines, scaler: scaler);
      return Text(
        shown,
        maxLines: parts != null ? 1 : lines,
        overflow: TextOverflow.ellipsis,
        style: style,
      );
    },
  );
}

// Where each series was left, worked out once for each change to the store rather than for
// every row or tile drawn.
Map<String, String?> _places = const {};
Object? _placesOf;
int _placesAt = -1;

Map<String, String?> _placesNow() {
  final store = app.store;
  if (identical(store, _placesOf) && store.shape == _placesAt) return _places;
  _placesOf = store;
  _placesAt = store.shape;
  return _places = {
    for (final e in store.continueWatching) e['slug'] as String: e['ep'] as String?,
  };
}

// The start of a title's story, for the tile the pointer or the remote rests on. The whole
// catalogue's rows leave it out, so it's read from the title's own record, once each, away from
// the drawing thread: a remote moving along a grid read one record for every tile it passed.
// Null until it's been read ([readStory]).
final _stories = <String, String?>{};
final _storiesReading = <String, Future<void>>{};
Object? _storiesFrom;

String? storyOf(data.Title m) {
  if (m.overview != null) return m.overview;
  _storiesFor(app.catalogue);
  return _stories[m.slug];
}

void _storiesFor(data.Catalogue catalogue) {
  if (!identical(_storiesFrom, catalogue) || _stories.length > 500) {
    _stories.clear();
    _storiesReading.clear();
    _storiesFrom = catalogue;
  }
}

// Whether the story has been read (it may be that there's none).
bool storyRead(data.Title m) => m.overview != null || _stories.containsKey(m.slug);

Future<void> readStory(data.Title m) {
  if (storyRead(m)) return Future.value();
  final catalogue = app.catalogue;
  _storiesFor(catalogue);
  final slug = m.slug;
  return _storiesReading[slug] ??= () async {
    String? story;
    try {
      final path = catalogue.path;
      story = await _storyAway(path, slug);
    } on Object {
      story = null;
    }
    if (!identical(_storiesFrom, catalogue)) return;
    _storiesReading.remove(slug);
    _stories[slug] = story;
  }();
}

// Top level, so the closure sent to the other thread holds only the path and the slug: made
// inside readStory it carried the catalogue (its open database can't be sent) and always failed.
Future<String?> _storyAway(String path, String slug) => Isolate.run(() => _storyIn(path, slug));

// Its own function, so only the path and the slug go to the other thread.
String? _storyIn(String path, String slug) {
  final c = data.Catalogue(path);
  try {
    return c.title(slug)?.overview;
  } finally {
    c.close();
  }
}

// A poster, or its title card when there's none or it can't be fetched: the card lies under the
// picture, so a poster that fails leaves the card showing rather than an empty grey frame.
class PosterOrCard extends StatelessWidget {
  const PosterOrCard({super.key, required this.movie, required this.width, this.hover = false});

  final data.Title movie;
  final double width;
  final bool hover;

  @override
  Widget build(BuildContext context) {
    final m = movie;
    if (m.poster == null) return Intertitle(movie: m, hover: hover);
    // In steps, as Home's cards (and the trail behind search's rows) are decoded: one decode of
    // a poster serves them all, and a window being resized doesn't decode it again at each size.
    final pixels = posterPixels(width, MediaQuery.devicePixelRatioOf(context));
    return Stack(
      children: [
        Intertitle(movie: m, hover: hover),
        Positioned.fill(
          child: Picture(
            url: data.posterUrl(m.poster!, pixels),
            aspect: 2 / 3,
            decodeWidth: pixels,
          ),
        ),
      ],
    );
  }
}

// How far a title was watched, as a bar along the bottom of its poster: a dark track, filled
// from the left.
class WatchedBar extends StatelessWidget {
  const WatchedBar({super.key, required this.part, this.height = 3});

  final double part;
  final double height;

  @override
  Widget build(BuildContext context) => Container(
    height: height,
    color: const Color.fromRGBO(0, 0, 0, 0.6),
    alignment: Alignment.centerLeft,
    child: FractionallySizedBox(
      widthFactor: part.clamp(0.0, 1.0),
      heightFactor: 1,
      child: const ColoredBox(color: Tone.print),
    ),
  );
}

// A box to tick on a poster in Select mode, 28 across at its top left.
class TickBox extends StatelessWidget {
  const TickBox({super.key, required this.on});

  final bool on;

  @override
  Widget build(BuildContext context) => Container(
    width: 28,
    height: 28,
    decoration: BoxDecoration(
      color: on ? Tone.print : const Color(0x99000000),
      borderRadius: BorderRadius.circular(6),
      border: Border.all(color: Tone.print, width: 2),
    ),
    child: on ? const Icon(Icons.check, size: 20, color: Tone.screen) : null,
  );
}

class PosterTile extends StatefulWidget {
  const PosterTile({
    super.key,
    required this.movie,
    required this.kind,
    required this.width,
    required this.onTap,
    this.why,
    this.chosen,
    this.part,
    this.always = false,
  });

  final data.Title movie;
  final String kind;
  final double width;
  final VoidCallback onTap;
  // How far it was watched, given (My list's), and whether its bar shows even before it's
  // started.
  final double? part;
  final bool always;
  // Why a search found it through someone, said in place of its length.
  final String? why;
  // In Select mode, whether it's ticked; null otherwise.
  final bool? chosen;

  @override
  State<PosterTile> createState() => _PosterTileState();
}

class _PosterTileState extends State<PosterTile> {
  // The remote's or keyboard's focus is on it, which shows its story as the pointer does.
  bool focused = false;
  // The story is read once the pointer or the focus rests on the tile a moment, not for every
  // tile passed on the way.
  Timer? storyWait;
  bool wantsStory = false;

  void wantStory(bool want) {
    wantsStory = want;
    if (!want || storyWait != null || storyRead(movie)) return;
    storyWait = Timer(const Duration(milliseconds: 120), () {
      storyWait = null;
      if (!mounted || !wantsStory) return;
      unawaited(
        readStory(movie).then((_) {
          if (mounted && wantsStory) setState(() {});
        }),
      );
    });
  }

  @override
  void dispose() {
    storyWait?.cancel();
    super.dispose();
  }

  data.Title get movie => widget.movie;

  // How far a film was watched, as Continue watching shows it.
  double? get _watched {
    final left = app.store.resumeOf(movie.slug);
    if (left == null) return null;
    final duration = (left['duration'] as num).toDouble();
    return duration > 0 ? ((left['time'] as num) / duration).clamp(0.0, 1.0) : null;
  }

  @override
  Widget build(BuildContext context) {
    final m = movie;
    // About to be shown: checked for a source if it's due (data/source_checks.dart).
    SourceChecks.shared.seen(m.slug);
    final picking = widget.chosen != null;
    final watched = m.folder ? null : (widget.always ? widget.part : _watched);
    final seen = !m.folder && app.store.watched(m.slug);
    return Builder(
      builder: (context) => Semantics(
        checked: widget.chosen,
        child: Tap(
          onTap: () {
            if (!picking) noteCardOpened(context, m.slug);
            widget.onTap();
          },
          // The held poster drawn again above the dimming (poster_options.dart).
          onHold: picking
              ? null
              : () => showPosterOptions(
                  context,
                  m,
                  poster: PosterOrCard(movie: m, width: widget.width),
                ),
          label: picking ? '${m.title}${widget.chosen! ? ', chosen' : ''}' : m.title,
          autofocus: !picking && takesFocusBack(m.slug),
          onFocus: (on) => setState(() => focused = on),
          builder: (_, hover) {
            final story = !picking && (hover || focused);
            wantStory(story);
            return PosterFace(
              movie: m,
              width: widget.width,
              hover: hover,
              story: story ? storyOf(m) ?? '' : '',
              more: gridMore(m, why: widget.why, place: placeOf(m)),
              watched: watched,
              seen: seen,
              always: widget.always,
              chosen: widget.chosen,
            );
          },
        ),
      ),
    );
  }
}

// What a grid's poster shows, apart from what it does: the poster (or its title card), how far
// it was watched, a tick if it was, and under it the caption in the shelves' order. Its own
// widget so a test can draw it without the app.
class PosterFace extends StatelessWidget {
  const PosterFace({
    super.key,
    required this.movie,
    required this.width,
    this.hover = false,
    this.story = '',
    this.more = const [],
    this.watched,
    this.seen = false,
    this.always = false,
    this.chosen,
  });

  final data.Title movie;
  final double width;
  final bool hover;
  // The bar along the bottom even before it's started, empty, and full once it's watched
  // (My list's), rather than only while it's being watched.
  final bool always;
  // The start of its story, while the pointer or the remote is on it, in place of [more].
  final String story;
  final List<String> more;
  final double? watched;
  final bool seen;
  final bool? chosen;

  @override
  Widget build(BuildContext context) {
    final m = movie;
    final credit = m.shortCredit;
    final small = textStyle(size: TypeSize.fs15, color: Tone.silver, height: 1.3);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Pointed at on a computer: a little larger, with a soft ring, as Home's posters.
        PosterLift(
          on: hover && !handheld && !onTv && chosen == null,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: Stack(
              children: [
                PosterOrCard(movie: m, width: width, hover: hover),
                if (watched != null || (always && !m.folder))
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: WatchedBar(part: seen && always ? 1 : watched ?? 0),
                  ),
                if (seen && chosen == null)
                  const Positioned(
                    top: Space.s2,
                    right: Space.s2,
                    child: Icon(Icons.check_circle, size: 20, color: Tone.print),
                  ),
                if (chosen != null) ...[
                  if (chosen!)
                    Positioned.fill(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(4),
                          border: Border.all(color: Tone.print, width: 3),
                        ),
                      ),
                    ),
                  Positioned(
                    top: Space.s2,
                    left: Space.s2,
                    child: TickBox(on: chosen!),
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: Space.s2),
        WordFit(
          m.title,
          lines: 2,
          style: textStyle(weight: 600, height: 1.25).copyWith(
            decoration: hover ? TextDecoration.underline : TextDecoration.none,
            decorationColor: Tone.print,
          ),
        ),
        if (credit.isNotEmpty) WordFit(credit, style: small),
        // The pointer or the remote on it: the start of its story, in place of the rest.
        if (story.isNotEmpty)
          WordFit(
            story,
            lines: 2,
            style: textStyle(size: TypeSize.fs13, color: Tone.silver, height: 1.3),
          )
        else if (more.isNotEmpty)
          WordFit('', parts: more, style: small),
      ],
    );
  }
}
