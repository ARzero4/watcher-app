// Results as rows or as posters, switched above them and remembered on this device
// (data/view_choice.dart): search results and the full lists, My list, and folders each keep
// their own. Posters show the same facts as the rows, bigger: poster, title, year, type,
// length, director or stars, and how far it was watched; focus or the pointer on one shows the
// start of its story.
import 'dart:math';

import 'package:flutter/material.dart';

import '../app.dart';
import '../data/catalogue.dart' as data;
import '../data/view_choice.dart';
import '../design/picture.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import '../home/poster_options.dart';
import '../home/widgets.dart' show Intertitle;
import '../shell/router.dart';

// List | Posters, at the right above the results.
class ViewSwitch extends StatelessWidget {
  const ViewSwitch({super.key, required this.place});

  final String place;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: app.views,
    builder: (context, _) {
      final now = app.views.of(place);
      Widget side(ResultsView v, String label, IconData icon) {
        final on = now == v;
        return Tap(
          onTap: () => app.views.choose(place, v),
          label: '$label${on ? ', chosen' : ''}',
          builder: (_, hover) => Container(
            height: 36,
            padding: const EdgeInsets.symmetric(horizontal: Space.s3),
            decoration: BoxDecoration(
              color: on ? Tone.print : (hover ? Tone.controlHover : null),
              borderRadius: BorderRadius.circular(18),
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
          borderRadius: BorderRadius.circular(20),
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
  const PosterGrid({super.key, required this.movies, required this.kind, required this.router});

  final List<data.Title> movies;
  final String kind;
  final AppRouter router;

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
          onTap: () => router.go(data.hrefOf(movies[i])),
        ),
      ),
    );
  }
}

// A series in progress says where it was left ("Season 2, episode 4"); anything else, its
// director or first stars.
String creditOrPlace(data.Title m, {int stars = 99}) {
  if (m.series) {
    final left = app.store.continueWatching.where((e) => e['slug'] == m.slug).firstOrNull;
    final ep = left?['ep'] as String?;
    if (ep != null && ep.contains(':')) {
      final [season, episode] = ep.split(':');
      return 'Season $season, episode $episode';
    }
  }
  return (m.director.isNotEmpty ? m.director : m.cast).take(stars).join(', ');
}

const _typeLabel = {'series': 'Series', 'anime': 'Anime'};

class PosterTile extends StatelessWidget {
  const PosterTile({
    super.key,
    required this.movie,
    required this.kind,
    required this.width,
    required this.onTap,
  });

  final data.Title movie;
  final String kind;
  final double width;
  final VoidCallback onTap;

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
    final pixels = (width * MediaQuery.devicePixelRatioOf(context)).round();
    final names = creditOrPlace(m, stars: 2);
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
        onTap: onTap,
        onHold: () => showPosterOptions(context, m),
        label: m.title,
        builder: (_, hover) => Column(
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
            if (hover && (m.overview ?? '').isNotEmpty)
              Text(
                m.overview!,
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
        ),
      ),
    );
  }
}
