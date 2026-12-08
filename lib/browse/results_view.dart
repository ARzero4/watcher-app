// Results as rows or as posters, switched above them and remembered on this device
// (data/view_choice.dart): search results and the full lists, My list, and folders each keep
// their own. Posters show the same facts as the rows, bigger: poster, title, year, type,
// length, director or stars, and how far it was watched; focus or the pointer on one shows the
// start of its story.
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../data/catalogue.dart' as data;
import '../data/source_checks.dart';
import '../data/view_choice.dart';
import '../design/picture.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import '../home/poster_options.dart';
import '../home/widgets.dart' show Intertitle, noteCardOpened, takesFocusBack;
import '../shell/router.dart';

// List | Posters, at the right above the results.
class ViewSwitch extends StatelessWidget {
  const ViewSwitch({super.key, required this.place, this.choice});

  final String place;
  // The device's remembered choices; the app's unless given (a test's).
  final ViewChoice? choice;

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
              padding: const EdgeInsets.symmetric(horizontal: Space.s3),
              decoration: BoxDecoration(
                color: on ? Tone.print : (hover ? Tone.controlHover : null),
                borderRadius: BorderRadius.circular((controlHeight - 6) / 2),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 18, color: on ? Tone.screen : Tone.print),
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

// The same choice as one small button, for a row with other controls in it (a phone's, My
// list's): it shows the other way to see the list, and switches to it.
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
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: hover ? Tone.controlHover : null,
              borderRadius: BorderRadius.circular(controlHeight / 2),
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

class PosterGrid extends StatelessWidget {
  const PosterGrid({
    super.key,
    required this.movies,
    required this.kind,
    required this.router,
    this.why = const {},
  });

  final List<data.Title> movies;
  final String kind;
  final AppRouter router;
  // Why a search found each one through someone (Browsed.why).
  final Map<String, String> why;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final g = gutter(width);
    final cols = posterColumns(width);
    const gap = Space.s5;
    final tile = (width - 2 * g - (cols - 1) * gap) / cols;
    final scale = MediaQuery.textScalerOf(context).scale(1);
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(g, Space.s4, g, 0),
      sliver: SliverGrid.builder(
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: cols,
          crossAxisSpacing: gap,
          mainAxisSpacing: Space.s8,
          // The poster, then up to two lines of title and two of facts.
          mainAxisExtent: tile * 1.5 + 104 * max(1.0, scale),
        ),
        itemCount: movies.length,
        itemBuilder: (_, i) => PosterTile(
          key: ValueKey(movies[i].slug),
          movie: movies[i],
          kind: kind,
          width: tile,
          why: why[movies[i].slug],
          onTap: () => router.go(data.hrefOf(movies[i])),
        ),
      ),
    );
  }
}

// A series in progress says where it was left ("Season 2, episode 4"); anything else, its
// director or first stars. A search's own rows say instead why it was found, when it was through
// someone (Browsed.why).
String creditOrPlace(data.Title m, {int stars = 99}) {
  if (m.series) {
    final ep = _placesNow()[m.slug];
    if (ep != null && ep.contains(':')) {
      final [season, episode] = ep.split(':');
      return 'Season $season, episode $episode';
    }
  }
  return (m.director.isNotEmpty ? m.director : m.cast).take(stars).join(', ');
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

const _typeLabel = {'series': 'Series', 'anime': 'Anime'};

class PosterTile extends StatefulWidget {
  const PosterTile({
    super.key,
    required this.movie,
    required this.kind,
    required this.width,
    required this.onTap,
    this.why,
  });

  final data.Title movie;
  final String kind;
  final double width;
  final VoidCallback onTap;
  // Why a search found it through someone, said in place of its names.
  final String? why;

  @override
  State<PosterTile> createState() => _PosterTileState();
}

class _PosterTileState extends State<PosterTile> {
  // The remote's or keyboard's focus is on it, which shows its story as the pointer does.
  bool focused = false;

  data.Title get movie => widget.movie;
  String get kind => widget.kind;
  double get width => widget.width;
  VoidCallback get onTap => widget.onTap;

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
    final pixels = (width * MediaQuery.devicePixelRatioOf(context)).round();
    final names = widget.why ?? creditOrPlace(m, stars: 2);
    final facts = [
      if (m.year != null) '${m.year}',
      if (kind == 'all' && _typeLabel.containsKey(m.type)) _typeLabel[m.type]!,
      if (m.extent.isNotEmpty) m.extent,
      if (m.scoreLabel.isNotEmpty) 'rated ${m.scoreLabel}',
    ].join(', ');
    final watched = m.folder ? null : _watched;
    final seen = !m.folder && app.store.watched(m.slug);
    return Builder(
      builder: (context) => Tap(
        onTap: () {
          noteCardOpened(context, m.slug);
          onTap();
        },
        onHold: () => showPosterOptions(context, m),
        label: m.title,
        autofocus: takesFocusBack(m.slug),
        onFocus: (on) => setState(() => focused = on),
        builder: (_, hover) => _tile(context, m, hover, pixels, names, facts, watched, seen),
      ),
    );
  }

  Widget _tile(
    BuildContext context,
    data.Title m,
    bool hover,
    int pixels,
    String names,
    String facts,
    double? watched,
    bool seen,
  ) {
    final story = hover || focused ? storyOf(m) ?? '' : '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: Stack(
            children: [
              m.poster != null
                  ? Picture(
                      url: data.posterUrl(m.poster!, pixels),
                      aspect: 2 / 3,
                      decodeWidth: pixels,
                    )
                  : Intertitle(movie: m, hover: hover),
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
              if (seen)
                const Positioned(
                  top: Space.s2,
                  right: Space.s2,
                  child: Icon(Icons.check_circle, size: 20, color: Tone.print),
                ),
            ],
          ),
        ),
        const SizedBox(height: Space.s2),
        Text(
          m.title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: textStyle(weight: 600, height: 1.25).copyWith(
            decoration: hover ? TextDecoration.underline : TextDecoration.none,
            decorationColor: Tone.print,
          ),
        ),
        if (facts.isNotEmpty)
          Text(
            facts,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: textStyle(size: TypeSize.fs15, color: Tone.silver, height: 1.3),
          ),
        // The pointer or the remote on it: the start of its story, in place of the names.
        if (story.isNotEmpty)
          Text(
            story,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: textStyle(size: TypeSize.fs13, color: Tone.silver, height: 1.3),
          )
        else if (names.isNotEmpty)
          Text(
            names,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: textStyle(size: TypeSize.fs15, color: Tone.silver, height: 1.3),
          ),
      ],
    );
  }
}
