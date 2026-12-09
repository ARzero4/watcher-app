// Results as rows or as posters, switched with one List | Posters pill and remembered on this
// device (data/view_choice.dart). A poster's caption reads as a shelf's does: the title, then
// "Nolan, 2014", then its length and rating (or where a series was left, or why a search found
// it), each cut after a whole word, never in the middle of one; focus or the pointer on one shows
// the start of its story. Search's rows of posters have a still colour trail behind them.
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../data/catalogue.dart' as data;
import '../data/source_checks.dart';
import '../data/view_choice.dart';
import '../design/picture.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import '../home/conveyor.dart' show StillTrail, Trail, TrailView;
import '../home/poster_options.dart';
import '../home/widgets.dart' show Intertitle, PosterLift, noteCardOpened, takesFocusBack;
import '../shell/router.dart';

// List | Posters: one pill wherever a list can be seen either way (search, the full lists, My
// list, folders), on the line with the count. [compact] draws only the icons, for a phone's line
// or a full toolbar; each side still says its name to a screen reader.
class ViewSwitch extends StatelessWidget {
  const ViewSwitch({super.key, this.place, this.choice, this.compact = false});

  final String? place;
  // The device's remembered choices; the app's unless given (a test's).
  final ViewChoice? choice;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final views = choice ?? app.views;
    return ListenableBuilder(
      listenable: views,
      builder: (context, _) {
        final now = views.of(place);
        Widget side(ResultsView v, String label, IconData icon) {
          final on = now == v;
          return Tap(
            onTap: () => views.choose(place, v),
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

// The same pill, icons only, for a row with little room in it (a phone's line under its bar).
class ViewToggle extends StatelessWidget {
  const ViewToggle({super.key, this.choice});

  final ViewChoice? choice;

  @override
  Widget build(BuildContext context) => ViewSwitch(choice: choice, compact: true);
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
  });

  final List<data.Title> movies;
  final String kind;
  final AppRouter router;
  // Why a search found each one through someone (Browsed.why).
  final Map<String, String> why;
  // A colour trail behind each row of posters, as Home's still row has (search's results).
  final bool trails;
  // Select mode (My list): the ones ticked, and what a tap on a poster does instead of opening it.
  final Set<String>? chosen;
  final ValueChanged<data.Title>? onChoose;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final g = gutter(width);
    final cols = posterColumns(width);
    const gap = Space.s5;
    final tile = (width - 2 * g - (cols - 1) * gap) / cols;
    final height = posterTileHeight(tile, MediaQuery.textScalerOf(context).scale(1));
    Widget tileOf(data.Title m) => PosterTile(
      key: ValueKey(m.slug),
      movie: m,
      kind: kind,
      width: tile,
      why: why[m.slug],
      chosen: chosen?.contains(m.slug),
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
            child: ClipRect(
              child: ShaderMask(
                blendMode: BlendMode.dstIn,
                shaderCallback: (r) => const LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Color(0x00000000),
                    Color(0xFF000000),
                    Color(0xFF000000),
                    Color(0x00000000),
                  ],
                  stops: [0, 0.2, 0.75, 1],
                ).createShader(r),
                child: LayoutBuilder(
                  // Where StillTrail draws it: from 0.8 of the row's height above it, 2.6 tall.
                  builder: (_, box) => Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Positioned(
                        left: 0,
                        right: 0,
                        top: -box.maxHeight * 0.8,
                        height: box.maxHeight * 2.6,
                        child: RepaintBoundary(child: TrailView(trail: trail)),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        StillTrail(
          trail: trail,
          movies: widget.movies,
          pixels: (widget.tile * MediaQuery.devicePixelRatioOf(context)).round(),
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
String fitWords(
  String text,
  TextStyle style,
  double width, {
  int lines = 1,
  TextScaler scaler = TextScaler.noScaling,
}) {
  bool fits(String t) {
    final p = TextPainter(
      text: TextSpan(text: t, style: style),
      maxLines: lines,
      textDirection: TextDirection.ltr,
      textScaler: scaler,
    )..layout(maxWidth: width);
    final over = p.didExceedMaxLines;
    p.dispose();
    return !over;
  }

  if (width <= 0 || !width.isFinite || fits(text)) return text;
  final words = text.split(' ');
  var lo = 1, hi = words.length - 1, best = 0;
  String cut(int n) => '${words.take(n).join(' ').replaceFirst(RegExp(r'[\s,;:·–—-]+$'), '')}…';
  while (lo <= hi) {
    final mid = (lo + hi) ~/ 2;
    if (fits(cut(mid))) {
      best = mid;
      lo = mid + 1;
    } else {
      hi = mid - 1;
    }
  }
  return best == 0 ? text : cut(best);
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
// catalogue's rows leave it out, so it's read from the title's own record, once each.
final _stories = <String, String?>{};
Object? _storiesFrom;

String? storyOf(data.Title m) {
  if (m.overview != null) return m.overview;
  final catalogue = app.catalogue;
  if (!identical(_storiesFrom, catalogue) || _stories.length > 500) {
    _stories.clear();
    _storiesFrom = catalogue;
  }
  return _stories.putIfAbsent(m.slug, () {
    try {
      return catalogue.title(m.slug)?.overview;
    } on Object {
      return null;
    }
  });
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
    final pixels = (width * MediaQuery.devicePixelRatioOf(context)).round();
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
  });

  final data.Title movie;
  final String kind;
  final double width;
  final VoidCallback onTap;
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
    final watched = m.folder ? null : _watched;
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
          builder: (_, hover) => PosterFace(
            movie: m,
            width: widget.width,
            hover: hover,
            story: !picking && (hover || focused) ? storyOf(m) ?? '' : '',
            more: gridMore(m, why: widget.why, place: placeOf(m)),
            watched: watched,
            seen: seen,
            chosen: widget.chosen,
          ),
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
    this.chosen,
  });

  final data.Title movie;
  final double width;
  final bool hover;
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
                if (watched != null)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    height: 3,
                    child: ColoredBox(
                      color: const Color.fromRGBO(0, 0, 0, 0.6),
                      child: FractionallySizedBox(
                        alignment: Alignment.centerLeft,
                        widthFactor: watched,
                        child: const ColoredBox(color: Tone.print),
                      ),
                    ),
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
