// A series' seasons and episodes, one season at a time, as src/components/Episodes.jsx. A
// long-running show can have thousands, so they show a page at a time.
import 'package:flutter/material.dart';

import '../browse/dropdown.dart';
import '../data/catalogue.dart' as data;
import '../data/filters.dart' show Option;
import '../design/picture.dart';
import '../design/tap.dart';
import '../design/tokens.dart';

const _page = 100;
const _stills = 'https://image.tmdb.org/t/p/w300/';

// `0` is where episodes with no season number are gathered.
String seasonLabel(int season, bool only) =>
    season != 0 ? 'Season $season' : (only ? 'All episodes' : 'Other');

class Episodes extends StatefulWidget {
  const Episodes({super.key, required this.seasons, required this.onPlay});

  final List<data.Season> seasons;
  final void Function(int season, int number) onPlay;

  @override
  State<Episodes> createState() => _EpisodesState();
}

class _EpisodesState extends State<Episodes> {
  int? chosen;
  int shown = _page;

  @override
  Widget build(BuildContext context) {
    final seasons = widget.seasons;
    final only = seasons.length == 1;
    final season = seasons.firstWhere((s) => s.number == chosen, orElse: () => seasons.first);
    final episodes = season.episodes;
    // Running times are patchy in the data: a lone one in a season looks like a mistake.
    final timed = episodes.every((e) => e.runtime != null && e.runtime != 0);
    // Images line up in a column, so a season with any keeps the space on every row.
    final pictured = episodes.any((e) => e.still != null);
    final narrow = MediaQuery.sizeOf(context).width <= 600;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Text('Episodes', style: textStyle(size: 22, weight: 600, height: 1.2)),
            const SizedBox(width: Space.s4),
            if (only)
              Text(count(episodes.length), style: textStyle(color: Tone.silver))
            else
              SizedBox(
                width: 176,
                child: Dropdown(
                  label: 'Season',
                  single: true,
                  floating: true,
                  panelWidth: 176,
                  options: [
                    for (final s in seasons)
                      Option('${s.number}', seasonLabel(s.number, only), s.episodes.length),
                  ],
                  chosen: ['${season.number}'],
                  onToggle: (value) => setState(() {
                    chosen = int.parse(value);
                    shown = _page;
                  }),
                ),
              ),
          ],
        ),
        const SizedBox(height: Space.s6),
        if (season.number == 0) ...[
          Text(
            'These have no season number, so add-ons can’t look them up.',
            style: textStyle(color: Tone.silver),
          ),
          const SizedBox(height: Space.s6),
        ],
        Container(height: 1, color: Tone.rule),
        for (final (i, e) in episodes.take(shown).indexed)
          _Row(
            key: ValueKey('${season.number}:${e.number}:$i'),
            episode: e,
            pictured: pictured,
            timed: timed,
            narrow: narrow,
            onTap: season.number != 0 && e.number != null
                ? () => widget.onPlay(season.number, e.number!)
                : null,
          ),
        if (episodes.length > shown) ...[
          const SizedBox(height: Space.s6),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Showing ${count(shown)} of ${count(episodes.length)}',
                style: textStyle(size: TypeSize.fs15, color: Tone.silver),
              ),
              FilterButton(label: 'Show more', onTap: () => setState(() => shown += _page * 2)),
            ],
          ),
        ],
      ],
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({
    super.key,
    required this.episode,
    required this.pictured,
    required this.timed,
    required this.narrow,
    required this.onTap,
  });

  final data.Episode episode;
  final bool pictured, timed, narrow;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final e = episode;
    final name = e.name != null && e.name!.isNotEmpty
        ? e.name!
        : e.number != null
        ? 'Episode ${e.number}'
        : 'Untitled episode';
    final meta = [if (e.year != null) '${e.year}', if (timed) '${e.runtime} min'].join(', ');
    final number = SizedBox(
      width: narrow ? null : 34,
      child: Text(
        e.number == null ? '' : '${e.number}',
        textAlign: narrow ? TextAlign.left : TextAlign.right,
        style: textStyle(color: Tone.silver),
      ),
    );
    final still = pictured
        ? SizedBox(
            width: narrow ? 112 : 148,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: e.still == null
                  ? const AspectRatio(
                      aspectRatio: 16 / 9,
                      child: ColoredBox(color: Tone.rule),
                    )
                  : Picture(url: '$_stills${e.still}.jpg', aspect: 16 / 9, decodeWidth: 300),
            ),
          )
        : null;
    return Tap(
      onTap: onTap,
      ring: 0,
      builder: (_, hover) {
        final title = Text(
          name,
          style: textStyle(weight: 500).copyWith(
            decoration: hover && onTap != null ? TextDecoration.underline : TextDecoration.none,
            decorationColor: Tone.print,
          ),
        );
        final when = Text(
          meta,
          style: textStyle(size: TypeSize.fs15, color: Tone.silver),
        );
        return Container(
          padding: const EdgeInsets.symmetric(vertical: Space.s3),
          decoration: const BoxDecoration(
            border: Border(bottom: BorderSide(color: Tone.rule)),
          ),
          child: pictured && narrow
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    still!,
                    const SizedBox(width: Space.s3),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [if (e.number != null) number, title, if (meta.isNotEmpty) when],
                      ),
                    ),
                  ],
                )
              : Row(
                  children: [
                    if (still != null) ...[still, const SizedBox(width: Space.s4)],
                    number,
                    const SizedBox(width: Space.s4),
                    Expanded(child: title),
                    const SizedBox(width: Space.s4),
                    when,
                  ],
                ),
        );
      },
    );
  }
}
